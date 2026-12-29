import Foundation

struct ReviewLedgerSyncResult: Equatable, Sendable {
    var filesWritten: [String] = []
    var entriesAvailable = 0
    var committed = false
    var pushed = false
    var problems: [String] = []

    var summary: String {
        var parts: [String] = []
        if !filesWritten.isEmpty { parts.append("\(filesWritten.count) ledger file\(filesWritten.count == 1 ? "" : "s") written") }
        if entriesAvailable > 0 { parts.append("\(entriesAvailable) review summaries available") }
        if committed { parts.append(pushed ? "committed and pushed" : "committed") }
        if !problems.isEmpty { parts.append("\(problems.count) problem\(problems.count == 1 ? "" : "s")") }
        return parts.isEmpty ? "Nothing to do" : parts.joined(separator: " · ")
    }
}

/// Mirrors compact review summaries and reads them directly for Insights on another machine.
@MainActor
enum ReviewLedgerSync {
    private struct Target: Sendable {
        let directory: URL
        let repoPath: String?
    }

    @discardableResult
    static func export(store: ReviewedPRStore = .shared, repositories: [ConfiguredRepository], includeLegacyFileCounts: Bool = true) async -> ReviewLedgerSyncResult {
        if ReviewExportContext.configuration == nil {
            return await ReviewExportContext.$configuration.withValue(ReviewExportConfiguration.current()) {
                await export(store: store, repositories: repositories, includeLegacyFileCounts: includeLegacyFileCounts)
            }
        }

        var result = ReviewLedgerSyncResult()
        guard ReviewNotesSyncSettings.ledgerEnabled else { return result }
        let entries = store.reviewedPRs.map { review -> ReviewLedgerEntry in
            let findingCount = review.ledgerFindingCount
                ?? (includeLegacyFileCounts ? RecommendationParser.parse(from: store.readReviewContent(review) ?? "").count : 0)
            let providerType = review.providerType
                ?? (includeLegacyFileCounts ? store.contextPack(for: review)?.providerType : nil)
            return ReviewLedgerEntry(review: review, findingCount: findingCount, providerType: providerType)
        }
        let verificationRuns = store.reviewedPRs.flatMap { store.verificationRuns(for: $0) }.map(VerificationRunSummary.init)
        let (targets, problems) = targetDirectories(repositories: repositories, repoPaths: Set(entries.map(\.repoPath)))
        result.problems = problems

        for target in targets {
            let scoped = entries.filter { entry in
                target.repoPath.map { entry.repoPath.caseInsensitiveCompare($0) == .orderedSame } ?? true
            }
            for repoPath in Set(scoped.map(\.repoPath)) {
                guard let filename = RecordEnvelope<ReviewLedgerEntry>.filename(repoPath: repoPath, kind: .reviews) else {
                    result.problems.append("Invalid repository path for review ledger: \(repoPath).")
                    continue
                }
                do {
                    let incoming = scoped.filter { $0.repoPath.caseInsensitiveCompare(repoPath) == .orderedSame }
                        .map { RecordEnvelope.Entry(id: $0.id, timestamp: $0.updatedAt, record: $0) }
                    let existing = try existingEntries(data: await GitExportFiles.readAsync(path: filename, directory: target.directory), expectedRepoPath: repoPath)
                    let merged = RecordEnvelope<ReviewLedgerEntry>.merged(existing: existing, incoming: incoming)
                    let envelope = RecordEnvelope(repoPath: repoPath, records: merged.records)
                    let url = try await GitExportFiles.writeAsync(StorageSchema.defaultEncoder.encode(envelope), path: filename, directory: target.directory)
                    result.filesWritten.append(url.path)
                } catch {
                    result.problems.append("\(filename): \(error.localizedDescription)")
                }
            }
        }

        // Separate records merge by run id, so another machine cannot replace one run with another.
        for target in targets {
            let scoped = verificationRuns.filter { run in
                target.repoPath.map { run.repoPath.caseInsensitiveCompare($0) == .orderedSame } ?? true
            }
            for repoPath in Set(scoped.map(\.repoPath)) {
                guard let name = RecordEnvelope<VerificationRunSummary>.filename(repoPath: repoPath, kind: .verifications) else { continue }
                do {
                    var existing: [RecordEnvelope<VerificationRunSummary>.Entry] = []
                    if let data = try await GitExportFiles.readAsync(path: name, directory: target.directory) {
                        let envelope = try JSONDecoder().decode(RecordEnvelope<VerificationRunSummary>.self, from: data)
                        guard envelope.schemaVersion <= RecordEnvelope<VerificationRunSummary>.currentSchemaVersion,
                              envelope.repoPath.caseInsensitiveCompare(repoPath) == .orderedSame else { throw CocoaError(.fileReadCorruptFile) }
                        existing = envelope.records
                    }
                    let incoming = scoped.filter { $0.repoPath.caseInsensitiveCompare(repoPath) == .orderedSame }
                        .map { RecordEnvelope.Entry(id: $0.id, timestamp: $0.updatedAt, record: $0) }
                    let merged = RecordEnvelope<VerificationRunSummary>.merged(existing: existing, incoming: incoming)
                    let envelope = RecordEnvelope(repoPath: repoPath, records: merged.records)
                    let file = try await GitExportFiles.writeAsync(StorageSchema.defaultEncoder.encode(envelope), path: name, directory: target.directory)
                    result.filesWritten.append(file.path)
                } catch { result.problems.append(error.localizedDescription) }
            }
        }

        guard result.problems.isEmpty, ReviewNotesSyncSettings.commitPolicy != .never, !result.filesWritten.isEmpty else { return result }
        for target in targets where result.filesWritten.contains(where: { URL(fileURLWithPath: $0).deletingLastPathComponent() == target.directory }) {
            let outcome = await ReviewNotesSync.commit(in: target.directory, push: ReviewNotesSyncSettings.commitPolicy == .commitAndPush)
            result.committed = result.committed || outcome.committed
            result.pushed = result.pushed || outcome.pushed
            result.problems.append(contentsOf: outcome.problems)
        }
        return result
    }

    /// Read repository summaries from the configured mirror. No markdown or code is loaded.
    nonisolated static func load(repositories: [ConfiguredRepository], password: String? = nil) -> [ReviewLedgerEntry] {
        let (targets, _) = targetDirectories(repositories: repositories)
        var byID: [UUID: RecordEnvelope<ReviewLedgerEntry>.Entry] = [:]
        for target in targets {
            guard let files = try? GitExportFiles.readAll(directory: target.directory, password: password) else { return [] }
            for file in files where file.path.hasSuffix(".reviews.json") {
                guard let envelope = try? JSONDecoder().decode(RecordEnvelope<ReviewLedgerEntry>.self, from: file.data),
                      envelope.schemaVersion <= RecordEnvelope<ReviewLedgerEntry>.currentSchemaVersion
                else { continue }
                for entry in envelope.records {
                    if let targetRepo = target.repoPath,
                       entry.record.repoPath.caseInsensitiveCompare(targetRepo) != .orderedSame { continue }
                    if let current = byID[entry.id], current.timestamp >= entry.timestamp { continue }
                    byID[entry.id] = entry
                }
            }
        }
        return byID.values.map(\.record).sorted { $0.reviewedAt > $1.reviewedAt }
    }

    nonisolated static func loadVerifications(repositories: [ConfiguredRepository], password: String? = nil) -> [VerificationRunSummary] {
        guard ReviewNotesSyncSettings.ledgerEnabled else { return [] }
        let (targets, _) = targetDirectories(repositories: repositories)
        var byID: [UUID: RecordEnvelope<VerificationRunSummary>.Entry] = [:]
        for target in targets {
            guard let files = try? GitExportFiles.readAll(directory: target.directory, password: password) else { return [] }
            for file in files where file.path.hasSuffix(".verifications.json") {
                guard let envelope = try? JSONDecoder().decode(RecordEnvelope<VerificationRunSummary>.self, from: file.data),
                      envelope.schemaVersion <= RecordEnvelope<VerificationRunSummary>.currentSchemaVersion else { continue }
                for entry in envelope.records {
                    guard entry.record.repoPath.caseInsensitiveCompare(envelope.repoPath) == .orderedSame,
                          entry.deletedAt == nil else { continue }
                    if let repo = target.repoPath, repo.caseInsensitiveCompare(entry.record.repoPath) != .orderedSame { continue }
                    if let current = byID[entry.id], current.timestamp >= entry.timestamp { continue }
                    byID[entry.id] = entry
                }
            }
        }
        return byID.values.map(\.record).sorted { $0.startedAt > $1.startedAt }
    }

    private static func existingEntries(data: Data?, expectedRepoPath: String) throws -> [RecordEnvelope<ReviewLedgerEntry>.Entry] {
        guard let data else { return [] }
        let envelope = try JSONDecoder().decode(RecordEnvelope<ReviewLedgerEntry>.self, from: data)
        guard envelope.schemaVersion <= RecordEnvelope<ReviewLedgerEntry>.currentSchemaVersion,
              envelope.repoPath.caseInsensitiveCompare(expectedRepoPath) == .orderedSame else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return envelope.records
    }

    nonisolated private static func targetDirectories(repositories: [ConfiguredRepository], repoPaths: Set<String>? = nil) -> ([Target], [String]) {
        switch ReviewNotesSyncSettings.mode {
        case .dedicated:
            let path = ReviewNotesSyncSettings.dedicatedPath.trimmingCharacters(in: .whitespaces)
            guard !path.isEmpty else { return ([], ["No notes folder chosen."]) }
            return ([Target(directory: URL(fileURLWithPath: (path as NSString).expandingTildeInPath), repoPath: nil)], [])
        case .inRepository:
            guard (try? EncryptedGitArchive.validatePath(ReviewNotesSyncSettings.repositoryFolder)) != nil else { return ([], ["Choose a relative folder inside the repository."]) }
            var targets: [Target] = []
            var problems: [String] = []
            for repository in repositories {
                if let repoPaths,
                   !repoPaths.contains(where: { $0.caseInsensitiveCompare(repository.repoPath) == .orderedSame }) { continue }
                guard let clone = repository.resolvedClone?.path else {
                    problems.append("\(repository.repoPath): no local clone, so its ledger has nowhere to go.")
                    continue
                }
                targets.append(Target(directory: clone.appending(path: ReviewNotesSyncSettings.repositoryFolder), repoPath: repository.repoPath))
            }
            if let repoPaths {
                let missing = repoPaths.filter { path in
                    !repositories.contains { $0.repoPath.caseInsensitiveCompare(path) == .orderedSame }
                }
                problems.append(contentsOf: missing.map { "\($0): no configured repository, so its ledger has nowhere to go." })
            }
            return (targets, problems)
        }
    }
}

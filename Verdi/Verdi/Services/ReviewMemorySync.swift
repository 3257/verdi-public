import Foundation

/// The two kinds of learning kept by FeedbackStore and mirrored together in a feedback file.
enum FeedbackRecord: Codable, Identifiable, Sendable {
    case accepted(AcceptedRecommendation)
    case rejected(RejectedRecommendation)

    var id: UUID {
        switch self {
        case .accepted(let value): value.id
        case .rejected(let value): value.id
        }
    }

    var timestamp: Date {
        switch self {
        case .accepted(let value): value.deletedAt ?? value.acceptedAt
        case .rejected(let value): value.deletedAt ?? value.rejectedAt
        }
    }

    var deletedAt: Date? {
        switch self {
        case .accepted(let value): value.deletedAt
        case .rejected(let value): value.deletedAt
        }
    }

    func applying(deletedAt: Date?) -> FeedbackRecord {
        switch self {
        case .accepted(var value): value.deletedAt = deletedAt; return .accepted(value)
        case .rejected(var value): value.deletedAt = deletedAt; return .rejected(value)
        }
    }

    var repoPath: String? {
        switch self {
        case .accepted(let value): value.repoPath
        case .rejected(let value): value.repoPath
        }
    }
}

struct ReviewMemorySyncResult: Equatable, Sendable {
    var filesWritten: [String] = []
    var imported: Int = 0
    var updated: Int = 0
    var committed = false
    var pushed = false
    var problems: [String] = []

    var summary: String {
        var parts: [String] = []
        if !filesWritten.isEmpty { parts.append("\(filesWritten.count) file\(filesWritten.count == 1 ? "" : "s") written") }
        if imported > 0 { parts.append("\(imported) imported") }
        if updated > 0 { parts.append("\(updated) updated") }
        if committed { parts.append(pushed ? "committed and pushed" : "committed") }
        if !problems.isEmpty { parts.append("\(problems.count) problem\(problems.count == 1 ? "" : "s")") }
        return parts.isEmpty ? "Nothing to do" : parts.joined(separator: " · ")
    }
}

/// Mirrors accepted/rejected feedback beside notes. Application Support remains authoritative;
/// envelope copies merge by stable id and timestamp so two machines can contribute independently.
@MainActor
enum ReviewMemorySync {
    private struct Target {
        let directory: URL
        let repoPath: String?
    }

    private static let unattributedPath = "unattributed"
    private static let unattributedFilename = "unattributed.feedback.json"

    static func export(store: FeedbackStore = .shared, repositories: [ConfiguredRepository]) async -> ReviewMemorySyncResult {
        if ReviewExportContext.configuration == nil {
            return await ReviewExportContext.$configuration.withValue(ReviewExportConfiguration.current()) {
                await export(store: store, repositories: repositories)
            }
        }

        var result = ReviewMemorySyncResult()
        guard ReviewNotesSyncSettings.feedbackEnabled else { return result }
        let records = store.acceptedRecommendations.map(FeedbackRecord.accepted)
            + store.rejectedRecommendations.map(FeedbackRecord.rejected)
        let repoPaths = Set(records.compactMap(\.repoPath))
        let (targets, problems) = targetDirectories(repositories: repositories, repoPathsNeeded: repoPaths)
        result.problems = problems
        if ReviewNotesSyncSettings.mode == .inRepository, records.contains(where: { $0.repoPath == nil }) {
            result.problems.append("Feedback without a repository cannot live inside one clone; use one notes folder.")
        }

        for target in targets {
            let scoped: [FeedbackRecord]
            let envelopePath: String
            if let repoPath = target.repoPath {
                scoped = records.filter { $0.repoPath?.caseInsensitiveCompare(repoPath) == .orderedSame }
                envelopePath = repoPath
            } else {
                scoped = records
                envelopePath = ""
            }
            let groups = target.repoPath == nil
                ? Dictionary(grouping: scoped) { $0.repoPath ?? Self.unattributedPath }
                : [envelopePath: scoped]

            for (repoKey, group) in groups where !group.isEmpty {
                let name: String
                let storedRepoPath: String
                if repoKey == Self.unattributedPath {
                    name = Self.unattributedFilename
                    storedRepoPath = Self.unattributedPath
                } else {
                    guard let filename = RecordEnvelope<FeedbackRecord>.filename(repoPath: repoKey, kind: .feedback) else {
                        result.problems.append("Invalid repository path for feedback mirror: \(repoKey).")
                        continue
                    }
                    name = filename
                    storedRepoPath = repoKey
                }
                do {
                    let incoming = entries(for: group)
                    let existing = try existingEntries(data: await GitExportFiles.readAsync(path: name, directory: target.directory), expectedRepoPath: storedRepoPath)
                    let merged = RecordEnvelope<FeedbackRecord>.merged(existing: existing, incoming: incoming)
                    let envelope = RecordEnvelope(repoPath: storedRepoPath, records: merged.records)
                    let url = try await GitExportFiles.writeAsync(StorageSchema.defaultEncoder.encode(envelope), path: name, directory: target.directory)
                    result.filesWritten.append(url.path)
                } catch {
                    result.problems.append("\(name): \(error.localizedDescription)")
                }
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

    static func importRecords(store: FeedbackStore = .shared, repositories: [ConfiguredRepository], snapshots: [String: [EncryptedGitArchive.File]]? = nil) -> ReviewMemorySyncResult {
        var result = ReviewMemorySyncResult()
        let (targets, problems) = targetDirectories(repositories: repositories)
        result.problems = problems
        var accepted: [AcceptedRecommendation] = []
        var rejected: [RejectedRecommendation] = []

        for target in targets {
            do {
                let files = try snapshots?[target.directory.path] ?? GitExportFiles.readForSession(directory: target.directory)
                for file in files where file.path.hasSuffix(".feedback.json") {
                    let envelope = try JSONDecoder().decode(RecordEnvelope<FeedbackRecord>.self, from: file.data)
                    guard envelope.schemaVersion <= RecordEnvelope<FeedbackRecord>.currentSchemaVersion else {
                        result.problems.append("Feedback was written by a newer version of Verdi.")
                        continue
                    }
                    if let targetRepo = target.repoPath,
                       envelope.repoPath != Self.unattributedPath,
                       envelope.repoPath.caseInsensitiveCompare(targetRepo) != .orderedSame {
                        result.problems.append("Feedback belongs to another repository.")
                        continue
                    }
                    for entry in envelope.records {
                        switch entry.record {
                        case .accepted:
                            if case .accepted(let updated) = entry.record.applying(deletedAt: entry.deletedAt) { accepted.append(updated) }
                        case .rejected:
                            if case .rejected(let updated) = entry.record.applying(deletedAt: entry.deletedAt) { rejected.append(updated) }
                        }
                    }
                }
            } catch {
                result.problems.append(error.localizedDescription)
            }
        }
        guard result.problems.isEmpty else { return result }
        let merged = store.mergeImported(accepted: accepted, rejected: rejected)
        result.imported = merged.added
        result.updated = merged.updated
        return result
    }

    private static func entries(for records: [FeedbackRecord]) -> [RecordEnvelope<FeedbackRecord>.Entry] {
        records.map { RecordEnvelope.Entry(id: $0.id, timestamp: $0.timestamp, deletedAt: $0.deletedAt, record: $0) }
    }

    private static func existingEntries(data: Data?, expectedRepoPath: String) throws -> [RecordEnvelope<FeedbackRecord>.Entry] {
        guard let data else { return [] }
        let envelope = try JSONDecoder().decode(RecordEnvelope<FeedbackRecord>.self, from: data)
        guard envelope.schemaVersion <= RecordEnvelope<FeedbackRecord>.currentSchemaVersion,
              envelope.repoPath.caseInsensitiveCompare(expectedRepoPath) == .orderedSame else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return envelope.records
    }

    private static func targetDirectories(repositories: [ConfiguredRepository], repoPathsNeeded: Set<String>? = nil) -> ([Target], [String]) {
        switch ReviewNotesSyncSettings.mode {
        case .dedicated:
            let path = ReviewNotesSyncSettings.dedicatedPath.trimmingCharacters(in: .whitespaces)
            guard !path.isEmpty else { return ([], ["No notes folder chosen."]) }
            return ([Target(directory: URL(fileURLWithPath: (path as NSString).expandingTildeInPath), repoPath: nil)], [])
        case .inRepository:
            let folder = ReviewNotesSyncSettings.repositoryFolder
            guard (try? EncryptedGitArchive.validatePath(folder)) != nil else { return ([], ["Choose a relative folder inside the repository."]) }
            var targets: [Target] = []
            var problems: [String] = []
            for repository in repositories {
                if let repoPathsNeeded,
                   !repoPathsNeeded.contains(where: { $0.caseInsensitiveCompare(repository.repoPath) == .orderedSame }) { continue }
                guard let clone = repository.resolvedClone?.path else {
                    problems.append("\(repository.repoPath): no local clone, so feedback has nowhere to go.")
                    continue
                }
                targets.append(Target(directory: clone.appending(path: folder), repoPath: repository.repoPath))
            }
            if let repoPathsNeeded {
                let missing = repoPathsNeeded.filter { path in
                    !repositories.contains { $0.repoPath.caseInsensitiveCompare(path) == .orderedSame }
                }
                problems.append(contentsOf: missing.map { "\($0): no configured repository, so feedback has nowhere to go." })
            }
            return (targets, problems)
        }
    }
}

import Foundation

struct ReviewDocumentSyncResult: Equatable, Sendable {
    var filesWritten: [String] = []
    var imported = 0
    var committed = false
    var pushed = false
    var problems: [String] = []

    var summary: String {
        var parts: [String] = []
        if !filesWritten.isEmpty { parts.append("\(filesWritten.count) review document\(filesWritten.count == 1 ? "" : "s") written") }
        if imported > 0 { parts.append("\(imported) imported") }
        if committed { parts.append(pushed ? "committed and pushed" : "committed") }
        if !problems.isEmpty { parts.append("\(problems.count) problem\(problems.count == 1 ? "" : "s")") }
        return parts.isEmpty ? "Nothing to do" : parts.joined(separator: " · ")
    }
}

/// Copies full review markdown into the configured mirror. These files may quote repository code,
/// so exporting them is an explicit opt-in and they remain separate from the compact ledger.
@MainActor
enum ReviewDocumentSync {
    private struct Target {
        let directory: URL
        let repoPath: String?
    }

    /// What the last export wrote, by destination file, as a hash of its content
    private static var lastWritten: [String: Int] = [:]

    /// `onlyChanged` skips documents this session already wrote with the same content. The
    /// automatic export runs after every change and rewrote every review each time; encrypted,
    /// each write also re-authenticates the whole archive. A manual export writes everything.
    static func export(store: ReviewedPRStore = .shared, repositories: [ConfiguredRepository],
                       onlyChanged: Bool = false) async -> ReviewDocumentSyncResult {
        if ReviewExportContext.configuration == nil {
            return await ReviewExportContext.$configuration.withValue(ReviewExportConfiguration.current()) {
                await export(store: store, repositories: repositories, onlyChanged: onlyChanged)
            }
        }

        var result = ReviewDocumentSyncResult()
        guard ReviewNotesSyncSettings.documentsEnabled else { return result }
        let (targets, problems) = targetDirectories(repositories: repositories)
        result.problems = problems

        for review in store.reviewedPRs {
            guard let content = store.readReviewContent(review) else { continue }
            guard let repoDirectory = targets.first(where: { target in
                target.repoPath.map { $0.caseInsensitiveCompare(review.repoPath) == .orderedSame } ?? true
            }) else {
                result.problems.append("\(review.repoPath): no configured mirror destination for review documents.")
                continue
            }

            let repositoryFolder = ReviewNotesLayout.basename(for: review.repoPath)
            let commit = String((review.commitSha.flatMap { $0.isEmpty ? nil : $0 } ?? "unknown").prefix(12))
            let filename = "pr-\(safeComponent(review.prNumber))-\(commit)-\(review.id.uuidString.lowercased()).md"
            let path = "documents/\(repositoryFolder)/\(filename)"
            let key = repoDirectory.directory.appending(path: path).path
            if onlyChanged, lastWritten[key] == content.hashValue { continue }
            do {
                let url = try await GitExportFiles.writeAsync(Data(content.utf8), path: path,
                                                              directory: repoDirectory.directory)
                lastWritten[key] = content.hashValue
                result.filesWritten.append(url.path)
            } catch {
                result.problems.append("\(filename): \(error.localizedDescription)")
            }
        }

        guard result.problems.isEmpty, ReviewNotesSyncSettings.commitPolicy != .never, !result.filesWritten.isEmpty else { return result }
        let targetDirectories = Set(result.filesWritten.map { file in
            let parent = URL(fileURLWithPath: file).deletingLastPathComponent()
            return file.hasSuffix(".enc") ? parent : parent.deletingLastPathComponent()
        })
        for directory in targetDirectories {
            let outcome = await ReviewNotesSync.commit(in: directory, push: ReviewNotesSyncSettings.commitPolicy == .commitAndPush)
            result.committed = result.committed || outcome.committed
            result.pushed = result.pushed || outcome.pushed
            result.problems.append(contentsOf: outcome.problems)
        }
        return result
    }

    /// Copies opted-in markdown archives back into Application Support without adding them to the
    /// Reviewed PR list. The archive keeps each repository and PR/commit filename intact.
    static func importDocuments(store: ReviewedPRStore = .shared, repositories: [ConfiguredRepository], snapshots: [String: [EncryptedGitArchive.File]]? = nil) -> ReviewDocumentSyncResult {
        var result = ReviewDocumentSyncResult()
        guard ReviewNotesSyncSettings.documentsEnabled else { return result }
        let (targets, problems) = targetDirectories(repositories: repositories)
        result.problems = problems
        var prepared: [(destination: URL, bytes: Data)] = []
        for target in targets {
            do {
                let files = try snapshots?[target.directory.path] ?? GitExportFiles.readForSession(directory: target.directory)
                for file in files where file.path.hasPrefix("documents/") && file.path.hasSuffix(".md") {
                    try EncryptedGitArchive.validatePath(file.path)
                    let relative = String(file.path.dropFirst("documents/".count))
                    let destination = store.reviewsDirectory.appending(path: "mirrored").appending(path: relative)
                    let bytes = file.data
                    if let existing = try? Data(contentsOf: destination) {
                        if existing != bytes {
                            result.problems.append("A mirrored review document already exists locally with different contents; the local copy was kept.")
                        }
                        continue
                    }
                    prepared.append((destination, bytes))
                }
            } catch {
                result.problems.append(error.localizedDescription)
            }
        }
        guard result.problems.isEmpty else { return result }
        for file in prepared {
            do {
                try FileManager.default.createDirectory(at: file.destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try file.bytes.write(to: file.destination, options: .atomic)
                result.imported += 1
            } catch { result.problems.append("Could not import a review document from the mirror.") }
        }
        return result
    }

    private static func safeComponent(_ value: String) -> String {
        let sanitized = value.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return sanitized.isEmpty ? "unknown" : sanitized
    }

    private static func targetDirectories(repositories: [ConfiguredRepository]) -> ([Target], [String]) {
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
                guard let clone = repository.resolvedClone?.path else {
                    problems.append("\(repository.repoPath): no local clone, so its review documents have nowhere to go.")
                    continue
                }
                targets.append(Target(directory: clone.appending(path: ReviewNotesSyncSettings.repositoryFolder), repoPath: repository.repoPath))
            }
            return (targets, problems)
        }
    }
}

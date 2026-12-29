import Foundation
import Observation

/// Automatic mirror jobs are coalesced by kind and owned by ContentView's structured task.
/// Cancellation leaves the pending/latest job queued for the next active app view.
@MainActor @Observable
final class AutomaticReviewExports {
    static let shared = AutomaticReviewExports()
    private(set) var revision = 0
    private var pending: [String: @MainActor () async -> Void] = [:]
    private var processing = false

    func enqueue(_ kind: String, operation: @escaping @MainActor () async -> Void) {
        pending[kind] = operation
        revision += 1
    }

    func drain() async {
        guard !processing else { return }
        processing = true
        defer {
            processing = false
            if !pending.isEmpty { revision += 1 }
        }
        while !Task.isCancelled, let kind = pending.keys.sorted().first,
              let operation = pending.removeValue(forKey: kind) {
            await operation()
            if Task.isCancelled, pending[kind] == nil { pending[kind] = operation }
        }
    }
}

// MARK: - Settings

/// Where the collected notes are mirrored. The JSON in Application Support stays the source of
/// truth; a git repository is the copy that outlives the app and that other people can read.
enum ReviewNotesSyncMode: String, CaseIterable, Identifiable, Sendable {
    /// One folder holding every repository's notes, typically its own git repository
    case dedicated
    /// A folder inside each reviewed repository's own clone
    case inRepository

    var id: String { rawValue }

    var label: String {
        switch self {
        case .dedicated: "One notes repository"
        case .inRepository: "Inside each repository"
        }
    }

    var explanation: String {
        switch self {
        case .dedicated: "Notes and review summaries share one folder you choose, so it can be a repository of its own."
        case .inRepository: "Notes and review summaries live in each repository's clone, so they travel with the code and can be reviewed in a pull request."
        }
    }
}

/// What the app is allowed to do with git once it has written the files
enum ReviewNotesCommitPolicy: String, CaseIterable, Identifiable, Sendable {
    /// Write files and stop; committing is yours (default)
    case never
    /// Stage and commit locally, never push
    case commit
    /// Commit and push to the tracked remote
    case commitAndPush

    var id: String { rawValue }

    var label: String {
        switch self {
        case .never: "Write files only"
        case .commit: "Commit locally"
        case .commitAndPush: "Commit and push"
        }
    }
}

enum ReviewNotesSyncSettings {
    static var encryptExports: Bool {
        get {
            if let configuration = ReviewExportContext.configuration { return configuration.encryptExports }
            return UserDefaults.standard.bool(forKey: "notes.sync.encryption.enabled")
        }
        set { UserDefaults.standard.set(newValue, forKey: "notes.sync.encryption.enabled") }
    }
    static var rememberExportPassword: Bool {
        get {
            if let configuration = ReviewExportContext.configuration { return configuration.rememberExportPassword }
            guard UserDefaults.standard.object(forKey: "notes.sync.encryption.remember") != nil else { return true }
            return UserDefaults.standard.bool(forKey: "notes.sync.encryption.remember")
        }
        set { UserDefaults.standard.set(newValue, forKey: "notes.sync.encryption.remember") }
    }
    private static let enabledKey = "notes.sync.enabled"
    private static let notesEnabledKey = "notes.sync.notes.enabled"
    private static let modeKey = "notes.sync.mode"
    private static let pathKey = "notes.sync.path"
    private static let folderKey = "notes.sync.folder"
    private static let onChangeKey = "notes.sync.onChange"
    private static let commitKey = "notes.sync.commit"
    private static let feedbackEnabledKey = "notes.sync.feedback.enabled"
    private static let ledgerEnabledKey = "notes.sync.ledger.enabled"
    private static let documentsEnabledKey = "notes.sync.documents.enabled"

    static let defaultFolderName = ".review"

    static var enabled: Bool {
        get {
            if let configuration = ReviewExportContext.configuration { return configuration.enabled }
            return UserDefaults.standard.bool(forKey: enabledKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    /// Notes remain part of the mirror by default; this switch only controls their files.
    static var notesEnabled: Bool {
        get {
            if let configuration = ReviewExportContext.configuration { return configuration.notesEnabled }
            guard UserDefaults.standard.object(forKey: notesEnabledKey) != nil else { return true }
            return UserDefaults.standard.bool(forKey: notesEnabledKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: notesEnabledKey) }
    }

    /// Feedback includes finding text and paths, so mirroring it requires separate opt-in.
    static var feedbackEnabled: Bool {
        get {
            if let configuration = ReviewExportContext.configuration { return configuration.feedbackEnabled }
            guard UserDefaults.standard.object(forKey: feedbackEnabledKey) != nil else { return mode == .inRepository }
            return UserDefaults.standard.bool(forKey: feedbackEnabledKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: feedbackEnabledKey) }
    }

    /// The compact ledger contains metadata and counts, but no review text or code.
    static var ledgerEnabled: Bool {
        get {
            if let configuration = ReviewExportContext.configuration { return configuration.ledgerEnabled }
            guard UserDefaults.standard.object(forKey: ledgerEnabledKey) != nil else { return mode == .inRepository }
            return UserDefaults.standard.bool(forKey: ledgerEnabledKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: ledgerEnabledKey) }
    }

    /// Full review documents can quote code, so never include them by default.
    static var documentsEnabled: Bool {
        get {
            if let configuration = ReviewExportContext.configuration { return configuration.documentsEnabled }
            return UserDefaults.standard.bool(forKey: documentsEnabledKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: documentsEnabledKey) }
    }

    static var mode: ReviewNotesSyncMode {
        get {
            if let configuration = ReviewExportContext.configuration { return configuration.mode }
            return UserDefaults.standard.string(forKey: modeKey).flatMap(ReviewNotesSyncMode.init) ?? .dedicated
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: modeKey) }
    }

    /// Folder for `.dedicated`, empty until chosen
    static var dedicatedPath: String {
        get {
            if let configuration = ReviewExportContext.configuration { return configuration.dedicatedPath }
            return UserDefaults.standard.string(forKey: pathKey) ?? ""
        }
        set { UserDefaults.standard.set(newValue, forKey: pathKey) }
    }

    /// Subfolder name for `.inRepository`
    static var repositoryFolder: String {
        get {
            if let configuration = ReviewExportContext.configuration { return configuration.repositoryFolder }
            let stored = UserDefaults.standard.string(forKey: folderKey) ?? ""
            return stored.isEmpty ? defaultFolderName : stored
        }
        set { UserDefaults.standard.set(newValue, forKey: folderKey) }
    }

    /// Export after every change to a note, rather than only when asked
    static var exportOnChange: Bool {
        get {
            if let configuration = ReviewExportContext.configuration { return configuration.exportOnChange }
            return UserDefaults.standard.bool(forKey: onChangeKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: onChangeKey) }
    }

    static var commitPolicy: ReviewNotesCommitPolicy {
        get {
            if let configuration = ReviewExportContext.configuration { return configuration.commitPolicy }
            return UserDefaults.standard.string(forKey: commitKey).flatMap(ReviewNotesCommitPolicy.init) ?? .never
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: commitKey) }
    }

    /// "One notes repository · write files only · after every change"
    static var summary: String {
        guard enabled else { return "Off" }
        var parts = [mode.label, commitPolicy.label.lowercased()]
        if exportOnChange { parts.append("after every change") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Layout

/// The files one sync target holds. Pure, so the layout can be tested without touching a disk.
enum ReviewNotesLayout {
    /// `owner/repo` becomes `owner__repo`; notes with no repository go to `global`
    static func basename(for repoPath: String?) -> String {
        guard let repoPath, !repoPath.isEmpty else { return "global" }
        return repoPath
            .replacing("/", with: "__")
            .filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "." }
    }

    /// Notes grouped by the file they belong in
    static func grouped(_ notes: [ReviewNote]) -> [String: [ReviewNote]] {
        Dictionary(grouping: notes) { basename(for: $0.repoPath) }
    }

    /// The readable mirror. Generated on every export and never read back, so editing it by hand
    /// changes nothing; the JSON beside it is what syncs.
    static func markdown(for notes: [ReviewNote], repoPath: String?, now: Date = Date()) -> String {
        var lines = ["# Review notes\(repoPath.map { " for \($0)" } ?? " (all repositories)")", ""]
        lines.append("Written by Verdi from `\(basename(for: repoPath)).json`, which is the copy that syncs.")
        lines.append("Edit the notes in the app; this file is regenerated and hand edits here are lost.")
        lines.append("")
        let live = notes.filter { !$0.isDeleted }.sorted { $0.createdAt < $1.createdAt }
        if live.isEmpty {
            lines.append("_No notes yet._")
            return lines.joined(separator: "\n") + "\n"
        }
        for note in live {
            var line = "- \(note.text)"
            if !note.covers.isEmpty { line += "\n  - covers: `\(note.covers.joined(separator: "`, `"))`" }
            line += "\n  - \(note.origin.label), \(Self.day.string(from: note.createdAt))"
            if !note.isEnabled { line += ", currently off" }
            if let useful = note.lastUsefulAt { line += ", last useful \(Self.day.string(from: useful))" }
            lines.append(line)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}

// MARK: - Result

struct ReviewNotesSyncResult: Equatable, Sendable {
    var filesWritten: [String] = []
    var notesImported: Int = 0
    var notesUpdated: Int = 0
    var committed: Bool = false
    var pushed: Bool = false
    var problems: [String] = []

    var summary: String {
        var parts: [String] = []
        if !filesWritten.isEmpty { parts.append("\(filesWritten.count) file\(filesWritten.count == 1 ? "" : "s") written") }
        if notesImported > 0 { parts.append("\(notesImported) imported") }
        if notesUpdated > 0 { parts.append("\(notesUpdated) updated") }
        if committed { parts.append(pushed ? "committed and pushed" : "committed") }
        if !problems.isEmpty { parts.append("\(problems.count) problem\(problems.count == 1 ? "" : "s")") }
        return parts.isEmpty ? "Nothing to do" : parts.joined(separator: " · ")
    }
}

// MARK: - Engine

/// Writes the notes into the configured git repository and reads them back.
/// Every git action beyond writing files is governed by `ReviewNotesCommitPolicy`, which defaults
/// to writing files only: pushing is outward-facing, so it never happens unless it was asked for.
@MainActor
enum ReviewNotesSync {
    /// One place notes are written to, with the notes that belong there
    struct Target: Equatable, Sendable {
        var directory: URL
        var repoPath: String?
        var notes: [ReviewNote]
    }

    /// Where the notes go, given the settings and the configured repositories
    static func targets(notes: [ReviewNote], repositories: [ConfiguredRepository]) -> (targets: [Target], problems: [String]) {
        var problems: [String] = []
        switch ReviewNotesSyncSettings.mode {
        case .dedicated:
            let path = ReviewNotesSyncSettings.dedicatedPath.trimmingCharacters(in: .whitespaces)
            guard !path.isEmpty else { return ([], ["No notes folder chosen."]) }
            let directory = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            // One folder holds every repository's file, so a single target carries them all
            return ([Target(directory: directory, repoPath: nil, notes: notes)], [])

        case .inRepository:
            let folder = ReviewNotesSyncSettings.repositoryFolder
            guard (try? EncryptedGitArchive.validatePath(folder)) != nil else { return ([], ["Choose a relative folder inside the repository."]) }
            var targets: [Target] = []
            for repository in repositories {
                let mine = notes.filter { $0.repoPath?.caseInsensitiveCompare(repository.repoPath) == .orderedSame }
                guard !mine.isEmpty else { continue }
                guard let clone = repository.resolvedClone?.path else {
                    problems.append("\(repository.repoPath): no local clone, so its notes have nowhere to go.")
                    continue
                }
                targets.append(Target(directory: clone.appending(path: folder), repoPath: repository.repoPath, notes: mine))
            }
            let global = notes.filter { $0.repoPath == nil }
            if !global.isEmpty {
                problems.append("\(global.count) note\(global.count == 1 ? "" : "s") apply to every repository and cannot live inside one; give them a repository or use one notes folder.")
            }
            return (targets, problems)
        }
    }

    /// Write every target's files. Nothing is committed unless the policy says so.
    @discardableResult
    static func export(store: ReviewNotesStore = .shared, repositories: [ConfiguredRepository]) async -> ReviewNotesSyncResult {
        if ReviewExportContext.configuration == nil {
            return await ReviewExportContext.$configuration.withValue(ReviewExportConfiguration.current()) {
                await export(store: store, repositories: repositories)
            }
        }

        var result = ReviewNotesSyncResult()
        guard ReviewNotesSyncSettings.notesEnabled else { return result }
        let (targets, problems) = targets(notes: store.all, repositories: repositories)
        result.problems = problems

        for target in targets {
            do {
                for (basename, notes) in ReviewNotesLayout.grouped(target.notes) {
                    let previous = try await GitExportFiles.readAsync(path: "\(basename).json", directory: target.directory)
                        .map { try StorageSchema.decode([ReviewNote].self, from: $0, version: ReviewNotesStore.schemaVersion) } ?? []
                    let merged = ReviewNotesStore.merged(existing: previous, incoming: notes).notes
                    let json = try StorageSchema.encode(merged, version: ReviewNotesStore.schemaVersion)
                    let jsonURL = try await GitExportFiles.writeAsync(json, path: "\(basename).json", directory: target.directory)
                    result.filesWritten.append(jsonURL.path)

                    let repoPath = notes.first?.repoPath
                    let markdown = ReviewNotesLayout.markdown(for: merged, repoPath: repoPath)
                    let markdownURL = try await GitExportFiles.writeAsync(Data(markdown.utf8), path: "\(basename).md", directory: target.directory)
                    result.filesWritten.append(markdownURL.path)
                }
            } catch {
                result.problems.append("\(target.directory.path): \(error.localizedDescription)")
            }
        }

        guard result.problems.isEmpty, ReviewNotesSyncSettings.commitPolicy != .never, !result.filesWritten.isEmpty else { return result }
        for target in targets {
            let outcome = await commit(in: target.directory, push: ReviewNotesSyncSettings.commitPolicy == .commitAndPush)
            result.committed = result.committed || outcome.committed
            result.pushed = result.pushed || outcome.pushed
            result.problems.append(contentsOf: outcome.problems)
        }
        return result
    }

    /// Read the JSON files back and fold them into the store
    @discardableResult
    static func importNotes(store: ReviewNotesStore = .shared, repositories: [ConfiguredRepository], snapshots: [String: [EncryptedGitArchive.File]]? = nil) -> ReviewNotesSyncResult {
        var result = ReviewNotesSyncResult()
        guard ReviewNotesSyncSettings.notesEnabled else { return result }
        let (targets, problems) = targets(notes: store.all, repositories: repositories)
        result.problems = problems

        var incoming: [ReviewNote] = []
        for target in targets {
            do {
                let files = try snapshots?[target.directory.path] ?? GitExportFiles.readForSession(directory: target.directory)
                for file in files where file.path.hasSuffix(".json") && !file.path.contains("/")
                    && !file.path.hasSuffix(".feedback.json") && !file.path.hasSuffix(".reviews.json") && !file.path.hasSuffix(".verifications.json") {
                    incoming += try StorageSchema.decode([ReviewNote].self, from: file.data, version: ReviewNotesStore.schemaVersion)
                }
            } catch {
                result.problems.append(error.localizedDescription)
            }
        }
        guard result.problems.isEmpty else { return result }
        let folded = store.merge(incoming)
        result.notesImported = folded.added
        result.notesUpdated = folded.updated
        return result
    }

    /// Stage the notes files and commit; push only when asked
    static func commit(in directory: URL, push: Bool) async -> (committed: Bool, pushed: Bool, problems: [String]) {
        do {
            let encrypt = ReviewNotesSyncSettings.encryptExports
            let password = encrypt || FileManager.default.fileExists(atPath: directory.appending(path: EncryptedGitArchive.manifestName).path)
                ? try ExportEncryptionSession.shared.resolvedPassword() : nil
            return await GitExportWorker.shared.commit(in: directory, push: push, encrypt: encrypt,
                dedicated: ReviewNotesSyncSettings.mode == .dedicated, password: password)
        } catch { return (false, false, [error.localizedDescription]) }
    }

    /// A push to an unreachable remote would hold every later export behind it
    nonisolated static let pushTimeout: TimeInterval = 120

    /// Runs on `GitExportWorker`'s own queue, so its synchronous git calls stay off Swift's
    /// cooperative pool.
    nonisolated static func commitRecord(in directory: URL, push: Bool, encrypt: Bool, dedicated: Bool, password: String?) -> (committed: Bool, pushed: Bool, problems: [String]) {
        var problems: [String] = []
        // In a repository you work in, a push sends the whole checked-out branch, so it waits
        // while the branch holds unpushed commits of your own or has no upstream
        let heldBack = push && !dedicated ? pushHeldBack(in: directory) : nil
        let push = push && heldBack == nil
        do {
            if encrypt || FileManager.default.fileExists(atPath: directory.appending(path: EncryptedGitArchive.manifestName).path) {
                try EncryptedGitArchive.requireCleanDestination(directory, wholeGitRepository: dedicated)
                _ = try GitExportFiles.readAll(directory: directory, password: password)
                let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                    .filter { $0.lastPathComponent == EncryptedGitArchive.manifestName || $0.pathExtension == "enc" }.map(\.path)
                guard !files.isEmpty else { throw EncryptedGitArchive.Failure.missingPassword }
                _ = try ReviewWorktreePool.git(["add", "--"] + files, in: directory)
                let staged = try ReviewWorktreePool.git(["diff", "--cached", "--name-only", "--"] + files, in: directory)
                guard !staged.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return (false, false, []) }
                _ = try ReviewWorktreePool.git(["commit", "-m", "Encrypted archive: update from Verdi", "--"] + files, in: directory)
                if push { _ = try ReviewWorktreePool.git(["push"], in: directory, timeout: pushTimeout) }
                return (true, push, heldBack.map { [$0] } ?? [])
            }
            // Stage this folder only, so an unrelated dirty file is never swept into the commit
            _ = try ReviewWorktreePool.git(["add", "--", directory.path], in: directory)
            let staged = try ReviewWorktreePool.git(["diff", "--cached", "--name-only", "--", directory.path], in: directory)
            guard !staged.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return (false, false, [])   // nothing changed, which is not a problem
            }
            _ = try ReviewWorktreePool.git(["commit", "-m", "Review notes: update from Verdi", "--", directory.path], in: directory)
            guard push else { return (true, false, heldBack.map { [$0] } ?? []) }
            _ = try ReviewWorktreePool.git(["push"], in: directory, timeout: pushTimeout)
            return (true, true, [])
        } catch {
            problems.append("\(directory.path): \(error.localizedDescription)")
            return (false, false, problems)
        }
    }

    /// Why a push from the checked-out branch would send more than the notes commit; nil when it
    /// would not
    nonisolated static func pushHeldBack(in directory: URL) -> String? {
        guard let count = try? ReviewWorktreePool.git(["rev-list", "--count", "@{upstream}..HEAD"], in: directory),
              let waiting = Int(count.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return "Committed, not pushed: the checked-out branch has no upstream to push to."
        }
        guard waiting == 0 else {
            return "Committed, not pushed: the checked-out branch has \(waiting) unpushed commit"
                + "\(waiting == 1 ? "" : "s") of your own, which a push would send too."
        }
        return nil
    }

    /// What the pane shows about the target: whether it exists, and whether it is a git repository
    static func status(repositories: [ConfiguredRepository]) -> String {
        guard ReviewNotesSyncSettings.enabled else { return "Sync is off; notes stay in the app only." }
        let (targets, problems) = targets(notes: ReviewNotesStore.shared.all, repositories: repositories)
        if let first = problems.first { return first }
        guard let target = targets.first else { return "Nothing to sync yet." }
        let manager = FileManager.default
        let parent = ReviewNotesSyncSettings.mode == .dedicated ? target.directory : target.directory.deletingLastPathComponent()
        let exists = manager.fileExists(atPath: target.directory.path)
        // Status is informational: finding an ancestor .git directory (or worktree .git
        // file) needs no subprocess. Never launch Git while constructing a settings view.
        var ancestor = parent.standardizedFileURL
        var isRepository = false
        while true {
            if manager.fileExists(atPath: ancestor.appending(path: ".git").path) {
                isRepository = true
                break
            }
            if ancestor.path == "/" || ancestor.path.isEmpty { break }
            let nextPath = (ancestor.path as NSString).deletingLastPathComponent
            guard nextPath != ancestor.path, !nextPath.isEmpty else { break }
            ancestor = URL(fileURLWithPath: nextPath, isDirectory: true)
        }
        var parts = [target.directory.path]
        parts.append(exists ? "folder exists" : "folder will be created")
        parts.append(isRepository ? "inside a git repository" : "not a git repository, so nothing can be committed")
        if targets.count > 1 { parts.append("\(targets.count) targets") }
        return parts.joined(separator: " · ")
    }
}

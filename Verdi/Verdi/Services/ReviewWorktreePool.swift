import Foundation

// MARK: - Checkout Target

/// What the review needs to know about a PR's head to check it out
struct PRCheckoutTarget: Sendable, Equatable {
    let prNumber: String
    let headSha: String
    let headBranch: String
    let baseBranch: String
}

// MARK: - Lease

/// A claimed worktree slot. Release it when the review finishes.
struct ReviewWorktreeLease: Sendable {
    let repoPath: String
    let slot: Int
    /// Directory of the checked-out worktree
    let path: URL
    let headSha: String
    let headBranch: String
    let baseBranch: String
    /// Merge base between head and the base branch, for `git diff`
    let mergeBaseSha: String?
    /// How the slot was prepared
    let preparation: Preparation

    enum Preparation: Sendable {
        /// Same branch was already checked out; fetched and reset to the head SHA
        case reusedSameBranch
        /// Different branch; switched the existing worktree to the head SHA
        case reusedSwitched
        /// New worktree added for this review
        case created
        /// Removed and recreated on request
        case recreated
    }

    /// Short description for logs
    var summary: String {
        let how: String
        switch preparation {
        case .reusedSameBranch: how = "reused, same branch"
        case .reusedSwitched: how = "reused, switched branch"
        case .created: how = "new"
        case .recreated: how = "recreated"
        }
        return "worktree slot \(slot) (\(how))"
    }

    /// Directory for pre-fetched review context inside the worktree
    var contextDirectory: URL {
        path.appending(path: ReviewWorktreePool.contextFolderName)
    }
}

// MARK: - Errors

enum ReviewWorktreeError: LocalizedError {
    case gitNotFound
    case gitHubCLINotFound
    case notAGitRepository(String)
    case unusableClone(path: String, reason: String)
    case gitFailed(command: String, output: String)

    var errorDescription: String? {
        switch self {
        case .gitNotFound:
            return "git executable not found"
        case .gitHubCLINotFound:
            return "GitHub CLI executable not found for authenticated worktree fetch"
        case .notAGitRepository(let path):
            return "\(path) is not a git repository"
        case .unusableClone(let path, let reason):
            return "\(path): \(reason)"
        case .gitFailed(let command, let output):
            return "git \(command) failed: \(output.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
    }
}

// MARK: - Worktree List Parsing

/// One entry of `git worktree list --porcelain`
struct WorktreeEntry: Equatable, Sendable {
    let path: String
    var headSha: String?
    /// `refs/heads/...` when on a branch, nil when detached
    var branch: String?
    var isDetached = false
    var isLocked = false
    var lockReason: String?
    var isPrunable = false
}

enum WorktreeListParser {
    /// Parse porcelain output: entries are separated by blank lines, first line is `worktree <path>`
    static func parse(_ output: String) -> [WorktreeEntry] {
        var entries: [WorktreeEntry] = []
        var current: WorktreeEntry?

        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if line.isEmpty {
                if let entry = current { entries.append(entry) }
                current = nil
                continue
            }
            if line.hasPrefix("worktree ") {
                if let entry = current { entries.append(entry) }
                current = WorktreeEntry(path: String(line.dropFirst("worktree ".count)))
            } else if line.hasPrefix("HEAD ") {
                current?.headSha = String(line.dropFirst("HEAD ".count))
            } else if line.hasPrefix("branch ") {
                current?.branch = String(line.dropFirst("branch ".count))
            } else if line == "detached" {
                current?.isDetached = true
            } else if line.hasPrefix("locked") {
                current?.isLocked = true
                let reason = line.dropFirst("locked".count).trimmingCharacters(in: .whitespaces)
                current?.lockReason = reason.isEmpty ? nil : reason
            } else if line.hasPrefix("prunable") {
                current?.isPrunable = true
            }
        }
        if let entry = current { entries.append(entry) }
        return entries
    }
}

// MARK: - Lock Reasons

/// Lock reasons written by this app: "Verdi pid=123 pr=9853 at=2026-09-06T10:00:00Z"
enum WorktreeLockReason {
    static let prefix = "Verdi"
    private static let legacyPrefix = "WorkSummary"

    static func make(pid: Int32, prNumber: String) -> String {
        "\(prefix) pid=\(pid) pr=\(prNumber) at=\(ISO8601DateFormatter().string(from: Date()))"
    }

    /// The same reason as a double-quoted shell word that names the shell running it (`$$`).
    /// A terminal hand-off script uses it, so the lock lives exactly as long as that shell.
    static func shellExpression(prNumber: String) -> String {
        let safeNumber = String(prNumber.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
        return "\"\(prefix) pid=$$ pr=\(safeNumber) at=$(date -u +%Y-%m-%dT%H:%M:%SZ)\""
    }

    /// Process id embedded in one of our reasons, nil for foreign locks
    static func ownerPid(of reason: String?) -> Int32? {
        guard let reason,
              reason.hasPrefix(prefix) || reason.hasPrefix(legacyPrefix) else { return nil }
        for token in reason.split(separator: " ") where token.hasPrefix("pid=") {
            return Int32(token.dropFirst("pid=".count))
        }
        return nil
    }

    /// Whether a process with this id is still alive
    static func isProcessAlive(_ pid: Int32) -> Bool {
        // kill with signal 0 only checks for existence and permission
        kill(pid, 0) == 0 || errno == EPERM
    }
}

// MARK: - Pool

/// Manages a small pool of git worktrees per repository for PR reviews.
///
/// Slots live under Application Support and share the configured clone's object database,
/// so preparing one is a fetch plus a checkout. A slot is claimed with `git worktree lock`,
/// which any other process on the machine can see; locks whose owning process has died are
/// treated as stale. Dirty worktrees or foreign locks are left alone.
actor ReviewWorktreePool {
    static let shared = ReviewWorktreePool()

    /// Slot choice, preparation and locking must stay one uninterrupted step, so git runs
    /// synchronously inside the actor. A dedicated queue keeps those blocking calls off Swift's
    /// cooperative pool, which other reviews and the UI's async work share.
    private let queue = DispatchSerialQueue(label: "com.verdi.worktree-pool", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// A hung fetch would hold every acquire and release behind it
    static let fetchTimeout: TimeInterval = 300

    /// Upper bound on slots per repository
    static let maxSlotsPerRepository = 4
    /// Folder inside a slot holding pre-fetched PR context; git-excluded
    static let contextFolderName = ".verdi"
    private static let legacyContextFolderName = ".worksummary"

    /// Slots leased by this process, by worktree path
    private var leasedPaths: Set<String> = []
    /// Slots handed to a terminal session, by worktree path, with the hand-off time
    private var handedOffPaths: [String: Date] = [:]
    /// How long a handed-off slot stays reserved while its lock still names this process.
    /// The terminal script replaces the lock within seconds; after this period Verdi assumes
    /// the terminal never started and takes the slot back.
    private let handOffGracePeriod: TimeInterval
    private let rootDirectory: URL

    init(rootDirectory: URL? = nil, handOffGracePeriod: TimeInterval = 120) {
        self.handOffGracePeriod = handOffGracePeriod
        self.rootDirectory = rootDirectory ?? Self.defaultRootDirectory
    }

    /// Where the shared pool keeps its review slots
    nonisolated static var defaultRootDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport
            .appending(path: AppIdentity.storageDirectory(for: "Verdi"))
            .appending(path: "worktrees")
    }

    // MARK: Acquire / Release

    /// Claim a worktree checked out at the PR head, or nil when every slot is busy.
    /// - Parameters:
    ///   - clonePath: Local clone the worktrees attach to
    ///   - repoPath: "owner/repo", used for the slot directory
    ///   - target: PR head and base information
    ///   - fresh: Remove and recreate the chosen slot instead of reusing it
    ///   - preferredPath: Slot to use when it is free, for example the directory a saved
    ///     provider session ran in. Other slots are used when it is busy.
    func acquire(clonePath: String, repoPath: String, target: PRCheckoutTarget, fresh: Bool = false, preferredPath: URL? = nil) async throws -> ReviewWorktreeLease? {
        let clone = URL(fileURLWithPath: clonePath)
        // Cheap config check first so a hollow folder fails with a clear reason, not a fetch error
        let status = LocalCloneLocator.validate(clonePath: clonePath, repoPath: repoPath)
        guard status.isValid else {
            throw ReviewWorktreeError.unusableClone(path: clonePath, reason: status.problem ?? "unknown")
        }

        try ensureContextFolderExcluded(clone: clone)
        _ = try? runGit(["worktree", "prune"], in: clone)

        // Make the PR head and base reachable in the shared object database
        try Self.git(Self.fetchArguments(for: target), in: clone, repoPath: repoPath, timeout: Self.fetchTimeout)

        let entries = try WorktreeListParser.parse(runGit(["worktree", "list", "--porcelain"], in: clone))
        let slotsRoot = slotsDirectory(for: repoPath)
        try FileManager.default.createDirectory(at: slotsRoot, withIntermediateDirectories: true)

        // Classify every slot
        var preferredFree: Int?
        var sameBranchFree: Int?
        var anyFree: Int?
        var firstMissing: Int?
        for slot in 1...Self.maxSlotsPerRepository {
            let path = slotPath(slotsRoot, slot)
            let entry = entries.first { Self.samePath($0.path, path) }
            guard let entry else {
                // A worktree of another clone, after the repository's clone path changed: it may
                // be a terminal hand-off with edits, so it is left alone and its slot not used
                if Self.isWorktreeOfAnotherClone(path) { continue }
                // Registered nowhere: either never created or removed by hand
                if FileManager.default.fileExists(atPath: path.path) {
                    // Directory left behind without registration; recreate it
                    try? FileManager.default.removeItem(at: path)
                }
                if firstMissing == nil { firstMissing = slot }
                continue
            }
            guard isFree(entry, path: path, clone: clone) else { continue }
            if !FileManager.default.fileExists(atPath: path.path) {
                // A dead app can leave a locked registration after its folder disappears.
                // isFree clears only dead Verdi locks; remove this missing slot's registration.
                try runGit(["worktree", "remove", entry.path], in: clone)
                if firstMissing == nil { firstMissing = slot }
                continue
            }
            if anyFree == nil { anyFree = slot }
            if let preferredPath, Self.samePath(preferredPath.path, path) { preferredFree = slot }
            if readSlotMetadata(slotsRoot, slot)?.headBranch == target.headBranch, sameBranchFree == nil {
                sameBranchFree = slot
            }
        }

        let chosen: Int
        var preparation: ReviewWorktreeLease.Preparation
        if let slot = preferredFree, !fresh {
            chosen = slot; preparation = slot == sameBranchFree ? .reusedSameBranch : .reusedSwitched
        } else if let slot = sameBranchFree, !fresh {
            chosen = slot; preparation = .reusedSameBranch
        } else if let slot = anyFree ?? firstMissing, !fresh || anyFree == nil {
            chosen = slot; preparation = (anyFree == slot) ? .reusedSwitched : .created
        } else if fresh, let slot = anyFree ?? firstMissing {
            chosen = slot; preparation = .recreated
        } else {
            return nil
        }
        if fresh && preparation != .created { preparation = .recreated }

        let path = slotPath(slotsRoot, chosen)
        try prepare(path: path, clone: clone, target: target, preparation: preparation)

        // Claim it for everyone else to see
        try runGit(["worktree", "lock", "--reason", WorktreeLockReason.make(pid: ProcessInfo.processInfo.processIdentifier, prNumber: target.prNumber), path.path], in: clone)
        leasedPaths.insert(path.path)
        writeSlotMetadata(slotsRoot, chosen, target: target)

        let mergeBase = try? runGit(["merge-base", target.headSha, "origin/\(target.baseBranch)"], in: path)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return ReviewWorktreeLease(
            repoPath: repoPath,
            slot: chosen,
            path: path,
            headSha: target.headSha,
            headBranch: target.headBranch,
            baseBranch: target.baseBranch,
            mergeBaseSha: mergeBase.flatMap { $0.isEmpty ? nil : $0 },
            preparation: preparation
        )
    }

    /// Unlock a slot. Safe to call twice.
    func release(_ lease: ReviewWorktreeLease, clonePath: String) {
        leasedPaths.remove(lease.path.path)
        handedOffPaths[lease.path.path] = nil
        _ = try? runGit(["worktree", "unlock", lease.path.path], in: URL(fileURLWithPath: clonePath))
    }

    /// Give a leased slot to a terminal session without unlocking it.
    ///
    /// The terminal script replaces this process's lock with one that names the script's own
    /// process and unlocks the slot when the CLI exits. Until the script's lock appears, the slot
    /// stays reserved for `handOffGracePeriod`, so a review started meanwhile cannot take it.
    /// If the terminal dies without cleanup, its lock names a dead process and the existing
    /// stale-lock handling frees the slot.
    func handOff(_ lease: ReviewWorktreeLease) {
        leasedPaths.remove(lease.path.path)
        handedOffPaths[lease.path.path] = Date()
    }

    /// Remove every slot for a repository. Busy slots are skipped.
    func removeAll(clonePath: String, repoPath: String) throws -> Int {
        let clone = URL(fileURLWithPath: clonePath)
        let slotsRoot = slotsDirectory(for: repoPath)
        let entries = try WorktreeListParser.parse(runGit(["worktree", "list", "--porcelain"], in: clone))
        var removed = 0
        for slot in 1...Self.maxSlotsPerRepository {
            let path = slotPath(slotsRoot, slot)
            guard let entry = entries.first(where: { Self.samePath($0.path, path) }) else { continue }
            guard isFree(entry, path: path, clone: clone) else { continue }
            try runGit(["worktree", "remove", "--force", path.path], in: clone)
            try? FileManager.default.removeItem(at: metadataPath(slotsRoot, slot))
            removed += 1
        }
        _ = try? runGit(["worktree", "prune"], in: clone)
        return removed
    }

    // MARK: Health

    /// How the repository's slots are occupied right now (a dirty slot counts as not free)
    func slotSummary(clonePath: String, repoPath: String) -> WorktreeSlotSummary? {
        let clone = URL(fileURLWithPath: clonePath)
        guard let listing = try? runGit(["worktree", "list", "--porcelain"], in: clone),
              let entries = try? WorktreeListParser.parse(listing) else { return nil }
        let slotsRoot = slotsDirectory(for: repoPath)
        var summary = WorktreeSlotSummary(total: Self.maxSlotsPerRepository)
        for slot in 1...Self.maxSlotsPerRepository {
            let path = slotPath(slotsRoot, slot)
            guard let entry = entries.first(where: { Self.samePath($0.path, path) }) else { continue }
            summary.existing += 1
            if leasedPaths.contains(path.path) { summary.leasedHere += 1; continue }
            if Self.isStaleLock(entry) { summary.stale += 1; continue }
            if entry.isLocked { summary.lockedElsewhere += 1; continue }
            if isFree(entry, path: path, clone: clone) { summary.free += 1 }
        }
        // Slots not created yet can be created on demand, so they count as free capacity
        summary.free += summary.total - summary.existing
        return summary
    }

    // MARK: Stale Locks

    /// A lock this app left behind: our prefix, and the owning process is gone
    nonisolated static func isStaleLock(_ entry: WorktreeEntry) -> Bool {
        guard entry.isLocked, let pid = WorktreeLockReason.ownerPid(of: entry.lockReason) else { return false }
        return !WorktreeLockReason.isProcessAlive(pid)
    }

    /// Unlock slots whose lock names a dead process. Live locks, foreign locks and leases held here are untouched.
    func unlockStaleLocks(clonePath: String, repoPath: String) throws -> Int {
        let clone = URL(fileURLWithPath: clonePath)
        let slotsRoot = slotsDirectory(for: repoPath)
        let entries = try WorktreeListParser.parse(runGit(["worktree", "list", "--porcelain"], in: clone))
        var unlocked = 0
        for slot in 1...Self.maxSlotsPerRepository {
            let path = slotPath(slotsRoot, slot)
            guard let entry = entries.first(where: { Self.samePath($0.path, path) }), !leasedPaths.contains(path.path) else { continue }
            guard Self.isStaleLock(entry) else { continue }
            try runGit(["worktree", "unlock", entry.path], in: clone)
            unlocked += 1
        }
        return unlocked
    }

    /// Sweep every repository with a usable clone; returns slots unlocked and repositories checked
    func unlockStaleLocks(in repositories: [(clonePath: String, repoPath: String)]) -> (unlocked: Int, repositories: Int) {
        var unlocked = 0, checked = 0
        for repo in repositories {
            guard let count = try? unlockStaleLocks(clonePath: repo.clonePath, repoPath: repo.repoPath) else { continue }
            unlocked += count
            checked += 1
        }
        return (unlocked, checked)
    }

    // MARK: Context Files

    /// Write pre-fetched PR context into the slot so agents don't fetch it again
    nonisolated func stageContext(in lease: ReviewWorktreeLease, metadataJSON: Data, diff: String, changedFiles: [String]) throws {
        try Self.writeContextFiles(to: lease.contextDirectory, metadataJSON: metadataJSON, diff: diff, changedFiles: changedFiles)
    }

    /// Write pr.json, pr.diff and changed-files.txt into a directory (worktree slot or temp folder)
    /// The PR may track `.verdi` or its files as symlinks; writing through them would put the
    /// context wherever the PR points. A non-directory at `dir` and every existing context file
    /// are removed first (removal never follows a link), and each file is created exclusively.
    static func writeContextFiles(to dir: URL, metadataJSON: Data, diff: String, changedFiles: [String]) throws {
        let fileManager = FileManager.default
        if let type = try? fileManager.attributesOfItem(atPath: dir.path)[.type] as? FileAttributeType,
           type != .typeDirectory {
            try fileManager.removeItem(at: dir)
        }
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let files: [(name: String, data: Data)] = [
            ("pr.json", metadataJSON),
            ("pr.diff", Data(diff.utf8)),
            ("changed-files.txt", Data(changedFiles.joined(separator: "\n").utf8))
        ]
        for file in files {
            let target = dir.appending(path: file.name)
            if (try? fileManager.attributesOfItem(atPath: target.path)) != nil {
                try fileManager.removeItem(at: target)
            }
            try file.data.write(to: target, options: .withoutOverwriting)
        }
    }

    // MARK: - Private

    private func slotsDirectory(for repoPath: String) -> URL {
        let safe = repoPath.replacing("/", with: "__")
        return rootDirectory.appending(path: safe)
    }

    private func slotPath(_ slotsRoot: URL, _ slot: Int) -> URL {
        slotsRoot.appending(path: "slot-\(slot)")
    }

    private func metadataPath(_ slotsRoot: URL, _ slot: Int) -> URL {
        slotsRoot.appending(path: "slot-\(slot).json")
    }

    /// A slot is free when nobody holds it: not leased here, not locked by a live process, not dirty
    private func isFree(_ entry: WorktreeEntry, path: URL, clone: URL) -> Bool {
        if leasedPaths.contains(path.path) { return false }
        var entry = entry
        if let handedOffAt = handedOffPaths[path.path] {
            let lockedHere = entry.isLocked
                && WorktreeLockReason.ownerPid(of: entry.lockReason) == ProcessInfo.processInfo.processIdentifier
            let terminalOwnsLock = entry.isLocked && !lockedHere
            if !terminalOwnsLock, Date().timeIntervalSince(handedOffAt) < handOffGracePeriod { return false }
            handedOffPaths[path.path] = nil
            if lockedHere {
                // The terminal never claimed the slot; take back this process's own lock.
                do { try runGit(["worktree", "unlock", entry.path], in: clone) }
                catch { return false }
                entry.isLocked = false
            }
        }
        if entry.isLocked {
            guard Self.isStaleLock(entry) else { return false }
            // Run from the clone because the locked slot directory may no longer exist.
            do { try runGit(["worktree", "unlock", entry.path], in: clone) }
            catch { return false }
        }
        // Uncommitted changes mean a person is working there
        if let status = try? runGit(["status", "--porcelain"], in: path) {
            let dirty = status.split(separator: "\n").contains {
                !$0.contains(Self.contextFolderName) && !$0.contains(Self.legacyContextFolderName)
            }
            if dirty { return false }
        }
        return true
    }

    /// The Verdi migration aliases the legacy worktree directory with a symlink. Git records
    /// the physical path, so comparing strings would miss registered slots and their locks.
    nonisolated static func samePath(_ registeredPath: String, _ path: URL) -> Bool {
        canonicalPath(URL(fileURLWithPath: registeredPath)) == canonicalPath(path)
    }

    /// Foundation does not resolve parent symlinks when the final component is missing.
    /// Resolve the nearest existing ancestor, then restore the missing path components.
    private nonisolated static func canonicalPath(_ path: URL) -> String {
        var ancestor = path.standardizedFileURL
        var missingComponents: [String] = []
        while ancestor.path != "/" && !FileManager.default.fileExists(atPath: ancestor.path) {
            missingComponents.append(ancestor.lastPathComponent)
            ancestor.deleteLastPathComponent()
        }
        var resolved = ancestor.resolvingSymlinksInPath()
        for component in missingComponents.reversed() { resolved.appendPathComponent(component) }
        return resolved.path
    }

    private func prepare(path: URL, clone: URL, target: PRCheckoutTarget, preparation: ReviewWorktreeLease.Preparation) throws {
        switch preparation {
        case .recreated:
            _ = try? runGit(["worktree", "remove", "--force", path.path], in: clone)
            try? FileManager.default.removeItem(at: path)
            fallthrough
        case .created:
            try runGit(["worktree", "add", "--detach", path.path, target.headSha], in: clone)
        case .reusedSameBranch, .reusedSwitched:
            // Same object store, so this is a pointer move plus a working-tree update
            try runGit(["checkout", "--quiet", "--detach", target.headSha], in: path)
            try runGit(["reset", "--quiet", "--hard", target.headSha], in: path)
            try runGit(["clean", "-fdq", "-e", Self.contextFolderName, "-e", Self.legacyContextFolderName], in: path)
        }
    }

    /// Keep current and legacy context folders out of git status in every worktree of this clone.
    private func ensureContextFolderExcluded(clone: URL) throws {
        let gitDir = try runGit(["rev-parse", "--git-common-dir"], in: clone).trimmingCharacters(in: .whitespacesAndNewlines)
        let excludeURL = URL(fileURLWithPath: gitDir, relativeTo: clone).appending(path: "info").appending(path: "exclude")
        let existing = (try? String(contentsOf: excludeURL, encoding: .utf8)) ?? ""
        let patterns = ["\(Self.contextFolderName)/", "\(Self.legacyContextFolderName)/"]
        let missing = patterns.filter { pattern in
            !existing.split(separator: "\n").contains(where: { $0 == pattern })
        }
        guard !missing.isEmpty else { return }
        try FileManager.default.createDirectory(at: excludeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let suffix = missing.joined(separator: "\n")
        try (existing + (existing.hasSuffix("\n") || existing.isEmpty ? "" : "\n") + suffix + "\n").write(to: excludeURL, atomically: true, encoding: .utf8)
    }

    private struct SlotMetadata: Codable {
        /// Envelope version of slot-N.json
        static let schemaVersion: StorageSchema.Version = 1
        var headBranch: String
        var headSha: String
        var prNumber: String
        var updatedAt: Date
    }

    private func readSlotMetadata(_ slotsRoot: URL, _ slot: Int) -> SlotMetadata? {
        guard let data = try? Data(contentsOf: metadataPath(slotsRoot, slot)) else { return nil }
        return try? StorageSchema.decode(SlotMetadata.self, from: data, version: SlotMetadata.schemaVersion)
    }

    private func writeSlotMetadata(_ slotsRoot: URL, _ slot: Int, target: PRCheckoutTarget) {
        let meta = SlotMetadata(headBranch: target.headBranch, headSha: target.headSha, prNumber: target.prNumber, updatedAt: Date())
        if let data = try? StorageSchema.encode(meta, version: SlotMetadata.schemaVersion) {
            try? data.write(to: metadataPath(slotsRoot, slot))
        }
    }

    /// Run git synchronously and return stdout; throws on non-zero exit. Hooks are off: slots
    /// share the clone's config, and a relative `core.hooksPath` (Husky sets `.husky`) resolves
    /// inside the checked-out PR, so a PR could ship a `post-checkout` hook that runs here.
    @discardableResult
    private nonisolated func runGit(_ arguments: [String], in directory: URL) throws -> String {
        try Self.git(Self.withoutHooks(arguments), in: directory)
    }

    nonisolated static func withoutHooks(_ arguments: [String]) -> [String] {
        ["-c", "core.hooksPath=/dev/null"] + arguments
    }

    /// The base branch name comes from GitHub and is the PR author's to choose in a fork-free
    /// repository, so it is passed after `--end-of-options`: a name such as `--upload-pack=…`
    /// stays a ref that does not exist instead of becoming a command.
    nonisolated static func fetchArguments(for target: PRCheckoutTarget) -> [String] {
        withoutHooks(["fetch", "--quiet", "--end-of-options", "origin",
                      "pull/\(target.prNumber)/head", target.baseBranch])
    }

    /// Whether `path` is a worktree whose clone still exists: its `.git` file names a gitdir on disk
    nonisolated static func isWorktreeOfAnotherClone(_ path: URL) -> Bool {
        guard let text = try? String(contentsOf: path.appending(path: ".git"), encoding: .utf8),
              let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) else { return false }
        let gitdir = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        return !gitdir.isEmpty && FileManager.default.fileExists(atPath: gitdir)
    }

    /// Ends the process group if it is still running after `seconds`: ssh under a stuck fetch holds
    /// stderr open, so ending git alone would not end the wait. The process is held weakly, because
    /// a cancelled work item stays queued, with what it captured, until its deadline: a strong
    /// capture kept every finished fetch and its two pipes alive for the whole timeout.
    nonisolated static func groupTerminationTimer(for process: Process,
                                                  after seconds: TimeInterval) -> DispatchWorkItem {
        let item = DispatchWorkItem { [weak process] in
            if let process, process.isRunning { process.terminateGroup() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: item)
        return item
    }

    /// Run git in a directory and return stdout; throws with stderr on a non-zero exit
    nonisolated static func git(_ arguments: [String], in directory: URL, repoPath: String? = nil,
                                timeout: TimeInterval? = nil) throws -> String {
        let process = try gitProcess(arguments, in: directory, repoPath: repoPath)
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let deadline = timeout.map { groupTerminationTimer(for: process, after: $0) }
        defer { deadline?.cancel() }
        let capture = try ExecutableFinder.runCapturingOutput(process)
        return try gitOutput(arguments, status: capture.terminationStatus,
                             stdout: capture.stdout, stderr: capture.stderr)
    }

    /// `git` for callers outside the pool: runs off the cooperative pool and stops the process
    /// when the calling task is cancelled.
    nonisolated static func gitAsync(_ arguments: [String], in directory: URL,
                                     timeout: TimeInterval? = nil) async throws -> String {
        let process = try gitProcess(arguments, in: directory, repoPath: nil)
        let output = try await AsyncProcessRunner.shared.run(process, timeout: timeout)
        return try gitOutput(arguments, status: output.status, stdout: output.stdout, stderr: output.stderr)
    }

    private nonisolated static func gitProcess(_ arguments: [String], in directory: URL,
                                               repoPath: String?) throws -> Process {
        guard let git = ExecutableFinder.find("git") else { throw ReviewWorktreeError.gitNotFound }
        let process = Process()
        process.executableURL = git
        process.arguments = arguments
        process.currentDirectoryURL = directory
        if let repoPath {
            guard let gh = ExecutableFinder.find("gh") else { throw ReviewWorktreeError.gitHubCLINotFound }
            process.arguments = githubCredentialArguments(gh: gh) + arguments
            ExecutableFinder.configureGitHubEnvironment(for: process, repoPath: repoPath)
            process.environment?["GIT_TERMINAL_PROMPT"] = "0"
        } else {
            ExecutableFinder.configureEnvironment(for: process)
        }
        process.standardInput = FileHandle.nullDevice
        return process
    }

    private nonisolated static func gitOutput(_ arguments: [String], status: Int32,
                                              stdout: Data, stderr: Data) throws -> String {
        guard status == 0 else {
            throw ReviewWorktreeError.gitFailed(
                command: arguments.joined(separator: " "),
                output: String(data: stderr, encoding: .utf8) ?? ""
            )
        }
        return String(data: stdout, encoding: .utf8) ?? ""
    }

    /// HTTPS GitHub fetches use gh's repository-selected identity. The empty helper resets
    /// inherited helpers for this host only; other hosts and SSH remotes retain their configuration.
    /// These options apply to one command and never write credentials or change Git configuration.
    nonisolated static func githubCredentialArguments(gh: URL) -> [String] {
        let quotedPath = "'" + gh.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return [
            "-c", "credential.https://github.com.helper=",
            "-c", "credential.https://github.com.helper=!\(quotedPath) auth git-credential"
        ]
    }
}

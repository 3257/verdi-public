import Foundation

// MARK: - Settings

/// Folders the app scans for local clones when a repository has no explicit path
enum LocalCloneSettings {
    private static let rootsKey = "review.clones.searchRoots"
    /// Where clones usually live. A missing folder costs nothing to skip, and Settings can
    /// name any others.
    static let defaultRoots = ["~/Developer", "~/Projects", "~/Code", "~/src", "~/WorkProjects"]

    /// Tilde-prefixed or absolute folders, scanned in order
    /// Adds folders to the search roots, keeping the order and ignoring ones already there.
    /// Paths under the home folder are stored tilde-relative, because that is how they read.
    static func addSearchRoots(_ paths: [String]) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let tilde = paths.map { $0.hasPrefix(home) ? "~" + $0.dropFirst(home.count) : $0[...] }.map(String.init)
        searchRoots += tilde.filter { !searchRoots.contains($0) }
    }

    static var searchRoots: [String] {
        get {
            guard var savedRoots = UserDefaults.standard.stringArray(forKey: rootsKey) else {
                return defaultRoots
            }

            // Preserve existing custom roots while adding newly introduced defaults once.
            // Persist the migration so a user can remove this folder later if they choose.
            let newlyAddedDefault = "~/WorkProjects"
            guard !savedRoots.contains(newlyAddedDefault) else { return savedRoots }
            savedRoots.append(newlyAddedDefault)
            UserDefaults.standard.set(savedRoots, forKey: rootsKey)
            return savedRoots
        }
        set {
            UserDefaults.standard.set(newValue, forKey: rootsKey)
            LocalCloneLocator.invalidateCache()
        }
    }
}

// MARK: - Results

/// Outcome of checking whether a folder is a usable clone of a given repository
enum LocalCloneStatus: Equatable, Sendable {
    case valid(origin: String)
    /// Same repository name under another owner: typical after an org transfer, which GitHub redirects
    case validDifferentOwner(origin: String)
    case missing
    case notARepository
    case noOriginRemote
    case wrongRepository(origin: String)

    var isValid: Bool {
        switch self {
        case .valid, .validDifferentOwner: return true
        default: return false
        }
    }

    /// Something worth showing even though the clone is usable
    var note: String? {
        if case .validDifferentOwner(let origin) = self {
            return "origin is \(origin); owner differs (moved repository?)"
        }
        return nil
    }

    /// Short human-readable reason when the clone cannot be used
    var problem: String? {
        switch self {
        case .valid, .validDifferentOwner: return nil
        case .missing: return "Folder does not exist"
        case .notARepository: return "No git repository at this path"
        case .noOriginRemote: return "Repository has no 'origin' remote (not a clone)"
        case .wrongRepository(let origin): return "origin points at \(origin), not this repository"
        }
    }
}

/// A clone the app decided to use for a repository
struct ResolvedClone: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        /// Set by the user in the repository editor
        case configured
        /// Found by scanning one of the search roots
        case discovered(root: String)
    }

    let path: URL
    let source: Source
    /// Set when the clone is usable but its origin owner differs from the configured one
    var note: String? = nil

    /// e.g. "found in ~/Developer" or "configured", plus any note
    var sourceDescription: String {
        let base: String
        switch source {
        case .configured: base = "configured"
        case .discovered(let root): base = "found in \(root)"
        }
        return note.map { "\(base); \($0)" } ?? base
    }
}

/// A git checkout found while scanning a search root
struct DiscoveredClone: Equatable, Sendable {
    let path: URL
    /// Lower-cased "owner/repo" derived from the origin URL
    let repoPath: String
    /// True for a main clone (`.git` directory), false for a linked worktree (`.git` file)
    let isMainClone: Bool
    /// 1 for a direct child of the root
    let depth: Int
    let root: String
}

// MARK: - Locator

struct LocalCloneInspection: Equatable, Sendable {
    var resolved: ResolvedClone?
    var discovered: DiscoveredClone?
    var status: LocalCloneStatus?
}

/// Settings owns the requesting tasks. Filesystem reads use a single utility worker rather than
/// MainActor or Swift's cooperative executor. An in-flight depth-limited scan may finish after
/// cancellation; cancelled views discard its reply, and subsequent lookups reuse the scan cache.
enum SettingsCloneLookup {
    struct Request: Hashable, Sendable {
        let repoPath: String
        let localPath: String?
        let roots: [String]
    }

    private static let worker: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.verdi.settings.clone-lookup"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 1
        return queue
    }()

    static func inspect(_ request: Request,
                        lookup: @escaping @Sendable (Request) -> LocalCloneInspection = inspectFiles) async -> LocalCloneInspection {
        guard !Task.isCancelled else { return LocalCloneInspection() }
        return await withCheckedContinuation { continuation in
            worker.addOperation { continuation.resume(returning: lookup(request)) }
        }
    }

    private static func inspectFiles(_ request: Request) -> LocalCloneInspection {
        if let path = request.localPath, !path.isEmpty {
            let expanded = (path as NSString).expandingTildeInPath
            let status = LocalCloneLocator.validate(clonePath: expanded, repoPath: request.repoPath)
            return LocalCloneInspection(resolved: status.isValid
                ? ResolvedClone(path: URL(fileURLWithPath: expanded), source: .configured, note: status.note) : nil,
                status: status)
        }
        guard let found = LocalCloneLocator.discover(repoPath: request.repoPath, roots: request.roots) else {
            return LocalCloneInspection()
        }
        let note = found.repoPath == request.repoPath.lowercased() ? nil : "origin is \(found.repoPath); owner differs (moved repository?)"
        return LocalCloneInspection(resolved: ResolvedClone(path: found.path, source: .discovered(root: found.root), note: note),
                                    discovered: found)
    }
}

/// Finds and validates local clones without spawning git: it reads `.git/config` directly.
enum LocalCloneLocator {
    /// How deep below a search root to look. 2 covers `~/Developer/group/repo`.
    static let maxDepth = 2
    /// Folder names never descended into
    private static let skippedFolders: Set<String> = ["node_modules", "Pods", "DerivedData", "build", ".build", "Carthage"]
    private static let cacheLifetime: TimeInterval = 30

    // MARK: Resolution

    /// The clone to use for a repository: a valid configured path wins, else the first discovered match.
    static func resolve(for repository: ConfiguredRepository, roots: [String] = LocalCloneSettings.searchRoots) -> ResolvedClone? {
        if let configured = repository.localPath, !configured.isEmpty {
            let expanded = (configured as NSString).expandingTildeInPath
            let status = validate(clonePath: expanded, repoPath: repository.repoPath)
            if status.isValid {
                return ResolvedClone(path: URL(fileURLWithPath: expanded), source: .configured, note: status.note)
            }
            // A configured but broken path is a user mistake worth surfacing; do not silently hop elsewhere
            return nil
        }
        guard let found = discover(repoPath: repository.repoPath, roots: roots) else { return nil }
        let note = found.repoPath == repository.repoPath.lowercased()
            ? nil : "origin is \(found.repoPath); owner differs (moved repository?)"
        return ResolvedClone(path: found.path, source: .discovered(root: found.root), note: note)
    }

    /// Validate that `clonePath` is a git checkout whose origin is `repoPath`
    static func validate(clonePath: String, repoPath: String) -> LocalCloneStatus {
        let url = URL(fileURLWithPath: (clonePath as NSString).expandingTildeInPath)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .missing
        }
        guard let configURL = gitConfigURL(forCheckout: url) else { return .notARepository }
        guard let text = try? String(contentsOf: configURL, encoding: .utf8),
              let origin = originURL(fromGitConfig: text) else {
            return .noOriginRemote
        }
        if remoteMatches(origin, repoPath: repoPath) { return .valid(origin: origin) }
        if repoNameMatches(origin, repoPath: repoPath) { return .validDifferentOwner(origin: origin) }
        return .wrongRepository(origin: origin)
    }

    // MARK: Discovery

    /// Best clone of `repoPath` below the roots: exact owner/repo before same-name-other-owner,
    /// main clones before worktrees, shallow before deep, then by path
    static func discover(repoPath: String, roots: [String] = LocalCloneSettings.searchRoots) -> DiscoveredClone? {
        let wanted = repoPath.lowercased()
        let wantedName = wanted.split(separator: "/").last.map(String.init) ?? wanted
        return scan(roots: roots)
            .filter { $0.repoPath == wanted || $0.repoPath.split(separator: "/").last.map(String.init) == wantedName }
            .sorted { lhs, rhs in
                let lExact = lhs.repoPath == wanted, rExact = rhs.repoPath == wanted
                if lExact != rExact { return lExact }
                if lhs.isMainClone != rhs.isMainClone { return lhs.isMainClone }
                if lhs.depth != rhs.depth { return lhs.depth < rhs.depth }
                return lhs.path.path.localizedStandardCompare(rhs.path.path) == .orderedAscending
            }
            .first
    }

    /// Every checkout below the roots, cached briefly because Settings asks for it on each render
    static func scan(roots: [String]) -> [DiscoveredClone] {
        let key = roots.joined(separator: "\n")
        if let cached = cache.withLock({ $0[key] }), Date().timeIntervalSince(cached.at) < cacheLifetime {
            return cached.clones
        }
        var found: [DiscoveredClone] = []
        for root in roots {
            let rootURL = URL(fileURLWithPath: (root as NSString).expandingTildeInPath)
            collect(under: rootURL, root: root, depth: 1, into: &found)
        }
        cache.withLock { $0[key] = (Date(), found) }
        return found
    }

    static func invalidateCache() {
        cache.withLock { $0.removeAll() }
    }

    private struct Cache: @unchecked Sendable {
        var entries: [String: (at: Date, clones: [DiscoveredClone])] = [:]
        subscript(key: String) -> (at: Date, clones: [DiscoveredClone])? {
            get { entries[key] }
            set { entries[key] = newValue }
        }
        mutating func removeAll() { entries.removeAll() }
    }
    private static let cache = LockedBox(Cache())

    private static func collect(under directory: URL, root: String, depth: Int, into found: inout [DiscoveredClone]) {
        guard depth <= maxDepth,
              let children = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
              ) else { return }
        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                  !skippedFolders.contains(child.lastPathComponent) else { continue }
            let gitEntry = child.appending(path: ".git")
            var gitIsDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: gitEntry.path, isDirectory: &gitIsDirectory) {
                // A checkout: record it (when origin is readable) and do not descend further
                if let configURL = gitConfigURL(forCheckout: child),
                   let text = try? String(contentsOf: configURL, encoding: .utf8),
                   let origin = originURL(fromGitConfig: text),
                   let repo = normalizedRepoPath(fromRemote: origin) {
                    found.append(DiscoveredClone(path: child, repoPath: repo, isMainClone: gitIsDirectory.boolValue, depth: depth, root: root))
                }
            } else {
                collect(under: child, root: root, depth: depth + 1, into: &found)
            }
        }
    }

    // MARK: Git plumbing without git

    /// Path of the config file for a checkout; follows `.git` files of linked worktrees to the common dir
    static func gitConfigURL(forCheckout checkout: URL) -> URL? {
        let gitEntry = checkout.appending(path: ".git")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: gitEntry.path, isDirectory: &isDirectory) else { return nil }
        if isDirectory.boolValue {
            return gitEntry.appending(path: "config")
        }
        // Linked worktree: ".git" is a file containing "gitdir: <path>"
        guard let text = try? String(contentsOf: gitEntry, encoding: .utf8),
              let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) else { return nil }
        let raw = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        let gitDir = raw.hasPrefix("/") ? URL(fileURLWithPath: raw) : checkout.appending(path: raw).standardizedFileURL
        // "commondir" points (usually relatively) at the main repository's .git
        if let common = try? String(contentsOf: gitDir.appending(path: "commondir"), encoding: .utf8) {
            let trimmed = common.trimmingCharacters(in: .whitespacesAndNewlines)
            let commonDir = trimmed.hasPrefix("/") ? URL(fileURLWithPath: trimmed) : gitDir.appending(path: trimmed).standardizedFileURL
            return commonDir.appending(path: "config")
        }
        return gitDir.appending(path: "config")
    }

    /// The `url` of `[remote "origin"]` in a git config file
    static func originURL(fromGitConfig text: String) -> String? {
        var inOrigin = false
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                let header = line.lowercased().replacing(" ", with: "").replacing("\t", with: "")
                inOrigin = header == "[remote\"origin\"]"
                continue
            }
            guard inOrigin, line.hasPrefix("url") else { continue }
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == "url" else { continue }
            return parts[1].trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    /// Whether a remote URL refers to `owner/repo`, whatever the host or protocol
    static func remoteMatches(_ remote: String, repoPath: String) -> Bool {
        normalizedRepoPath(fromRemote: remote) == repoPath.lowercased()
    }

    /// Whether only the repository name matches (owner differs)
    static func repoNameMatches(_ remote: String, repoPath: String) -> Bool {
        guard let normalized = normalizedRepoPath(fromRemote: remote) else { return false }
        return normalized.split(separator: "/").last == repoPath.lowercased().split(separator: "/").last
    }

    /// Lower-cased "owner/repo" from https, ssh:// or scp-style remotes; nil when it cannot be derived
    static func normalizedRepoPath(fromRemote remote: String) -> String? {
        var s = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if s.lowercased().hasSuffix(".git") { s.removeLast(4) }
        // scp-style "git@host:owner/repo" has a colon that is not part of a scheme
        if !s.contains("://"), let colon = s.firstIndex(of: ":") {
            s = s[..<colon] + "/" + s[s.index(after: colon)...]
        }
        let components = s.split(separator: "/").filter { !$0.isEmpty }
        guard components.count >= 2 else { return nil }
        return components.suffix(2).joined(separator: "/").lowercased()
    }
}

/// Minimal lock wrapper so the scan cache can be shared across threads
final class LockedBox<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()

    init(_ value: Value) { self.value = value }

    func withLock<T>(_ body: (inout Value) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }
}

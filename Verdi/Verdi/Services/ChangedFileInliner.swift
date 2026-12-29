import Foundation

// MARK: - Snapshot

/// Post-change contents of one file touched by the PR, handed to every agent
struct ReviewFileSnapshot: Equatable, Sendable {
    let path: String
    let contents: String
}

// MARK: - Inliner

/// Reads the changed files once, in the app, so the parallel agents do not each spend
/// a model turn per file reading the same code. A size budget keeps the prompt bounded:
/// above it, files stay on disk and agents read what they need themselves.
enum ChangedFileInliner {
    /// Files with more than this many changed paths are not inlined at all; the diff is enough
    static let maxFileCount = 40
    /// GitHub fetches run this many at a time in API mode
    private static let fetchConcurrency = 4
    /// Extensions never worth inlining even when they decode as text
    private static let skippedExtensions: Set<String> = [
        "pbxproj", "xcworkspacedata", "lock", "resolved", "png", "jpg", "jpeg", "gif", "pdf",
        "svg", "ico", "zip", "ipa", "jar", "mp4", "mov", "ttf", "otf", "woff", "woff2", "xcassets"
    ]

    // MARK: Selection

    /// Decide which files fit: diff order is kept, a file is inlined when it is under the
    /// per-file limit and still fits the remaining budget; everything else is listed as omitted.
    static func select(
        _ files: [(path: String, size: Int)],
        budget: Int = ReviewContextSettings.inlineFilesBudget,
        perFileLimit: Int = ReviewContextSettings.perFileLimit
    ) -> (inline: [String], omitted: [String]) {
        guard files.count <= maxFileCount else { return ([], files.map(\.path)) }
        var remaining = budget
        var inline: [String] = []
        var omitted: [String] = []
        for file in files {
            if isSkippedPath(file.path) || file.size > perFileLimit || file.size > remaining {
                omitted.append(file.path)
            } else {
                inline.append(file.path)
                remaining -= file.size
            }
        }
        return (inline, omitted)
    }

    /// Paths whose contents never help a reviewer
    static func isSkippedPath(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return skippedExtensions.contains(ext) || path.contains(".xcassets/")
    }

    /// Text sniff: UTF-8 without NUL bytes in the first 8 KB
    static func isLikelyText(_ data: Data) -> Bool {
        guard !data.isEmpty else { return true }
        if data.prefix(8_192).contains(0) { return false }
        return String(data: data, encoding: .utf8) != nil
    }

    // MARK: Local checkout

    /// Load the changed files from a worktree; missing, binary or oversized files are omitted
    static func load(paths: [String], from root: URL) -> (inlined: [ReviewFileSnapshot], omitted: [String]) {
        var sized: [(path: String, size: Int, data: Data)] = []
        var unreadable: [String] = []
        for path in paths {
            guard let data = readContainedFile(path, in: root), isLikelyText(data) else {
                unreadable.append(path)
                continue
            }
            sized.append((path, data.count, data))
        }
        let selection = select(sized.map { ($0.path, $0.size) })
        let byPath = Dictionary(uniqueKeysWithValues: sized.map { ($0.path, $0.data) })
        let inlined = selection.inline.compactMap { path -> ReviewFileSnapshot? in
            guard let data = byPath[path], let text = String(data: data, encoding: .utf8) else { return nil }
            return ReviewFileSnapshot(path: path, contents: text)
        }
        return (inlined, unreadable + selection.omitted)
    }

    /// The checkout holds untrusted PR content: a committed symlink, or a file under a
    /// symlinked directory, could otherwise inline a file from outside the worktree, such as
    /// a private key. Only regular files that resolve inside `root` are read.
    static func readContainedFile(_ path: String, in root: URL) -> Data? {
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        let url = root.appending(path: path).standardizedFileURL
        guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]),
              values.isSymbolicLink == false, values.isRegularFile == true else { return nil }
        let resolved = url.resolvingSymlinksInPath()
        guard resolved.path.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/") else { return nil }
        return try? Data(contentsOf: resolved)
    }

    // MARK: GitHub API

    /// Fetch the changed files at the head SHA with `gh api`, write copies under `directory/files/`
    /// so agents can Read what is not inlined, and return the snapshots that fit the budget.
    static func fetchFromGitHub(
        paths: [String],
        repoPath: String,
        sha: String,
        into directory: URL
    ) async -> (inlined: [ReviewFileSnapshot], omitted: [String]) {
        guard paths.count <= maxFileCount, let gh = ExecutableFinder.find("gh") else { return ([], paths) }
        let candidates = paths.filter { !isSkippedPath($0) }
        var fetched: [String: Data] = [:]

        // A few at a time so a big PR does not open dozens of gh processes at once
        for start in stride(from: 0, to: candidates.count, by: fetchConcurrency) {
            let slice = candidates[start..<min(start + fetchConcurrency, candidates.count)]
            await withTaskGroup(of: (String, Data?).self) { group in
                for path in slice {
                    group.addTask { (path, await fetchOne(path: path, repoPath: repoPath, sha: sha, gh: gh)) }
                }
                for await (path, data) in group {
                    if let data { fetched[path] = data }
                }
            }
        }

        // Copies on disk for anything the agents may still want to read
        let filesRoot = directory.appending(path: "files")
        let rootPrefix = filesRoot.standardizedFileURL.path + "/"
        for (path, data) in fetched {
            let target = filesRoot.appending(path: path)
            // Paths come from the PR's diff; nothing lands outside the staging folder
            guard target.standardizedFileURL.path.hasPrefix(rootPrefix) else { continue }
            try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: target)
        }

        let sized = paths.compactMap { path -> (path: String, size: Int)? in
            guard let data = fetched[path], isLikelyText(data) else { return nil }
            return (path, data.count)
        }
        let selection = select(sized)
        let inlined = selection.inline.compactMap { path -> ReviewFileSnapshot? in
            guard let data = fetched[path], let text = String(data: data, encoding: .utf8) else { return nil }
            return ReviewFileSnapshot(path: path, contents: text)
        }
        let inlinedSet = Set(selection.inline)
        return (inlined, paths.filter { !inlinedSet.contains($0) })
    }

    /// One `gh api .../contents/<path>?ref=<sha>` call, base64-decoded
    private static func fetchOne(path: String, repoPath: String, sha: String, gh: URL) async -> Data? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = gh
                let escaped = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
                process.arguments = [
                    "api", "repos/\(repoPath)/contents/\(escaped)?ref=\(sha)",
                    "--jq", ".content"
                ]
                ExecutableFinder.configureGitHubEnvironment(for: process, repoPath: repoPath)
                process.standardInput = FileHandle.nullDevice
                let out = Pipe()
                process.standardOutput = out
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: nil)
                    return
                }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard process.terminationStatus == 0, let base64 = String(data: data, encoding: .utf8) else {
                    continuation.resume(returning: nil)
                    return
                }
                // The API wraps base64 at 60 columns; strip whitespace before decoding
                let compact = base64.filter { !$0.isWhitespace }
                continuation.resume(returning: Data(base64Encoded: compact))
            }
        }
    }
}

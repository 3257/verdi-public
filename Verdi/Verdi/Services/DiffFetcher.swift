import Foundation

/// Fetches PR diff using the GitHub CLI
enum DiffFetcher {

    enum DiffFetchError: LocalizedError {
        case ghNotFound
        case cliError(String)
        case emptyDiff
        /// GitHub said the repository or pull request does not exist, which is also what it says
        /// when the account in use cannot see it.
        case notVisible(repoPath: String, account: String?)

        var errorDescription: String? {
            switch self {
            case .ghNotFound:
                return "GitHub CLI (gh) not found. Install with: brew install gh"
            case .cliError(let message):
                return "GitHub CLI error: \(message)"
            case .emptyDiff:
                return "No diff available for this PR"
            case .notVisible(let repoPath, let account):
                return DiffFetchError.notVisibleMessage(repoPath: repoPath, account: account)
            }
        }

        /// Says who looked, because "not found" almost always means "not visible to this
        /// account" rather than "gone": gh runs every call as one account, and the other one may
        /// be the one with access.
        static func notVisibleMessage(repoPath: String, account: String?) -> String {
            let who = account.map { "the gh account \($0)" } ?? "gh's active account"
            return "No diff: GitHub says \(repoPath) does not exist for \(who). "
                + "If another of your gh accounts can see it, set this repository's GitHub Account "
                + "in Settings → Repositories."
        }

        /// gh reports both a missing repository and one you cannot see as a 404.
        static func isNotFound(_ message: String) -> Bool {
            message.contains("HTTP 404") || message.localizedCaseInsensitiveContains("Could not resolve to a Repository")
        }
    }

    /// Fetch the diff for a PR
    /// - Parameters:
    ///   - prNumber: The PR number (e.g., "123")
    ///   - repoPath: The repository path (e.g., "owner/repo")
    /// - Returns: The raw diff text
    static func fetchDiff(prNumber: String, repoPath: String) async throws -> String {
        try await runDiffCommand(["pr", "diff", prNumber, "-R", repoPath], repoPath: repoPath)
    }

    /// The PR diff as it was at `headSha`: GitHub's three-dot comparison runs from the merge base
    /// of the PR's base and that commit, which is what the PR showed when `headSha` was its head
    static func fetchDiff(repoPath: String, baseSha: String, headSha: String) async throws -> String {
        try await runDiffCommand(
            ["api", "-H", "Accept: application/vnd.github.diff", "repos/\(repoPath)/compare/\(baseSha)...\(headSha)"],
            repoPath: repoPath
        )
    }

    private static func runDiffCommand(_ arguments: [String], repoPath: String) async throws -> String {
        guard let ghPath = ExecutableFinder.find("gh") else {
            throw DiffFetchError.ghNotFound
        }

        let process = Process()
        process.executableURL = ghPath
        process.arguments = arguments

        ExecutableFinder.configureGitHubEnvironment(for: process, repoPath: repoPath)

        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        let (outputData, errorData, status) = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data, Data, Int32), Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let capture = try ExecutableFinder.runCapturingOutput(process)
                    continuation.resume(returning: (capture.stdout, capture.stderr, capture.terminationStatus))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        guard status == 0 else {
            let errorMessage = String(data: errorData, encoding: .utf8) ?? "Unknown error"
            if DiffFetchError.isNotFound(errorMessage) {
                throw DiffFetchError.notVisible(
                    repoPath: repoPath,
                    account: GitHubAccountRouter.account(forRepoPath: repoPath)
                )
            }
            throw DiffFetchError.cliError(errorMessage)
        }

        let diffText = String(data: outputData, encoding: .utf8) ?? ""

        if diffText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw DiffFetchError.emptyDiff
        }

        return diffText
    }

    /// Fetch and parse the diff for a PR
    /// - Parameters:
    ///   - prNumber: The PR number
    ///   - repoPath: The repository path
    /// - Returns: Parsed PRDiff structure
    static func fetchParsedDiff(prNumber: String, repoPath: String) async throws -> PRDiff {
        let diffText = try await fetchDiff(prNumber: prNumber, repoPath: repoPath)
        let files = DiffParser.parse(diffText)
        return PRDiff(files: files)
    }

    /// Fetch and parse the diff for a PR with caching support
    ///
    /// Uses commit SHA as part of the cache key for automatic invalidation
    /// when the PR is updated. Falls back to non-cached fetch if no commit SHA
    /// is provided.
    ///
    /// - Parameters:
    ///   - prNumber: The PR number
    ///   - repoPath: The repository path
    ///   - commitSha: The commit SHA for cache key (optional)
    /// - Returns: Parsed PRDiff structure (from cache or fresh fetch)
    static func fetchCachedParsedDiff(
        prNumber: String,
        repoPath: String,
        commitSha: String?
    ) async throws -> PRDiff {
        try await fetchCachedParsedDiff(commitSha: commitSha, cache: .shared, sources: CommitDiffSources(
            commitRange: { try await GitHubService.fetchPRCommitRange(prNumber: prNumber, repoPath: repoPath) },
            currentDiff: { try await fetchDiff(prNumber: prNumber, repoPath: repoPath) },
            diffAtCommit: { base, head in try await fetchDiff(repoPath: repoPath, baseSha: base, headSha: head) },
            cacheKey: { DiffCacheKey(repoPath: repoPath, prNumber: prNumber, commitSha: $0) }
        ))
    }

    /// The GitHub calls behind a diff at a given commit, injectable so the choice between them
    /// can be tested without gh
    struct CommitDiffSources: Sendable {
        var commitRange: @Sendable () async throws -> (baseSha: String, headSha: String)
        var currentDiff: @Sendable () async throws -> String
        var diffAtCommit: @Sendable (_ baseSha: String, _ headSha: String) async throws -> String
        var cacheKey: @Sendable (_ commitSha: String) -> DiffCacheKey
    }

    /// The diff at `commitSha`, which findings' lines and posted comments refer to. `gh pr diff`
    /// returns the PR's current diff, so after a push it no longer matches the reviewed commit:
    /// then the diff comes from GitHub's comparison at that commit instead. A diff that cannot be
    /// tied to `commitSha` is returned but never cached under it.
    static func fetchCachedParsedDiff(
        commitSha: String?,
        cache: DiffCache,
        sources: CommitDiffSources
    ) async throws -> PRDiff {
        guard let sha = commitSha else {
            return PRDiff(files: DiffParser.parse(try await sources.currentDiff()))
        }
        let key = sources.cacheKey(sha)
        if let cached = await cache.get(key: key) {
            return cached
        }

        guard let range = try? await sources.commitRange() else {
            // The head is unknown, so the current diff may not be the reviewed one
            return PRDiff(files: DiffParser.parse(try await sources.currentDiff()))
        }
        let text = range.headSha.caseInsensitiveCompare(sha) == .orderedSame
            ? try await sources.currentDiff()
            : try await sources.diffAtCommit(range.baseSha, sha)
        let diff = PRDiff(files: DiffParser.parse(text))
        await cache.set(key: key, diff: diff)
        return diff
    }
}

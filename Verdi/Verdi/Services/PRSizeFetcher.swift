import Foundation

/// The number of lines added and deleted in a PR
struct PRSize {
    let additions: Int
    let deletions: Int

    /// Total lines changed (additions + deletions)
    var totalChangedLines: Int { additions + deletions }
}

/// Fetches PR size (additions/deletions) via the `gh` CLI
enum PRSizeFetcher {

    /// Fetch the PR size using: gh pr view <number> -R <repo> --json additions,deletions
    /// Returns nil on failure (caller should fall back to single-pass).
    static func fetchSize(prNumber: String, repoPath: String) async -> PRSize? {
        guard let ghPath = ExecutableFinder.find("gh") else {
            return nil
        }

        let process = Process()
        process.executableURL = ghPath
        process.arguments = [
            "pr", "view", prNumber,
            "--repo", repoPath,
            "--json", "additions,deletions"
        ]
        ExecutableFinder.configureGitHubEnvironment(for: process, repoPath: repoPath)

        do {
            let output = try await AsyncProcessRunner.shared.run(process, timeout: 60)
            guard output.status == 0, !output.stdout.isEmpty else { return nil }
            let data = output.stdout

            let json = try JSONDecoder().decode(PRSizeJSON.self, from: data)
            return PRSize(additions: json.additions, deletions: json.deletions)
        } catch {
            return nil
        }
    }

    /// Resolve the effective execution strategy based on preset strategy and PR size.
    /// Returns true for parallel, false for single-pass.
    static func shouldUseParallel(strategy: ReviewStrategy, prSize: PRSize?, changedFiles: Int = 0) -> Bool {
        ReviewTiering.tier(strategy: strategy, lines: prSize?.totalChangedLines, files: changedFiles).isParallel
    }

    // MARK: - Private

    private struct PRSizeJSON: Codable {
        let additions: Int
        let deletions: Int
    }
}

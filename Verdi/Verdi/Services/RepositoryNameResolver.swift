import Foundation

/// A read-only check of the editor's unsaved identity selection. Never posts a comment.
enum RepositoryAccessCheck {
    struct Result: Sendable {
        var succeeded: Bool
        var message: String
    }

    static func run(repoPath: String, account: String?, profileID: UUID?) async -> Result {
        let process = Process()
        // Do not consult saved repository overrides: the editor may have a different selection.
        ExecutableFinder.configureGitHubEnvironment(for: process)
        var token = process.environment?["GH_TOKEN"]
        if let profileID {
            token = CredentialStoreProvider.shared.githubToken(for: profileID, instance: .default)
        } else if let account = account ?? GitHubAccountRouter.automaticAccount(forRepoPath: repoPath) {
            token = await GitHubCLIAccounts.fetchToken(forAccount: account)
        } else if token == nil {
            token = await activeAccountToken()
        }
        guard let token, !token.isEmpty else {
            return Result(succeeded: false, message: "No credential available. Choose another account or token, or sign in with gh auth login.")
        }
        guard repoPath.split(separator: "/").count == 2,
              let url = URL(string: "https://api.github.com/repos/\(repoPath)") else {
            return Result(succeeded: false, message: "Enter a repository as owner/name.")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let response = response as? HTTPURLResponse else {
                return Result(succeeded: false, message: "GitHub did not return a valid response. Try again.")
            }
            switch response.statusCode {
            case 200..<300:
                return Result(succeeded: true, message: "Repository access confirmed. This read-only check does not post comments or verify every posting permission. Save to apply your selection.")
            case 401:
                return Result(succeeded: false, message: "GitHub rejected this credential. Sign in again or choose another account or token.")
            case 403, 404:
                return Result(succeeded: false, message: "This identity cannot access the repository, or the repository path is incorrect. Check the account, organization SSO authorization, and owner/name.")
            default:
                return Result(succeeded: false, message: "GitHub access check failed (HTTP \(response.statusCode)). Try again later.")
            }
        } catch {
            return Result(succeeded: false, message: "Could not connect to GitHub. Check your connection and try again.")
        }
    }

    private static func activeAccountToken() async -> String? {
        let accounts = await GitHubCLIAccounts.available()
        guard let active = accounts.first(where: { $0.host == "github.com" && $0.isActive }) else { return nil }
        return await GitHubCLIAccounts.fetchToken(forAccount: active.login)
    }
}

/// Resolves the name GitHub currently uses for a repository.
///
/// A repository moved to another organisation keeps answering reads at its old path through a
/// redirect, but a POST there gets HTTP 307 and the GitHub CLI will not re-send the body. So
/// anything that writes (posting comments) asks for the canonical name first. Answers are cached
/// for the life of the process; a lookup failure falls back to the configured path.
actor RepositoryNameResolver {
    static let shared = RepositoryNameResolver()

    private var cache: [String: String] = [:]

    /// "owner/name" as GitHub reports it today; the input when the lookup fails
    func canonicalPath(for repoPath: String) async -> String {
        let key = repoPath.lowercased()
        if let cached = cache[key] { return cached }
        let output = await GitHubIdentityStore.runGH(["repo", "view", repoPath, "--json", "nameWithOwner", "-q", ".nameWithOwner"], repoPath: repoPath)
        guard let resolved = Self.parse(output) else { return repoPath }
        cache[key] = resolved
        return resolved
    }

    /// Whether GitHub knows the repository under a different owner or name than configured
    func movedPath(for repoPath: String) async -> String? {
        let canonical = await canonicalPath(for: repoPath)
        return canonical.lowercased() == repoPath.lowercased() ? nil : canonical
    }

    func forget(_ repoPath: String) {
        cache.removeValue(forKey: repoPath.lowercased())
    }

    /// One trimmed "owner/name" line, or nil for anything else
    nonisolated static func parse(_ output: String?) -> String? {
        guard let line = output?.split(separator: "\n").first?.trimmingCharacters(in: .whitespacesAndNewlines),
              line.split(separator: "/").count == 2, !line.contains(" ") else { return nil }
        return line
    }
}

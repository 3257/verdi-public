import Foundation
import os

/// Picks which gh account a call about a repository should run as.
///
/// gh runs everything as its active account, so a repository owned by an organisation the other
/// account belongs to answers "not found". Rather than make that every operator's problem, the
/// owner is matched against what each account can reach: its own login for personal
/// repositories, and the organisations it is a member of.
///
/// A repository that names an account in Settings always wins. Routing only fills the gap.
enum GitHubAccountRouter {

    /// What one account can reach, as gh reports it.
    struct Reach: Equatable, Sendable {
        let login: String
        /// Organisations the account is a member of, lowercased
        let organisations: Set<String>

        /// gh compares owners case-insensitively, as GitHub does.
        func reaches(owner: String) -> Bool {
            let owner = owner.lowercased()
            return owner == login.lowercased() || organisations.contains(owner)
        }
    }

    /// The account to run a call about `repoPath` as, or nil to leave gh's active account alone.
    ///
    /// Order: the repository's own choice, then the only account that can reach the owner, then
    /// nothing. "The only account" matters: when several accounts reach an owner, any of them
    /// works and the active one is as good a choice as a guess.
    static func account(forRepoPath repoPath: String?) -> String? {
        if let named = RepositoryOverrideIndex.githubAccount(forRepoPath: repoPath) { return named }
        return automaticAccount(forRepoPath: repoPath)
    }

    /// Automatic routing without the saved override, for an editor testing App default.
    static func automaticAccount(forRepoPath repoPath: String?) -> String? {
        guard let owner = owner(ofRepoPath: repoPath) else { return nil }
        // Environment setup runs on the command-launch path. It must only consult a snapshot;
        // organization membership is fetched asynchronously when gh accounts are refreshed.
        return routedAccount(forOwner: owner, reaches: cache.value)
    }

    /// Pure form, so the routing rules can be tested without gh.
    static func routedAccount(forOwner owner: String, reaches: [Reach]) -> String? {
        let matches = reaches.filter { $0.reaches(owner: owner) }
        guard matches.count == 1 else { return nil }
        return matches[0].login
    }

    /// "owner/repo" → "owner"
    static func owner(ofRepoPath repoPath: String?) -> String? {
        guard let repoPath, let slash = repoPath.firstIndex(of: "/") else { return nil }
        let owner = String(repoPath[..<slash])
        return owner.isEmpty ? nil : owner
    }

    // MARK: - What each account reaches

    private static let cache = ReachCache()

    /// Refreshes membership off the command-launch path, once per account-list refresh.
    static func refreshReaches(for accounts: [GitHubCLIAccount]) {
        let refreshID = UUID()
        cache.beginRefresh(id: refreshID)
        let task = Task(priority: .utility) {
            var reaches: [Reach] = []
            for account in accounts {
                guard !Task.isCancelled else { return }
                let organisations = await organisations(for: account)
                guard !Task.isCancelled else { return }
                reaches.append(Reach(
                    login: account.login,
                    organisations: Set(organisations.map { $0.lowercased() })
                ))
            }
            cache.store(reaches, id: refreshID)
        }
        cache.attach(task, id: refreshID)
    }

    /// Fetch organizations with URLSession so cancelling a refresh also cancels its network work.
    private static func organisations(for account: GitHubCLIAccount) async -> [String] {
        guard let token = await GitHubCLIAccounts.fetchToken(forAccount: account.login) else { return [] }
        let host = account.host.lowercased()
        let base = host == "github.com" ? "https://api.github.com" : "https://\(host)/api/v3"
        var page = 1
        var logins: [String] = []
        while !Task.isCancelled {
            guard let url = URL(string: "\(base)/user/orgs?per_page=100&page=\(page)") else { return logins }
            var request = URLRequest(url: url)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                      let payload = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return logins }
                let current = payload.compactMap { $0["login"] as? String }
                logins.append(contentsOf: current)
                guard current.count == 100 else { break }
                page += 1
            } catch {
                return logins
            }
        }
        return logins
    }

    /// One login per line, as `--jq .[].login` prints them.
    static func parseOrganisations(from output: String) -> [String] {
        output
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.contains(where: \.isWhitespace) }
    }

    /// Holds the last complete snapshot while a refresh runs, so routing never sees an empty gap.
    final class ReachCache: Sendable {
        private struct State: Sendable {
            var reaches: [Reach] = []
            var activeID: UUID?
            var task: Task<Void, Never>?
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        var value: [Reach] { state.withLock { $0.reaches } }

        func beginRefresh(id: UUID) {
            let previous = state.withLock { state -> Task<Void, Never>? in
                let previous = state.task
                state.task = nil
                state.activeID = id
                return previous
            }
            previous?.cancel()
        }

        func attach(_ task: Task<Void, Never>, id: UUID) {
            let shouldCancel = state.withLock { state -> Bool in
                guard state.activeID == id else { return true }
                state.task = task
                return false
            }
            if shouldCancel { task.cancel() }
        }

        func store(_ reaches: [Reach], id: UUID) {
            state.withLock { state in
                guard state.activeID == id else { return }
                state.reaches = reaches
                state.task = nil
                state.activeID = nil
            }
        }
    }
}

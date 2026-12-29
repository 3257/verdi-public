import Foundation

/// DEBUG-only: Pre-populated credential store with fake GitHub accounts.
/// No Keychain access. Reads from fixture JSON at --ui-fixture-root/credentials.json.
final class FixtureCredentialStore: CredentialStoreProtocol, @unchecked Sendable {
    private let storageLock = NSLock()
    private var storage: [String: String]

    init() {
        // Load from fixture file if present
        let initialStorage: [String: String]
        let path = FixtureContext.shared?.fixtureRoot
            .appendingPathComponent("credentials.json").path ?? ""
        if let data = FileManager.default.contents(atPath: path),
           let creds = try? JSONDecoder().decode([String: String].self, from: data) {
            initialStorage = creds
        } else {
            // Default fixture credentials
            initialStorage = [
                "github_repo": "fixture/repo-a",
                "github_token": "ghp_fixture_token_a_b_c_d_e_f_g_h_i_j_k_l_m_n_o_p",
                "account_primary_token": "ghp_fixture_primary_account_token",
                "account_secondary_token": "ghp_fixture_secondary_account_token"
            ]
        }
        storage = initialStorage
    }

    private func withStorageLock<T>(_ body: () -> T) -> T {
        storageLock.lock()
        defer { storageLock.unlock() }
        return body()
    }

    // MARK: - GitHub Settings
    var githubRepo: String? {
        get { withStorageLock { storage["github_repo"] } }
        set { withStorageLock { storage["github_repo"] = newValue } }
    }

    var githubToken: String? {
        get { withStorageLock { storage["github_token"] } }
        set { withStorageLock { storage["github_token"] = newValue } }
    }

    func githubRepoSource() -> CredentialStore.CredentialSource {
        withStorageLock { storage["github_repo"] != nil ? .appSettings : .notSet }
    }

    func githubTokenSource() -> CredentialStore.CredentialSource {
        withStorageLock { storage["github_token"] != nil ? .appSettings : .notSet }
    }

    var bitriseToken: String? {
        get { withStorageLock { storage["bitrise_token"] } }
        set { withStorageLock { storage["bitrise_token"] = newValue } }
    }

    // MARK: - Instance-Specific GitHub Credentials
    func githubToken(for instance: ConfiguredGitHubInstance) -> String? {
        withStorageLock { storage["account_\(instance.credentialKeyPrefix)_token"] }
    }

    func setGithubToken(_ value: String?, for instance: ConfiguredGitHubInstance) {
        withStorageLock { storage["account_\(instance.credentialKeyPrefix)_token"] = value }
    }

    func deleteCredentials(for instance: ConfiguredGitHubInstance) {
        withStorageLock { storage.removeValue(forKey: "account_\(instance.credentialKeyPrefix)_token") }
    }

    func hasCredentials(for instance: ConfiguredGitHubInstance) -> Bool {
        githubToken(for: instance) != nil
    }

    @discardableResult
    func migrateLegacyCredentials(to instance: ConfiguredGitHubInstance) -> Bool {
        guard let token = githubToken else { return false }
        setGithubToken(token, for: instance)
        return true
    }

    func effectiveGithubToken(for instance: ConfiguredGitHubInstance) -> String? {
        githubToken(for: instance) ?? githubToken
    }

    func effectiveGithubTokenSource(for instance: ConfiguredGitHubInstance) -> CredentialStore.CredentialSource {
        if githubToken(for: instance) != nil { return .appSettings }
        return githubTokenSource()
    }

    func githubTokenProfiles(for instance: ConfiguredGitHubInstance) -> [GitHubTokenProfile] {
        let prefix = "\(instance.credentialKeyPrefix)_\(GitHubTokenProfile.keyPrefix)_"
        return withStorageLock {
            storage.compactMap { key, name in
                guard key.hasPrefix(prefix), key.hasSuffix("_name"),
                      let id = UUID(uuidString: String(key.dropFirst(prefix.count).dropLast("_name".count))) else {
                    return nil
                }
                return GitHubTokenProfile(id: id, name: name)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    func githubToken(for profileID: UUID, instance: ConfiguredGitHubInstance) -> String? {
        withStorageLock { storage[profileKey(profileID, instance: instance, field: "token")] }
    }

    func saveGithubTokenProfile(_ profile: GitHubTokenProfile, token: String, for instance: ConfiguredGitHubInstance) {
        withStorageLock {
            storage[profileKey(profile.id, instance: instance, field: "name")] = profile.name
            storage[profileKey(profile.id, instance: instance, field: "token")] = token
        }
    }

    func deleteGithubTokenProfile(_ profileID: UUID, for instance: ConfiguredGitHubInstance) {
        withStorageLock {
            storage.removeValue(forKey: profileKey(profileID, instance: instance, field: "name"))
            storage.removeValue(forKey: profileKey(profileID, instance: instance, field: "token"))
        }
    }

    private func profileKey(_ profileID: UUID, instance: ConfiguredGitHubInstance, field: String) -> String {
        "\(instance.credentialKeyPrefix)_\(GitHubTokenProfile.keyPrefix)_\(profileID.uuidString)_\(field)"
    }

    // MARK: - Migration
    func migrateToAccessibleAfterFirstUnlock() {
        // No-op — no Keychain in fixture mode
    }
}

private extension GitHubTokenProfile {
    static var keyPrefix: String { "token_profile" }
}
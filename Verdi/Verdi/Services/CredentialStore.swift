import Foundation
import Security

/// A named GitHub PAT profile. The secret itself is stored separately in Keychain.
struct GitHubTokenProfile: Identifiable, Hashable, Sendable {
    let id: UUID
    var name: String
}

// MARK: - Protocol

/// Protocol abstraction for credential storage
/// Allows injection of mock implementations for testing
/// Sendable so services that run off the main actor can hold a store; the implementations are
/// backed by the Keychain and UserDefaults, which are safe to call from any thread
protocol CredentialStoreProtocol: Sendable {
    // MARK: - Bitrise Settings
    /// Bitrise personal access token. Read only to look up the failing tests of an optional check.
    var bitriseToken: String? { get set }

    // MARK: - Instance-Specific GitHub Credentials
    func githubToken(for instance: ConfiguredGitHubInstance) -> String?
    func setGithubToken(_ value: String?, for instance: ConfiguredGitHubInstance)
    func hasCredentials(for instance: ConfiguredGitHubInstance) -> Bool
    /// Token the app should actually use for GitHub requests. Resolution order:
    /// instance token in Keychain → legacy global token in Keychain.
    func effectiveGithubToken(for instance: ConfiguredGitHubInstance) -> String?
    /// Where `effectiveGithubToken(for:)` found its value
    func effectiveGithubTokenSource(for instance: ConfiguredGitHubInstance) -> CredentialStore.CredentialSource
    func githubTokenProfiles(for instance: ConfiguredGitHubInstance) -> [GitHubTokenProfile]
    func githubToken(for profileID: UUID, instance: ConfiguredGitHubInstance) -> String?
    func saveGithubTokenProfile(_ profile: GitHubTokenProfile, token: String, for instance: ConfiguredGitHubInstance)
    func deleteGithubTokenProfile(_ profileID: UUID, for instance: ConfiguredGitHubInstance)
}

// MARK: - Shared Provider

/// Provides a shared credential store instance for the app.
/// Starts with memory storage until the application explicitly activates Keychain storage.
enum CredentialStoreProvider {
    /// The shared credential store instance.
    /// Creating library services does not itself activate the operating system's Keychain.
    nonisolated(unsafe) static var shared: CredentialStoreProtocol = {
#if FIXTURE_RUNTIME
        // Fixture binary only (compiled out of production): no Keychain access.
        if FixtureContext.shared?.isActive == true {
            return FixtureCredentialStore()
        }
#endif
        return MockCredentialStore()
    }()

    /// Explicitly switches to the production credential store (uses Keychain).
    static func useProductionStore() {
#if FIXTURE_RUNTIME
        shared = FixtureCredentialStore()
#else
        shared = CredentialStore()
#endif
    }
}

// MARK: - Production Implementation

final class CredentialStore: CredentialStoreProtocol, @unchecked Sendable {

    /// Serializes access to `credentialsCache`. Keychain calls are thread-safe on their own;
    /// the in-memory cache is not, and this store is used from arbitrary threads (it is
    /// `@unchecked Sendable` by protocol), so every cache read and write goes through this lock.
    private let cacheLock = NSLock()

    // MARK: - GitHub Token (for REST API)

    /// Legacy global GitHub Personal Access Token stored in Keychain.
    var githubToken: String? {
        get { keychainValue(for: "github_token") }
        set { setKeychainValue(newValue, for: "github_token") }
    }

    func githubTokenSource() -> CredentialSource {
        if keychainValue(for: "github_token") != nil {
            return .appSettings
        }
        return .notSet
    }

    // MARK: - Bitrise Token

    var bitriseToken: String? {
        get { keychainValue(for: "bitrise_token") }
        set { setKeychainValue(newValue, for: "bitrise_token") }
    }

    // MARK: - Instance-Specific GitHub Credentials

    /// Get token credential for a specific GitHub instance
    func githubToken(for instance: ConfiguredGitHubInstance) -> String? {
        keychainValue(for: "\(instance.credentialKeyPrefix)_token")
    }

    /// Set token credential for a specific GitHub instance
    func setGithubToken(_ value: String?, for instance: ConfiguredGitHubInstance) {
        setKeychainValue(value, for: "\(instance.credentialKeyPrefix)_token")
    }

    /// Check if credentials are set for a specific GitHub instance
    func hasCredentials(for instance: ConfiguredGitHubInstance) -> Bool {
        githubToken(for: instance) != nil
    }

    /// Instance token first, then the legacy global token; both are stored in Keychain.
    func effectiveGithubToken(for instance: ConfiguredGitHubInstance) -> String? {
        githubToken(for: instance) ?? githubToken
    }

    func effectiveGithubTokenSource(for instance: ConfiguredGitHubInstance) -> CredentialSource {
        if githubToken(for: instance) != nil {
            return .appSettings
        }
        return githubTokenSource()
    }

    func githubTokenProfiles(for instance: ConfiguredGitHubInstance) -> [GitHubTokenProfile] {
        let prefix = "\(instance.credentialKeyPrefix)_\(GitHubTokenProfile.keyPrefix)_"
        return loadAllCredentials().compactMap { key, name in
            guard key.hasPrefix(prefix), key.hasSuffix("_name"),
                  let id = UUID(uuidString: String(key.dropFirst(prefix.count).dropLast("_name".count))) else {
                return nil
            }
            return GitHubTokenProfile(id: id, name: name)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func githubToken(for profileID: UUID, instance: ConfiguredGitHubInstance) -> String? {
        keychainValue(for: profileKey(profileID, instance: instance, field: "token"))
    }

    func saveGithubTokenProfile(_ profile: GitHubTokenProfile, token: String, for instance: ConfiguredGitHubInstance) {
        setKeychainValue(profile.name, for: profileKey(profile.id, instance: instance, field: "name"))
        setKeychainValue(token, for: profileKey(profile.id, instance: instance, field: "token"))
    }

    func deleteGithubTokenProfile(_ profileID: UUID, for instance: ConfiguredGitHubInstance) {
        setKeychainValue(nil, for: profileKey(profileID, instance: instance, field: "name"))
        setKeychainValue(nil, for: profileKey(profileID, instance: instance, field: "token"))
    }

    private func profileKey(_ profileID: UUID, instance: ConfiguredGitHubInstance, field: String) -> String {
        "\(instance.credentialKeyPrefix)_\(GitHubTokenProfile.keyPrefix)_\(profileID.uuidString)_\(field)"
    }


    enum CredentialSource: String {
        case appSettings = "App Settings"
        case environmentVariable = "Environment Variable"
        case notSet = "Not Set"
    }

    // MARK: - Unified Keychain Storage

    /// Single keychain item key for all credentials (reduces authorization prompts to one)
    private static let unifiedKeychainKey = "all_credentials"

    /// In-memory cache of credentials to avoid repeated keychain reads
    private var credentialsCache: [String: String]?

    /// Load all credentials from keychain (single read, single authorization prompt).
    /// Empty when the Keychain cannot be read right now.
    private func loadAllCredentials() -> [String: String] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return loadAllCredentialsUnlocked() ?? [:]
    }

    /// Caller must hold `cacheLock`. Nil when the Keychain could not be read (locked, denied
    /// prompt): nothing is cached, so a later call retries, and callers must not write.
    private func loadAllCredentialsUnlocked() -> [String: String]? {
        if let cache = credentialsCache {
            return cache
        }

        let current = readUnifiedItem(service: AppIdentity.keychainService)
        switch Self.unifiedLoadDecision(currentStatus: current.status, current: current.credentials) {
        case .unreadable:
            Logger.warning("Credentials", "Keychain read failed; credentials left untouched",
                           context: ["status": "\(current.status)"])
            return nil
        case let .use(credentials):
            credentialsCache = credentials
            return credentials
        case .absent:
            break
        }

        // Fall back to legacy per-key storage and migrate
        let legacyCredentials = loadLegacyCredentials()
        if !legacyCredentials.isEmpty {
            credentialsCache = legacyCredentials
            if saveUnifiedCredentials(legacyCredentials) {
                cleanupLegacyCredentials(keys: Array(legacyCredentials.keys))
            }
        }

        return legacyCredentials
    }

    private func readUnifiedItem(service: String) -> (status: OSStatus, credentials: [String: String]?) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: Self.unifiedKeychainKey,
            kSecReturnData as String: true
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        let credentials = status == errSecSuccess
            ? (result as? Data).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }
            : nil
        return (status, credentials)
    }

    /// Updates the item in place, so a failed write never leaves the user with no item at all.
    /// An empty set is still written: the item's presence is what stops a legacy migration from
    /// running again and restoring deleted tokens.
    @discardableResult
    private func saveUnifiedCredentials(_ credentials: [String: String]) -> Bool {
        guard let data = try? JSONEncoder().encode(credentials) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: AppIdentity.keychainService,
            kSecAttrAccount as String: Self.unifiedKeychainKey
        ]
        // The accessibility attribute keeps authorization across sessions
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            Logger.warning("Credentials", "Keychain write failed", context: ["status": "\(status)"])
            return false
        }
        return true
    }

    /// Load credentials from legacy per-key storage (for migration)
    private func loadLegacyCredentials() -> [String: String] {
        var credentials: [String: String] = [:]
        let legacyKeys = [
            "github_repo", "github_token"
        ]

        for key in legacyKeys {
            if let value = legacyKeychainValue(for: key, service: AppIdentity.keychainService) {
                credentials[key] = value
            }
        }

        return credentials
    }

    private func cleanupLegacyCredentials(keys: [String]) {
        for key in keys {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: AppIdentity.keychainService,
                kSecAttrAccount as String: key
            ]
            SecItemDelete(query as CFDictionary)
        }
    }

    /// Read from legacy per-key keychain storage
    private func legacyKeychainValue(for key: String, service: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            return nil
        }

        return value
    }

    private func keychainValue(for key: String) -> String? {
        let credentials = loadAllCredentials()
        return credentials[key]
    }

    private func setKeychainValue(_ value: String?, for key: String) {
        cacheLock.lock()
        defer { cacheLock.unlock() }

        // Saving over an unreadable Keychain would replace every other stored token with this one
        guard var credentials = loadAllCredentialsUnlocked() else {
            Logger.warning("Credentials", "Keychain unreadable; credential change not saved")
            return
        }

        if let value = value, !value.isEmpty {
            credentials[key] = value
        } else {
            credentials.removeValue(forKey: key)
        }

        credentialsCache = credentials
        saveUnifiedCredentials(credentials)
    }
}

// MARK: - Cold Load Decision

extension CredentialStore {
    /// What a cold load does with the unified item.
    enum UnifiedLoadDecision: Equatable {
        /// A read failed for a reason other than "not found". Writing now could replace
        /// credentials that exist but could not be read, so nothing may be written.
        case unreadable
        case absent
        case use([String: String])
    }

    static func unifiedLoadDecision(currentStatus: OSStatus, current: [String: String]?) -> UnifiedLoadDecision {
        if currentStatus == errSecSuccess, let current {
            return .use(current)
        }
        // An item that exists but does not decode cannot be recovered; treat it as absent so the
        // next save replaces it.
        guard currentStatus == errSecSuccess || currentStatus == errSecItemNotFound else { return .unreadable }
        return .absent
    }
}

// MARK: - Mock Implementation for Testing

/// Mock implementation for testing - returns empty/test values without Keychain access
final class MockCredentialStore: CredentialStoreProtocol, @unchecked Sendable {
    // Mock is also shared across threads in tests (GitHubViewModel etc.); same lock-discipline
    // as CredentialStore so concurrent tests are TSan-clean. Leaf accessors lock individually.
    private let storageLock = NSLock()

    private func withStorageLock<T>(_ body: () -> T) -> T {
        storageLock.lock()
        defer { storageLock.unlock() }
        return body()
    }

    // In-memory storage for tests
    private var storage: [String: String] = [:]

    // MARK: - GitHub Settings
    var githubToken: String? {
        get { withStorageLock { storage["github_token"] } }
        set { withStorageLock { storage["github_token"] = newValue } }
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
        withStorageLock { storage["\(instance.credentialKeyPrefix)_token"] }
    }

    func setGithubToken(_ value: String?, for instance: ConfiguredGitHubInstance) {
        withStorageLock { storage["\(instance.credentialKeyPrefix)_token"] = value }
    }

    func hasCredentials(for instance: ConfiguredGitHubInstance) -> Bool {
        githubToken(for: instance) != nil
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
}

private extension GitHubTokenProfile {
    static var keyPrefix: String { "token_profile" }
}

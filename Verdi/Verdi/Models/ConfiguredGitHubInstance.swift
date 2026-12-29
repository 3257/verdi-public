import Foundation

/// Represents a configured GitHub instance (github.com or GitHub Enterprise)
struct ConfiguredGitHubInstance: Identifiable, Codable, Hashable {
    let id: UUID
    var displayName: String
    var baseURL: String
    var isEnabled: Bool
    var defaultRepo: String?

    /// Prefix for Keychain credential keys
    var credentialKeyPrefix: String {
        "github_\(id.uuidString)"
    }

    /// Whether this is a GitHub Enterprise instance (not github.com)
    var isEnterprise: Bool {
        !baseURL.contains("github.com") && !baseURL.contains("api.github.com")
    }

    init(
        id: UUID = UUID(),
        displayName: String,
        baseURL: String = "https://api.github.com",
        isEnabled: Bool = true,
        defaultRepo: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.baseURL = baseURL
        self.isEnabled = isEnabled
        self.defaultRepo = defaultRepo
    }

    /// Create default GitHub.com instance
    static var `default`: ConfiguredGitHubInstance {
        ConfiguredGitHubInstance(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000100")!,
            displayName: "GitHub",
            baseURL: "https://api.github.com"
        )
    }
}

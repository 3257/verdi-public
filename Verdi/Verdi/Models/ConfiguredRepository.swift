import Foundation

/// A user-configured GitHub repository to list and review pull requests from
struct ConfiguredRepository: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var displayName: String
    var owner: String
    var repoName: String
    var tags: [String]
    var isEnabled: Bool
    /// Explicit opt-in for automatic watching, independent of browsing.
    var isWatched: Bool
    var serviceType: GitServiceType
    var instanceURL: String?
    /// Local clone used to prepare review worktrees; reviews fall back to the API without it
    var localPath: String?
    /// How findings are labelled for this repository; nil follows the app default
    var severityScheme: SeverityScheme?
    /// Repository rules, guidance files and Agent Context overrides for its reviews
    var reviewGuidance: RepositoryReviewGuidance?
    /// gh account login to run this repository's CLI calls as; nil uses gh's active account.
    /// gh keeps several accounts per host but only one is active, so a repository the other
    /// account owns is invisible without this.
    var githubAccount: String?
    /// Keychain PAT profile for this repository; takes precedence over `githubAccount`.
    var githubTokenProfileID: UUID?
    /// Review provider for this repository; nil follows the app default in Review settings.
    var reviewProvider: PRReviewProviderType?
    /// Custom provider executable/arguments when this repository selects Custom Command.
    var reviewProviderCommand: String?
    var reviewProviderArguments: String?
    /// Provider-owned settings keyed by stable provider ID. Legacy Claude/Codex fields remain
    /// below for migration and existing UI compatibility.
    var providerConfigurations: [String: PRReviewProviderConfiguration]
    /// Claude configuration for this repository's reviews; nil follows the app default
    var claudeConfig: ClaudeConfigSettings.Choice?
    /// Configuration folder when `claudeConfig` is `.custom`
    var claudeConfigPath: String?
    /// Codex home folder for this repository; nil follows the app default.
    var codexHomePath: String?
    /// Reasoning effort for this repository's reviews, overriding the per-tier app setting for
    /// every tier. nil follows that setting; "" means this repository inherits the CLI default.
    var reviewEffort: String?
    /// Finding revalidation overrides, scoped by provider; absent fields follow global settings.
    var verificationOverrides: [String: FindingVerificationOverride]
    /// Review preset this repository's reviews use unless one is chosen when starting them.
    /// nil follows the preset selected in Settings.
    var defaultPresetId: UUID?
    /// Per-repository cap for simultaneous batch reviews; nil follows the app-wide cap.
    var batchReviewConcurrencyOverride: Int?
    /// Earlier `owner/repo` names of this repository after a rename or a move to another owner.
    /// Review memory counts findings recorded under them as this repository's own history.
    var previousRepoPaths: [String]

    var repoPath: String { "\(owner)/\(repoName)" }

    /// The clone reviews will use: the configured path when valid, else one found under the search roots
    var resolvedClone: ResolvedClone? { LocalCloneLocator.resolve(for: self) }

    /// Whether a usable local clone is available (configured or discovered)
    var hasLocalClone: Bool { resolvedClone != nil }

    init(
        id: UUID = UUID(),
        displayName: String,
        owner: String,
        repoName: String,
        tags: [String] = [],
        isEnabled: Bool = true,
        isWatched: Bool = false,
        serviceType: GitServiceType = .github,
        instanceURL: String? = nil,
        localPath: String? = nil,
        severityScheme: SeverityScheme? = nil,
        reviewGuidance: RepositoryReviewGuidance? = nil,
        githubAccount: String? = nil,
        githubTokenProfileID: UUID? = nil,
        reviewProvider: PRReviewProviderType? = nil,
        reviewProviderCommand: String? = nil,
        reviewProviderArguments: String? = nil,
        providerConfigurations: [String: PRReviewProviderConfiguration] = [:],
        claudeConfig: ClaudeConfigSettings.Choice? = nil,
        claudeConfigPath: String? = nil,
        codexHomePath: String? = nil,
        reviewEffort: String? = nil,
        verificationOverrides: [String: FindingVerificationOverride] = [:],
        defaultPresetId: UUID? = nil,
        batchReviewConcurrencyOverride: Int? = nil,
        previousRepoPaths: [String] = []
    ) {
        self.id = id
        self.displayName = displayName
        self.owner = owner
        self.repoName = repoName
        self.tags = tags
        self.isEnabled = isEnabled
        self.isWatched = isWatched
        self.serviceType = serviceType
        self.instanceURL = instanceURL
        self.localPath = localPath
        self.severityScheme = severityScheme
        self.reviewGuidance = reviewGuidance
        self.githubAccount = githubAccount
        self.githubTokenProfileID = githubTokenProfileID
        self.reviewProvider = reviewProvider
        self.reviewProviderCommand = reviewProviderCommand
        self.reviewProviderArguments = reviewProviderArguments
        self.providerConfigurations = providerConfigurations
        self.claudeConfig = claudeConfig
        self.claudeConfigPath = claudeConfigPath
        self.codexHomePath = codexHomePath
        self.reviewEffort = reviewEffort
        self.verificationOverrides = verificationOverrides
        self.defaultPresetId = defaultPresetId
        self.batchReviewConcurrencyOverride = batchReviewConcurrencyOverride
        self.previousRepoPaths = previousRepoPaths
    }

    // MARK: - Custom Codable for Migration

    enum CodingKeys: String, CodingKey {
        case id, displayName, owner, repoName, tags, isEnabled, serviceType, instanceURL, localPath, severityScheme, reviewGuidance
        case githubAccount, githubTokenProfileID, reviewProvider, reviewProviderCommand, reviewProviderArguments
        case providerConfigurations
        case claudeConfig, claudeConfigPath, codexHomePath, reviewEffort, defaultPresetId
        case batchReviewConcurrencyOverride
        case isWatched
        case verificationOverrides
        case previousRepoPaths
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        displayName = try container.decode(String.self, forKey: .displayName)
        owner = try container.decode(String.self, forKey: .owner)
        repoName = try container.decode(String.self, forKey: .repoName)
        tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        isWatched = try container.decodeIfPresent(Bool.self, forKey: .isWatched) ?? false
        serviceType = try container.decodeIfPresent(GitServiceType.self, forKey: .serviceType) ?? .github
        instanceURL = try container.decodeIfPresent(String.self, forKey: .instanceURL)
        localPath = try container.decodeIfPresent(String.self, forKey: .localPath)
        severityScheme = try container.decodeIfPresent(SeverityScheme.self, forKey: .severityScheme)
        reviewGuidance = try container.decodeIfPresent(RepositoryReviewGuidance.self, forKey: .reviewGuidance)
        githubAccount = try container.decodeIfPresent(String.self, forKey: .githubAccount)
        githubTokenProfileID = try container.decodeIfPresent(UUID.self, forKey: .githubTokenProfileID)
        reviewProvider = try container.decodeIfPresent(PRReviewProviderType.self, forKey: .reviewProvider)
        reviewProviderCommand = try container.decodeIfPresent(String.self, forKey: .reviewProviderCommand)
        reviewProviderArguments = try container.decodeIfPresent(String.self, forKey: .reviewProviderArguments)
        providerConfigurations = try container.decodeIfPresent([String: PRReviewProviderConfiguration].self, forKey: .providerConfigurations) ?? [:]
        claudeConfig = try container.decodeIfPresent(ClaudeConfigSettings.Choice.self, forKey: .claudeConfig)
        claudeConfigPath = try container.decodeIfPresent(String.self, forKey: .claudeConfigPath)
        codexHomePath = try container.decodeIfPresent(String.self, forKey: .codexHomePath)
        reviewEffort = try container.decodeIfPresent(String.self, forKey: .reviewEffort)
        verificationOverrides = try container.decodeIfPresent([String: FindingVerificationOverride].self, forKey: .verificationOverrides) ?? [:]
        defaultPresetId = try container.decodeIfPresent(UUID.self, forKey: .defaultPresetId)
        batchReviewConcurrencyOverride = try container.decodeIfPresent(Int.self, forKey: .batchReviewConcurrencyOverride)
        previousRepoPaths = try container.decodeIfPresent([String].self, forKey: .previousRepoPaths) ?? []
    }
}

extension ConfiguredRepository {
    /// Nothing is configured until someone adds a repository, in Settings or from their GitHub
    /// teams. An app that arrives knowing about repositories its owner cannot see is worse than
    /// an empty list.
    static let defaults: [ConfiguredRepository] = []
}

extension ConfiguredRepository {
    /// `owner/repo` when `text` has exactly that shape, else nil. GitHub names use letters,
    /// digits, `-`, `_` and `.`.
    static func repoPathShape(_ text: String) -> String? {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/", omittingEmptySubsequences: false)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0.unicodeScalars.allSatisfy(allowed.contains) }) else { return nil }
        return "\(parts[0])/\(parts[1])"
    }

    /// One `owner/repo` per line (commas also split) as previous names. Invalid entries come back in
    /// `rejected`; duplicates and the repository's own current name are dropped, ignoring case.
    static func parsePreviousRepoPaths(_ text: String, excluding current: String) -> (paths: [String], rejected: [String]) {
        let words = text.split(whereSeparator: { $0 == "\n" || $0 == "," })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var seen: Set<String> = [current.lowercased()]
        var paths: [String] = [], rejected: [String] = []
        for word in words {
            guard let path = repoPathShape(word) else { rejected.append(word); continue }
            if seen.insert(path.lowercased()).inserted { paths.append(path) }
        }
        return (paths, rejected)
    }
}

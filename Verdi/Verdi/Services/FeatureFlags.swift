import Foundation
import SwiftUI

/// Manages feature flags for enabling/disabling app modules
/// Persists state to UserDefaults for user preferences
@MainActor
@Observable
final class FeatureFlags {
    static let shared = FeatureFlags()

    // MARK: - Integration Features

    /// GitHub PR integration
    var githubEnabled: Bool {
        didSet { save(githubEnabled, for: .github) }
    }

    /// Name the failing tests of an optional Bitrise check in a review. Off until the user opts in.
    var bitriseEnabled: Bool {
        didSet { save(bitriseEnabled, for: .bitrise) }
    }

    // MARK: - GitHub Connection

    /// How the app connects to and authenticates with GitHub.
    /// See `GitHubAuthMode` for the available options.
    var githubAuthMode: GitHubAuthMode {
        didSet { defaults.set(githubAuthMode.rawValue, forKey: FeatureKey.githubAuthMode.rawValue) }
    }

    /// Show and apply GitHub team review-request filters in saved queries.
    var teamQueryFilterEnabled: Bool {
        didSet { save(teamQueryFilterEnabled, for: .teamQueryFilter) }
    }

    /// Show and apply the legacy ticket-prefix query filter.
    var ticketPrefixQueryFilterEnabled: Bool {
        didSet { save(ticketPrefixQueryFilterEnabled, for: .ticketPrefixQueryFilter) }
    }

    // MARK: - AI Features

    /// Single PR review with AI
    var prReviewEnabled: Bool {
        didSet { save(prReviewEnabled, for: .prReview) }
    }

    /// Batch PR review (multiple PRs at once)
    var batchPRReviewEnabled: Bool {
        didSet { save(batchPRReviewEnabled, for: .batchPRReview) }
    }

    // MARK: - Display Settings

    /// Number of parent folders to show in file path display (0 = filename only, 1 = parent + filename)
    var filePathDisplayDepth: Int {
        didSet { defaults.set(filePathDisplayDepth, forKey: FeatureKey.filePathDisplayDepth.rawValue) }
    }

    // MARK: - Feature Keys

    private enum FeatureKey: String, CaseIterable {
        case github = "feature.github.enabled"
        case bitrise = "feature.bitrise.enabled"
        case githubAuthMode = "feature.github.authMode"
        case teamQueryFilter = "feature.github.teamQueryFilter.enabled"
        case ticketPrefixQueryFilter = "feature.github.ticketPrefixQueryFilter.enabled"
        case prReview = "feature.prReview.enabled"
        case batchPRReview = "feature.batchPRReview.enabled"
        case filePathDisplayDepth = "feature.filePathDisplayDepth"

        var displayName: String {
            switch self {
            case .github: return "GitHub Integration"
            case .bitrise: return "Bitrise Integration"
            case .githubAuthMode: return "GitHub Connection"
            case .teamQueryFilter: return "Team Filter"
            case .ticketPrefixQueryFilter: return "Ticket Prefix Filter"
            case .prReview: return "PR Review"
            case .batchPRReview: return "Batch PR Review"
            case .filePathDisplayDepth: return "File Path Depth"
            }
        }

        var description: String {
            switch self {
            case .github: return "Query and browse GitHub pull requests"
            case .bitrise: return "Name the failing tests of an optional Bitrise check in a review"
            case .githubAuthMode: return "How the app authenticates with GitHub"
            case .teamQueryFilter: return "Filter repository pull requests by requested GitHub team"
            case .ticketPrefixQueryFilter: return "Filter pull request titles by a Jira-style prefix"
            case .prReview: return "Review PRs with AI assistance"
            case .batchPRReview: return "Review multiple PRs in one batch"
            case .filePathDisplayDepth: return "Parent folders to show in file paths"
            }
        }

        var icon: String {
            switch self {
            case .github: return "arrow.triangle.pull"
            case .bitrise: return "checkmark.seal"
            case .githubAuthMode: return "network"
            case .teamQueryFilter: return "person.3"
            case .ticketPrefixQueryFilter: return "tag"
            case .prReview: return "brain.head.profile"
            case .batchPRReview: return "rectangle.stack"
            case .filePathDisplayDepth: return "folder"
            }
        }
    }

    // MARK: - Initialization

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        // Load saved values or default to true (all features enabled by default)
        self.githubEnabled = defaults.object(forKey: FeatureKey.github.rawValue) as? Bool ?? true
        self.bitriseEnabled = defaults.object(forKey: FeatureKey.bitrise.rawValue) as? Bool ?? false
        // Defaults to the gh CLI session; migrates the old REST/CLI boolean if present
        self.githubAuthMode = GitHubAuthMode.current(defaults: defaults)
        self.teamQueryFilterEnabled = defaults.object(forKey: FeatureKey.teamQueryFilter.rawValue) as? Bool ?? true
        self.ticketPrefixQueryFilterEnabled = defaults.object(forKey: FeatureKey.ticketPrefixQueryFilter.rawValue) as? Bool ?? true
        self.prReviewEnabled = defaults.object(forKey: FeatureKey.prReview.rawValue) as? Bool ?? true
        self.batchPRReviewEnabled = defaults.object(forKey: FeatureKey.batchPRReview.rawValue) as? Bool ?? true

        // Display settings with default of 1 (parent + filename)
        let savedDepth = defaults.integer(forKey: FeatureKey.filePathDisplayDepth.rawValue)
        self.filePathDisplayDepth = savedDepth == 0 ? 1 : savedDepth
    }

    // MARK: - Persistence

    private func save(_ value: Bool, for key: FeatureKey) {
        defaults.set(value, forKey: key.rawValue)
    }

    /// Reset all features to their default state: enabled, except the opt-in Bitrise integration
    func resetToDefaults() {
        githubEnabled = true
        bitriseEnabled = false
        githubAuthMode = .ghCLI  // Default to the gh CLI session
        teamQueryFilterEnabled = true
        ticketPrefixQueryFilterEnabled = true
        prReviewEnabled = true
        batchPRReviewEnabled = true
        filePathDisplayDepth = 1  // Default to parent + filename
    }

    // MARK: - Feature Groups

    /// All integration features (services)
    var integrationFeatures: [(key: String, name: String, description: String, icon: String, isEnabled: Binding<Bool>)] {
        [
            (FeatureKey.github.rawValue, FeatureKey.github.displayName, FeatureKey.github.description, FeatureKey.github.icon,
             Binding(get: { self.githubEnabled }, set: { self.githubEnabled = $0 })),
            (FeatureKey.bitrise.rawValue, FeatureKey.bitrise.displayName, FeatureKey.bitrise.description, FeatureKey.bitrise.icon,
             Binding(get: { self.bitriseEnabled }, set: { self.bitriseEnabled = $0 }))
        ]
    }

    /// All AI-powered features
    var aiFeatures: [(key: String, name: String, description: String, icon: String, isEnabled: Binding<Bool>)] {
        [
            (FeatureKey.prReview.rawValue, FeatureKey.prReview.displayName, FeatureKey.prReview.description, FeatureKey.prReview.icon,
             Binding(get: { self.prReviewEnabled }, set: { self.prReviewEnabled = $0 })),
            (FeatureKey.batchPRReview.rawValue, FeatureKey.batchPRReview.displayName, FeatureKey.batchPRReview.description, FeatureKey.batchPRReview.icon,
             Binding(get: { self.batchPRReviewEnabled }, set: { self.batchPRReviewEnabled = $0 }))
        ]
    }

    // MARK: - Convenience Checks

    /// Whether any PR review feature is enabled
    var anyPRReviewEnabled: Bool {
        prReviewEnabled || batchPRReviewEnabled
    }

    /// Whether the reviewed PRs section should be shown
    var showReviewedPRsSection: Bool {
        githubEnabled && prReviewEnabled
    }
}

// MARK: - GitHub Auth Mode

/// How the app connects to GitHub and which credential it uses.
///
/// Lives next to `FeatureFlags` because it is persisted through the same UserDefaults store;
/// keeping it here also avoids a `project.pbxproj` edit for a 60-line enum.
enum GitHubAuthMode: String, CaseIterable, Identifiable, Sendable {
    /// Use the `gh` CLI with the session created by `gh auth login`.
    /// Any `GH_TOKEN` / `GITHUB_TOKEN` in the environment is stripped so the session wins.
    case ghCLI = "ghCLI"

    /// Use the `gh` CLI, but authenticate it with the stored Personal Access Token
    /// (passed as `GH_TOKEN`). Useful for a second account or when `gh auth login` is not possible.
    case ghCLIWithToken = "ghCLIWithToken"

    /// Call the GitHub REST API directly with the Personal Access Token.
    /// Falls back to the `gh` CLI (with the token) when a REST call fails.
    case restAPI = "restAPI"

    var id: String { rawValue }

    /// UserDefaults key holding the selected mode
    static let defaultsKey = "feature.github.authMode"

    /// Pre-mode boolean setting: `true` meant "prefer REST API", `false` meant "gh CLI"
    static let legacyPreferRESTAPIKey = "feature.github.preferRESTAPI"

    /// Short name shown in pickers
    var displayName: String {
        switch self {
        case .ghCLI: return "gh CLI session"
        case .ghCLIWithToken: return "gh CLI with token"
        case .restAPI: return "REST API with token"
        }
    }

    /// One-line explanation shown under the picker
    var description: String {
        switch self {
        case .ghCLI:
            return "Recommended. Uses the signed-in gh CLI session first. PAT profiles are optional per-repository fallbacks: select one for a repo if the CLI account cannot access it. The default PAT is not automatically used in this mode."
        case .ghCLIWithToken:
            return "Runs gh with the app's default Personal Access Token as GH_TOKEN instead of the signed-in CLI session."
        case .restAPI:
            return "Uses the app's default Personal Access Token for direct GitHub API calls, then falls back to gh CLI if an API request fails."
        }
    }

    /// Whether this mode needs a Personal Access Token to work
    var requiresToken: Bool {
        self != .ghCLI
    }

    /// Whether this mode runs the `gh` executable (always true: REST mode still falls back to it)
    var usesGHCLI: Bool {
        true
    }

    /// Read the current mode from UserDefaults, migrating the legacy REST/CLI boolean if needed.
    /// - Parameter defaults: The defaults store to read (injectable for tests)
    static func current(defaults: UserDefaults = .standard) -> GitHubAuthMode {
        if let raw = defaults.string(forKey: defaultsKey), let mode = GitHubAuthMode(rawValue: raw) {
            return mode
        }
        // Migrate: old "prefer REST API" boolean maps onto the REST mode
        if let legacy = defaults.object(forKey: legacyPreferRESTAPIKey) as? Bool {
            let migrated: GitHubAuthMode = legacy ? .restAPI : .ghCLI
            defaults.set(migrated.rawValue, forKey: defaultsKey)
            defaults.removeObject(forKey: legacyPreferRESTAPIKey)
            return migrated
        }
        return .ghCLI
    }
}

import Foundation

/// The per-repository overrides that subprocess setup needs, readable from any thread.
///
/// `ConfigurationStore` is main-actor isolated, but the environment for a `gh` or review provider
/// launch is built wherever the call happens. Rather than hop to the main actor while
/// assembling a process, the store publishes a snapshot here whenever the repositories change.
enum RepositoryOverrideIndex {

    /// What a repository overrides. Absent entries mean "follow the app default".
    struct Overrides: Equatable, Sendable {
        var githubAccount: String?
        var githubTokenProfileID: UUID?
        var reviewProvider: PRReviewProviderType?
        var reviewProviderCommand: String?
        var reviewProviderArguments: String?
        var providerConfigurations: [String: PRReviewProviderConfiguration] = [:]
        var claudeConfig: ClaudeConfigSettings.Choice?
        var claudeConfigPath: String?
        var codexHomePath: String?
        var reviewEffort: String?
        var defaultPresetId: UUID?
    }

    private static let state = State()

    /// Replaces the snapshot. Called by `ConfigurationStore` on load and on every save.
    static func update(from repositories: [ConfiguredRepository]) {
        state.replace(with: snapshot(of: repositories))
    }

    /// The pure mapping, so a test can check it without a store.
    /// Repository paths are compared case-insensitively, as GitHub treats them.
    static func snapshot(of repositories: [ConfiguredRepository]) -> [String: Overrides] {
        var result: [String: Overrides] = [:]
        for repo in repositories {
            let overrides = Overrides(
                githubAccount: repo.githubAccount,
                githubTokenProfileID: repo.githubTokenProfileID,
                reviewProvider: repo.reviewProvider,
                reviewProviderCommand: repo.reviewProviderCommand,
                reviewProviderArguments: repo.reviewProviderArguments,
                providerConfigurations: repo.providerConfigurations,
                claudeConfig: repo.claudeConfig,
                claudeConfigPath: repo.claudeConfigPath,
                codexHomePath: repo.codexHomePath,
                reviewEffort: repo.reviewEffort,
                defaultPresetId: repo.defaultPresetId
            )
            guard overrides != Overrides() else { continue }
            result[repo.repoPath.lowercased()] = overrides
        }
        return result
    }

    static func overrides(forRepoPath repoPath: String?) -> Overrides {
        guard let repoPath else { return Overrides() }
        return state.value(for: repoPath.lowercased()) ?? Overrides()
    }

    /// The preset this repository's reviews use unless the person starting one chose another.
    static func defaultPresetId(forRepoPath repoPath: String?) -> UUID? {
        overrides(forRepoPath: repoPath).defaultPresetId
    }

    /// The gh account this repository's CLI calls should run as, if it names one.
    static func githubAccount(forRepoPath repoPath: String?) -> String? {
        overrides(forRepoPath: repoPath).githubAccount
    }

    static func githubTokenProfileID(forRepoPath repoPath: String?) -> UUID? {
        overrides(forRepoPath: repoPath).githubTokenProfileID
    }

    private final class State: @unchecked Sendable {
        private var overrides: [String: Overrides] = [:]
        private let lock = NSLock()

        func replace(with newValue: [String: Overrides]) {
            lock.lock(); defer { lock.unlock() }
            overrides = newValue
        }

        func value(for key: String) -> Overrides? {
            lock.lock(); defer { lock.unlock() }
            return overrides[key]
        }
    }
}

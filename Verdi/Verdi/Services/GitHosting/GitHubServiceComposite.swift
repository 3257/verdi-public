import Foundation

/// Composite GitHub service that picks REST or gh CLI based on `GitHubAuthMode`.
///
/// - `.ghCLI` and `.ghCLIWithToken`: gh CLI only (the token, if any, is injected as `GH_TOKEN`
///   by `ExecutableFinder.configureGitHubEnvironment`)
/// - `.restAPI`: REST API first, gh CLI fallback when REST fails (rate limits, auth issues)
/// - REST is never used without a Personal Access Token
final class GitHubServiceComposite: GitHostingService, Sendable {

    // MARK: - GitHostingService Properties

    let serviceType: GitServiceType = .github
    let baseURL: URL
    let instanceId: UUID

    // MARK: - Private Properties

    private let restService: GitHubRESTService?
    private let cliAdapter: GitHubCLIServiceAdapter

    // MARK: - Initialization

    /// Create a composite service with optional REST and required CLI fallback
    /// - Parameters:
    ///   - instance: GitHub instance configuration
    ///   - credentialStore: Credential storage for tokens
    init(instance: ConfiguredGitHubInstance, credentialStore: CredentialStoreProtocol) {
        self.instanceId = instance.id
        self.baseURL = URL(string: instance.baseURL) ?? GitServiceType.github.defaultBaseURL

        // Create CLI adapter (always available)
        self.cliAdapter = GitHubCLIServiceAdapter(instance: instance, credentialStore: credentialStore)

        // Read the auth mode directly from UserDefaults to avoid FeatureFlags' actor isolation
        let authMode = GitHubAuthMode.current()

        // Create the REST service for REST mode even when there is no app-wide token: a
        // repository may select its own saved PAT profile. Missing credentials still fall back
        // to the CLI adapter at request time.
        if authMode == .restAPI {
            self.restService = GitHubRESTService(instance: instance, credentialStore: credentialStore)
        } else {
            self.restService = nil
        }
    }

    /// Create with explicit services (for testing)
    init(
        restService: GitHubRESTService?,
        cliAdapter: GitHubCLIServiceAdapter,
        baseURL: URL,
        instanceId: UUID
    ) {
        self.restService = restService
        self.cliAdapter = cliAdapter
        self.baseURL = baseURL
        self.instanceId = instanceId
    }

    // MARK: - Pull Request Operations

    func listPullRequests(query: PRQuery) async throws -> PRSearchResult {
        // REST search results omit requested reviewers. Use the CLI whenever filtering depends on
        // that metadata so "Needs me" and team filters remain accurate in every connection mode.
        if query.requiresReviewMetadata || query.involvement == .needsMe || !query.requestedTeamPaths.isEmpty {
            return try await cliAdapter.listPullRequests(query: query)
        }
        if let rest = restService {
            do {
                return try await rest.listPullRequests(query: query)
            } catch {
                // REST failed, fall back to CLI silently
            }
        }
        return try await cliAdapter.listPullRequests(query: query)
    }

    // MARK: - WorkItem Detail (for backwards compatibility)

    /// Fetch detailed information for a WorkItem (for WorkItemDetailView)
    func fetchDetail(for item: WorkItem) async throws -> WorkItemDetail {
        // Always use CLI adapter for WorkItem compatibility
        return try await cliAdapter.fetchDetail(for: item)
    }
}

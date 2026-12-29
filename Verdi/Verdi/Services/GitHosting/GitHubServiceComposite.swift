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

    func getPullRequest(repoPath: String, number: Int) async throws -> PullRequestDetail {
        if let rest = restService {
            do {
                return try await rest.getPullRequest(repoPath: repoPath, number: number)
            } catch {
                // REST failed, fall back to CLI
            }
        }
        return try await cliAdapter.getPullRequest(repoPath: repoPath, number: number)
    }

    func getPullRequestComments(repoPath: String, number: Int) async throws -> [PRComment] {
        if let rest = restService {
            do {
                return try await rest.getPullRequestComments(repoPath: repoPath, number: number)
            } catch {
                // REST failed, fall back to CLI
            }
        }
        return try await cliAdapter.getPullRequestComments(repoPath: repoPath, number: number)
    }

    func getPullRequestReviews(repoPath: String, number: Int) async throws -> [PRReview] {
        if let rest = restService {
            do {
                return try await rest.getPullRequestReviews(repoPath: repoPath, number: number)
            } catch {
                // REST failed, fall back to CLI
            }
        }
        return try await cliAdapter.getPullRequestReviews(repoPath: repoPath, number: number)
    }

    // MARK: - Branch Operations

    func listBranches(repoPath: String) async throws -> [PRBranch] {
        if let rest = restService {
            do {
                return try await rest.listBranches(repoPath: repoPath)
            } catch {
                // REST failed, fall back to CLI
            }
        }
        return try await cliAdapter.listBranches(repoPath: repoPath)
    }

    // MARK: - Write Operations

    func postComment(repoPath: String, prNumber: Int, body: String) async throws {
        if let rest = restService {
            do {
                try await rest.postComment(repoPath: repoPath, prNumber: prNumber, body: body)
                return
            } catch {
                // REST failed, fall back to CLI
            }
        }
        try await cliAdapter.postComment(repoPath: repoPath, prNumber: prNumber, body: body)
    }

    func postInlineComment(repoPath: String, prNumber: Int, file: String, line: Int, body: String) async throws {
        if let rest = restService {
            do {
                try await rest.postInlineComment(repoPath: repoPath, prNumber: prNumber, file: file, line: line, body: body)
                return
            } catch {
                // REST failed, fall back to CLI
            }
        }
        try await cliAdapter.postInlineComment(repoPath: repoPath, prNumber: prNumber, file: file, line: line, body: body)
    }

    // MARK: - WorkItem Detail (for backwards compatibility)

    /// Fetch detailed information for a WorkItem (for WorkItemDetailView)
    func fetchDetail(for item: WorkItem) async throws -> WorkItemDetail {
        // Always use CLI adapter for WorkItem compatibility
        return try await cliAdapter.fetchDetail(for: item)
    }
}

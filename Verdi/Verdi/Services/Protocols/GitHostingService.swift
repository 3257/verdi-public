import Foundation

// MARK: - GitHostingService Protocol

/// Protocol for Git hosting services (GitHub today; the seam for another host later)
///
/// Implementations must be Sendable for use with Swift concurrency.
/// Each service instance represents a single configured connection (e.g., one GitHub account).
protocol GitHostingService: Sendable {
    // MARK: - Configuration

    /// The type of Git service
    var serviceType: GitServiceType { get }

    /// Base URL for API calls (e.g., https://api.github.com or self-hosted URL)
    var baseURL: URL { get }

    /// Unique identifier for this service instance
    var instanceId: UUID { get }

    // MARK: - Pull Request Operations

    /// Search for pull requests matching the query
    /// - Parameter query: Search criteria
    /// - Returns: Search results with pagination token
    func listPullRequests(query: PRQuery) async throws -> PRSearchResult

    /// Get detailed information about a specific pull request
    /// - Parameters:
    ///   - repoPath: Repository path (e.g., "owner/repo")
    ///   - number: PR number
    /// - Returns: Full PR details including comments, reviews, commits
    func getPullRequest(repoPath: String, number: Int) async throws -> PullRequestDetail

    /// Get comments on a pull request
    /// - Parameters:
    ///   - repoPath: Repository path
    ///   - number: PR number
    /// - Returns: Array of comments
    func getPullRequestComments(repoPath: String, number: Int) async throws -> [PRComment]

    /// Get reviews on a pull request
    /// - Parameters:
    ///   - repoPath: Repository path
    ///   - number: PR number
    /// - Returns: Array of reviews
    func getPullRequestReviews(repoPath: String, number: Int) async throws -> [PRReview]

    // MARK: - Branch Operations

    /// List branches in a repository
    /// - Parameter repoPath: Repository path
    /// - Returns: Array of branches, with default branch first
    func listBranches(repoPath: String) async throws -> [PRBranch]

    // MARK: - Write Operations

    /// Post a general comment on a pull request
    /// - Parameters:
    ///   - repoPath: Repository path
    ///   - prNumber: PR number
    ///   - body: Comment text
    func postComment(repoPath: String, prNumber: Int, body: String) async throws

    /// Post an inline comment on a specific line in a pull request
    /// - Parameters:
    ///   - repoPath: Repository path
    ///   - prNumber: PR number
    ///   - file: File path relative to repo root
    ///   - line: Line number
    ///   - body: Comment text
    func postInlineComment(repoPath: String, prNumber: Int, file: String, line: Int, body: String) async throws
}

// MARK: - Default Implementations

extension GitHostingService {
    /// Default implementation throws "not supported" for inline comments
    /// Services that support inline comments should override this
    func postInlineComment(repoPath: String, prNumber: Int, file: String, line: Int, body: String) async throws {
        throw GitHostingError.notSupported("Inline comments not supported by \(serviceType.displayName)")
    }
}

// MARK: - Service Factory

/// Factory for creating Git hosting service instances
enum GitHostingServiceFactory {
    /// Create a GitHub service instance
    /// - Parameters:
    ///   - instance: GitHub instance configuration
    ///   - credentialStore: Credential storage
    /// - Returns: Configured GitHub service (composite with REST + CLI fallback)
    static func create(
        instance: ConfiguredGitHubInstance,
        credentialStore: CredentialStore
    ) -> any GitHostingService {
        GitHubServiceComposite(instance: instance, credentialStore: credentialStore)
    }
}

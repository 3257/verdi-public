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
}

import Foundation

/// Adapter that wraps existing GitHubService (gh CLI) to conform to GitHostingService protocol.
///
/// This allows the existing gh CLI implementation to be used interchangeably with
/// the new REST API implementation via the common GitHostingService protocol.
final class GitHubCLIServiceAdapter: GitHostingService, Sendable {

    // MARK: - GitHostingService Properties

    let serviceType: GitServiceType = .github
    let baseURL: URL
    let instanceId: UUID

    // MARK: - Private Properties

    private let credentialStore: CredentialStoreProtocol
    private let instance: ConfiguredGitHubInstance

    // MARK: - Initialization

    init(instance: ConfiguredGitHubInstance, credentialStore: CredentialStoreProtocol) {
        self.instance = instance
        self.instanceId = instance.id
        self.baseURL = URL(string: instance.baseURL) ?? GitServiceType.github.defaultBaseURL
        self.credentialStore = credentialStore
    }

    // MARK: - Pull Request Operations

    func listPullRequests(query: PRQuery) async throws -> PRSearchResult {
        guard let repoPath = query.repoPath ?? instance.defaultRepo else {
            throw GitHostingError.invalidResponse
        }

        // Create underlying GitHubService
        let service = GitHubService(credentialStore: credentialStore, repoPath: repoPath)

        // Convert PRQuery to ParsedQuery
        let parsedQuery = convertToParseQuery(query)

        // gh has no page offset, so a later page refetches a larger bound that includes the
        // earlier rows. The caller merges and de-duplicates; a full bound means there may be more.
        let page = max(query.page, 1)
        let requestedLimit = GitHubService.listLimit * page
        let workItems = try await service.listPRs(query: parsedQuery, limit: requestedLimit)

        // Convert WorkItems back to PullRequests
        let pullRequests = workItems.map { convertToPullRequest($0, repoPath: repoPath) }

        let hasMore = workItems.count >= requestedLimit
        return PRSearchResult(items: pullRequests, total: nil, nextPageToken: hasMore ? String(page + 1) : nil)
    }

    // MARK: - WorkItem Detail (for backwards compatibility)

    /// Fetch detailed information for a WorkItem (for WorkItemDetailView)
    func fetchDetail(for item: WorkItem) async throws -> WorkItemDetail {
        guard let repoPath = item.repoPath ?? instance.defaultRepo else {
            throw GitHostingError.invalidResponse
        }

        let service = GitHubService(credentialStore: credentialStore, repoPath: repoPath)
        return try await service.fetchDetail(for: item)
    }

    // MARK: - Type Conversions

    /// Convert a PRQuery to an internal ParsedQuery, applying the 30-day default date range.
    /// Internal (not private) so tests can exercise the production mapping via `@testable import`.
    func convertToParseQuery(_ query: PRQuery) -> ParsedQuery {
        let state: ParsedQuery.QueryState
        switch query.state {
        case .open: state = .open
        case .closed: state = .closed
        case .merged: state = .merged
        case nil: state = .all
        }

        let dateRange: DateInterval
        if let interval = query.dateRange {
            dateRange = interval
        } else {
            // Default to last 30 days
            let now = Date()
            let thirtyDaysAgo = Calendar.current.date(byAdding: .day, value: -30, to: now)!
            dateRange = DateInterval(start: thirtyDaysAgo, end: now)
        }

        return ParsedQuery(
            source: .github,
            ticketPrefix: query.searchText,
            dateRange: dateRange,
            state: state,
            purpose: "PR search",
            rawQuery: "",
            involvement: query.involvement,
            requestedTeamPaths: query.requestedTeamPaths
        )
    }

    /// Convert a WorkItem to an internal PullRequest, extracting the PR number from the id
    /// and mapping the status string to a PRState. Internal (not private) so tests can exercise
    /// the production mapping via `@testable import`.
    func convertToPullRequest(_ item: WorkItem, repoPath: String) -> PullRequest {
        let prState: PRState
        switch item.status?.lowercased() {
        case "open": prState = .open
        case "closed": prState = .closed
        case "merged": prState = .merged
        default: prState = .open
        }

        // Extract PR number from id (e.g., "#123" -> 123)
        let numberString = item.id.replacingOccurrences(of: "#", with: "")
        let number = Int(numberString) ?? 0

        return PullRequest(
            id: item.id,
            number: number,
            title: item.title,
            author: item.author,
            state: prState,
            createdAt: item.createdAt,
            updatedAt: item.updatedAt,
            mergedAt: prState == .merged ? item.createdAt : nil,
            closedAt: prState == .closed ? item.createdAt : nil,
            url: item.url,
            sourceBranch: item.branch ?? "unknown",
            targetBranch: "main",
            description: item.description,
            repoPath: repoPath,
            serviceType: .github,
            changedFiles: item.changedFiles,
            reviewRequests: item.reviewRequests,
            assignees: item.assignees,
            isDraft: item.isDraft
        )
    }
}

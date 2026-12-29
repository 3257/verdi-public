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

    func getPullRequest(repoPath: String, number: Int) async throws -> PullRequestDetail {
        let service = GitHubService(credentialStore: credentialStore, repoPath: repoPath)

        // Create a minimal WorkItem to fetch details
        let tempItem = WorkItem(
            id: "#\(number)",
            title: "",
            source: .github,
            author: "",
            createdAt: Date(),
            url: URL(string: "https://github.com/\(repoPath)/pull/\(number)")!,
            status: "open",
            description: nil,
            repoPath: repoPath,
            serviceType: .github
        )

        let detail = try await service.fetchDetail(for: tempItem)
        return convertToPullRequestDetail(detail, repoPath: repoPath, number: number)
    }

    func getPullRequestComments(repoPath: String, number: Int) async throws -> [PRComment] {
        // Fetch full detail and extract comments
        let detail = try await getPullRequest(repoPath: repoPath, number: number)
        return detail.comments
    }

    func getPullRequestReviews(repoPath: String, number: Int) async throws -> [PRReview] {
        // Fetch full detail and extract reviews
        let detail = try await getPullRequest(repoPath: repoPath, number: number)
        return detail.reviews
    }

    // MARK: - Branch Operations

    func listBranches(repoPath: String) async throws -> [PRBranch] {
        let branches = try await GitHubService.fetchBranches(repoPath: repoPath)
        return branches.map { convertToPRBranch($0) }
    }

    // MARK: - Write Operations

    func postComment(repoPath: String, prNumber: Int, body: String) async throws {
        try await GitHubService.postPRComment(
            prNumber: String(prNumber),
            body: body,
            repoPath: repoPath
        )
    }

    func postInlineComment(repoPath: String, prNumber: Int, file: String, line: Int, body: String) async throws {
        try await GitHubService.postInlineComment(
            prNumber: String(prNumber),
            body: body,
            file: file,
            line: line,
            repoPath: repoPath
        )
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

    private func convertToPullRequestDetail(_ detail: WorkItemDetail, repoPath: String, number: Int) -> PullRequestDetail {
        let pr = convertToPullRequest(detail.item, repoPath: repoPath)

        // Convert history entries to reviews and commits
        var reviews: [PRReview] = []
        var commits: [PRCommit] = []

        for entry in detail.history {
            if entry.field == "Review" {
                let state: ReviewState
                switch entry.toValue?.uppercased() {
                case "APPROVED": state = .approved
                case "CHANGES_REQUESTED": state = .changesRequested
                case "COMMENTED": state = .commented
                case "PENDING": state = .pending
                case "DISMISSED": state = .dismissed
                default: state = .commented
                }

                reviews.append(PRReview(
                    id: UUID().uuidString,
                    author: entry.author,
                    state: state,
                    body: nil,
                    submittedAt: entry.date
                ))
            } else if entry.field == "Commit" {
                commits.append(PRCommit(
                    id: UUID().uuidString,
                    message: entry.toValue ?? "",
                    author: entry.author,
                    date: entry.date
                ))
            }
        }

        // Convert comments
        let prComments = detail.comments.map { comment in
            PRComment(
                id: comment.id,
                author: comment.author,
                body: comment.body,
                createdAt: comment.date
            )
        }

        return PullRequestDetail(
            pullRequest: pr,
            comments: prComments,
            reviews: reviews,
            commits: commits
        )
    }

    private func convertToPRBranch(_ branch: GitHubService.Branch) -> PRBranch {
        PRBranch(
            name: branch.name,
            isDefault: branch.isDefault,
            lastCommitDate: branch.lastCommitDate
        )
    }
}

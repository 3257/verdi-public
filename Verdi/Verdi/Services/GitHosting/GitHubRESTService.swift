import Foundation

/// GitHub REST API service implementation conforming to GitHostingService protocol.
///
/// This service uses the GitHub REST API directly instead of the gh CLI.
/// Authentication is via Personal Access Token (PAT) stored in CredentialStore.
///
/// It only lists pull requests, through `GET /search/issues`.
final class GitHubRESTService: GitHostingService, Sendable {

    // MARK: - GitHostingService Properties

    let serviceType: GitServiceType = .github
    let baseURL: URL
    let instanceId: UUID

    // MARK: - Private Properties

    private let credentialStore: CredentialStoreProtocol
    private let instance: ConfiguredGitHubInstance
    private let session: URLSession

    // MARK: - Initialization

    init(instance: ConfiguredGitHubInstance, credentialStore: CredentialStoreProtocol, session: URLSession = .shared) {
        self.instance = instance
        self.instanceId = instance.id
        self.baseURL = URL(string: instance.baseURL) ?? GitServiceType.github.defaultBaseURL
        self.credentialStore = credentialStore
        self.session = session
    }

    // MARK: - Pull Request Operations

    func listPullRequests(query: PRQuery) async throws -> PRSearchResult {
        guard let repoPath = query.repoPath ?? instance.defaultRepo else {
            throw GitHostingError.invalidResponse
        }

        // Use search API for more flexible querying (date ranges, merged state, etc.)
        // The /repos/{owner}/{repo}/pulls endpoint doesn't support date filtering
        let searchQuery = buildSearchQuery(query: query, repoPath: repoPath)

        // GitHub's search API caps a page at 100 rows; anything larger is silently clamped, which
        // would make the next-page token lie about how far the caller has scrolled.
        let perPage = min(max(query.limit, 1), 100)
        let queryItems = [
            URLQueryItem(name: "q", value: searchQuery),
            URLQueryItem(name: "per_page", value: String(perPage)),
            URLQueryItem(name: "page", value: String(query.page)),
            URLQueryItem(name: "sort", value: "updated"),
            URLQueryItem(name: "order", value: "desc")
        ]

        let data = try await request(path: "/search/issues", queryItems: queryItems)
        let searchResponse = try Self.jsonDecoder.decode(GitHubSearchResponse.self, from: data)

        let pullRequests = searchResponse.items.map { $0.toPullRequest(repoPath: repoPath) }

        // A short page is the last page. A full page is only followed when the reported total
        // still has rows beyond what this page consumed, so a stale total cannot offer an empty
        // further page.
        let consumed = (query.page - 1) * perPage + pullRequests.count
        let hasMore = pullRequests.count >= perPage && consumed < searchResponse.totalCount
        let nextPageToken = hasMore ? String(query.page + 1) : nil

        return PRSearchResult(
            items: pullRequests,
            total: searchResponse.totalCount,
            nextPageToken: nextPageToken
        )
    }

    /// Build a GitHub search query string from PRQuery
    /// - Parameters:
    ///   - query: The PR query parameters
    ///   - repoPath: Repository path (owner/repo)
    /// - Returns: Search query string for GitHub search API
    private func buildSearchQuery(query: PRQuery, repoPath: String) -> String {
        var parts: [String] = [
            "is:pr",
            "repo:\(repoPath)"
        ]

        // State filter
        if let state = query.state {
            switch state {
            case .open:
                parts.append("is:open")
            case .closed:
                // Closed but not merged - use negation syntax
                parts.append("is:closed")
                parts.append("-is:merged")
            case .merged:
                parts.append("is:merged")
            }
        }

        // Author filter
        if let author = query.author {
            parts.append("author:\(author)")
        }

        // Date range filter
        if let dateRange = query.dateRange {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withFullDate]
            let startDate = formatter.string(from: dateRange.start)
            let endDate = formatter.string(from: dateRange.end)
            parts.append("updated:\(startDate)..\(endDate)")
        }

        // Search text (searches title and body)
        if let searchText = query.searchText, !searchText.isEmpty {
            parts.append(searchText)
        }

        // Target branch filter
        if let targetBranch = query.targetBranch {
            parts.append("base:\(targetBranch)")
        }

        return parts.joined(separator: " ")
    }

    // MARK: - HTTP Infrastructure

    /// Make an authenticated GET request to the GitHub API
    /// - Parameters:
    ///   - path: API path (e.g., "/search/issues")
    ///   - queryItems: URL query parameters
    /// - Returns: Response data
    /// - Throws: GitHostingError for auth, rate limit, and API errors
    private func request(path: String, queryItems: [URLQueryItem]? = nil) async throws -> Data {
        let token = try getAccessToken(repoPath: repositoryPath(path: path, queryItems: queryItems))
        let url = try buildURL(path: path, queryItems: queryItems)
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")

        let (data, response) = try await session.data(for: request)
        try validateResponse(response, data: data)
        return data
    }

    /// Build a URL for a GitHub API endpoint
    /// - Parameters:
    ///   - path: API path (e.g., "/repos/owner/repo/pulls")
    ///   - queryItems: Optional query parameters
    /// - Returns: Complete URL
    private func buildURL(path: String, queryItems: [URLQueryItem]? = nil) throws -> URL {
        var components = URLComponents()
        components.scheme = baseURL.scheme
        components.host = baseURL.host
        components.port = baseURL.port

        // Handle path - GitHub API paths start with /repos, /search, etc.
        // baseURL may be https://api.github.com or https://github.company.com/api/v3
        let basePath = baseURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if basePath.isEmpty {
            components.path = path
        } else {
            components.path = "/\(basePath)\(path)"
        }

        components.queryItems = queryItems

        guard let url = components.url else {
            throw GitHostingError.invalidResponse
        }
        return url
    }

    /// Validate HTTP response and throw appropriate errors
    /// - Parameters:
    ///   - response: URL response to validate
    ///   - data: Response data for error message extraction
    private func validateResponse(_ response: URLResponse, data: Data) throws {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw GitHostingError.invalidResponse
        }

        switch httpResponse.statusCode {
        case 200...299:
            return
        case 401:
            throw GitHostingError.invalidCredentials
        case 403:
            // Check for rate limiting
            if let remaining = httpResponse.value(forHTTPHeaderField: "X-RateLimit-Remaining"),
               remaining == "0" {
                let resetTime = httpResponse.value(forHTTPHeaderField: "X-RateLimit-Reset") ?? "unknown"
                throw GitHostingError.apiError(
                    statusCode: 403,
                    message: "Rate limit exceeded. Resets at: \(resetTime)"
                )
            }
            throw GitHostingError.apiError(statusCode: 403, message: "Access forbidden - check token permissions")
        case 404:
            throw GitHostingError.apiError(statusCode: 404, message: "Resource not found")
        case 422:
            // Validation error - try to extract message
            let message = extractErrorMessage(from: data) ?? "Validation failed"
            throw GitHostingError.apiError(statusCode: 422, message: message)
        default:
            let message = extractErrorMessage(from: data) ?? "Request failed"
            throw GitHostingError.apiError(statusCode: httpResponse.statusCode, message: message)
        }
    }

    /// Extract error message from GitHub API error response
    private func extractErrorMessage(from data: Data) -> String? {
        do {
            let errorResponse = try JSONDecoder().decode(GitHubErrorResponse.self, from: data)
            return errorResponse.message
        } catch {
            return nil
        }
    }

    /// Get the Personal Access Token for this GitHub instance
    /// - Returns: PAT from credential store
    /// - Throws: GitHostingError.missingCredentials if not configured
    private func getAccessToken(repoPath: String?) throws -> String {
        if let repoPath,
           let profileID = RepositoryOverrideIndex.githubTokenProfileID(forRepoPath: repoPath),
           let token = credentialStore.githubToken(for: profileID, instance: instance) {
            return token
        }
        if let repoPath,
           let account = RepositoryOverrideIndex.githubAccount(forRepoPath: repoPath),
           let token = GitHubCLIAccounts.token(forAccount: account) {
            return token
        }
        guard let token = credentialStore.effectiveGithubToken(for: instance) else {
            throw GitHostingError.missingCredentials
        }
        return token
    }

    /// Resolve the repository identity for both REST resource paths and the search query.
    private func repositoryPath(path: String, queryItems: [URLQueryItem]?) -> String? {
        let components = path.split(separator: "/")
        if components.count >= 3, components[0] == "repos" {
            return "\(components[1])/\(components[2])"
        }
        guard path == "/search/issues",
              let query = queryItems?.first(where: { $0.name == "q" })?.value,
              let marker = query.range(of: "repo:") else { return nil }
        let suffix = query[marker.upperBound...]
        return suffix.split(whereSeparator: \.isWhitespace).first.map(String.init)
    }

    /// JSON decoder configured for GitHub API responses
    private static let jsonDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

// MARK: - GitHub REST API Response Models

extension GitHubRESTService {

    /// GitHub user reference
    struct GitHubUser: Codable {
        let login: String
        let id: Int
        let avatarUrl: String?

        private enum CodingKeys: String, CodingKey {
            case login, id
            case avatarUrl = "avatar_url"
        }
    }

    /// GitHub search response for PRs
    struct GitHubSearchResponse: Codable {
        let totalCount: Int
        let incompleteResults: Bool
        let items: [GitHubSearchItem]

        private enum CodingKeys: String, CodingKey {
            case totalCount = "total_count"
            case incompleteResults = "incomplete_results"
            case items
        }
    }

    /// Search result item (simplified PR)
    struct GitHubSearchItem: Codable {
        let id: Int
        let number: Int
        let title: String
        let body: String?
        let state: String
        let createdAt: Date
        let updatedAt: Date
        let closedAt: Date?
        let htmlUrl: String
        let user: GitHubUser
        let pullRequest: GitHubSearchPullRequest?
        // Search results carry assignees and draft state, but not requested reviewers or files
        let draft: Bool?
        let assignees: [GitHubUser]?

        private enum CodingKeys: String, CodingKey {
            case id, number, title, body, state, draft, assignees
            case createdAt = "created_at"
            case updatedAt = "updated_at"
            case closedAt = "closed_at"
            case htmlUrl = "html_url"
            case user
            case pullRequest = "pull_request"
        }

        func toPullRequest(repoPath: String) -> PullRequest {
            // Determine state - search results don't distinguish merged from closed
            let prState: PRState
            if pullRequest?.mergedAt != nil {
                prState = .merged
            } else {
                prState = PRState(from: state, serviceType: .github)
            }

            return PullRequest(
                id: String(id),
                number: number,
                title: title,
                author: user.login,
                state: prState,
                createdAt: createdAt,
                updatedAt: updatedAt,
                url: URL(string: htmlUrl) ?? URL(string: "https://github.com/\(repoPath)/pull/\(number)")!,
                sourceBranch: "unknown", // Not available in search results
                targetBranch: "unknown",
                description: body,
                repoPath: repoPath,
                serviceType: .github,
                assignees: assignees?.map(\.login) ?? [],
                isDraft: draft ?? false
            )
        }
    }

    /// Pull request reference in search results
    struct GitHubSearchPullRequest: Codable {
        let mergedAt: Date?

        private enum CodingKeys: String, CodingKey {
            case mergedAt = "merged_at"
        }
    }

    /// GitHub API error response
    struct GitHubErrorResponse: Codable {
        let message: String
        let documentationUrl: String?

        private enum CodingKeys: String, CodingKey {
            case message
            case documentationUrl = "documentation_url"
        }
    }
}

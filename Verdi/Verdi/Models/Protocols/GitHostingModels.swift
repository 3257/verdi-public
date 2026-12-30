import Foundation

// MARK: - Service Type

/// Supported Git hosting service types. GitHub only: the GitLab and Bitbucket adapters were removed
/// (browse-only, untested, and the review pipeline is built on the GitHub CLI). The enum stays so a
/// second host can be added behind `GitHostingService` again without touching every model.
enum GitServiceType: String, Codable, CaseIterable, Sendable {
    case github

    var displayName: String {
        switch self {
        case .github: return "GitHub"
        }
    }

    var iconName: String {
        switch self {
        case .github: return "chevron.left.forwardslash.chevron.right"
        }
    }

    /// Default base URL for cloud-hosted instances
    var defaultBaseURL: URL {
        switch self {
        case .github: return URL(string: "https://api.github.com")!
        }
    }

    /// Repositories saved while other hosts existed decode as GitHub instead of failing the whole file
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = GitServiceType(rawValue: raw) ?? .github
    }
}

// MARK: - Pull Request Models

/// Unified pull request model for all Git hosting services
struct PullRequest: Identifiable, Hashable, Sendable {
    let id: String
    let number: Int
    let title: String
    let author: String
    let state: PRState
    let createdAt: Date
    let updatedAt: Date
    let url: URL
    let sourceBranch: String
    let targetBranch: String
    let description: String?
    let repoPath: String
    let serviceType: GitServiceType
    // Carried so list badges and the involvement filter survive the round trip through this model
    var changedFiles: [String] = []
    var reviewRequests: [String] = []
    var assignees: [String] = []
    var isDraft = false

    /// Convert to existing WorkItem for backwards compatibility
    func toWorkItem() -> WorkItem {
        var item = WorkItem(
            id: "#\(number)",
            title: title,
            source: serviceType.toWorkItemSource,
            author: author,
            createdAt: createdAt,
            updatedAt: updatedAt,
            url: url,
            status: state.rawValue,
            description: description,
            repoPath: repoPath,
            branch: sourceBranch,
            serviceType: serviceType
        )
        item.changedFiles = changedFiles
        item.reviewRequests = reviewRequests
        item.assignees = assignees
        item.isDraft = isDraft
        return item
    }
}

/// Pull request state
enum PRState: String, Codable, Sendable {
    case open
    case closed
    case merged

    /// Map from the host's state strings
    init(from serviceState: String, serviceType: GitServiceType) {
        switch serviceType {
        case .github:
            switch serviceState.lowercased() {
            case "open": self = .open
            case "closed": self = .closed
            case "merged": self = .merged
            default: self = .open
            }
        }
    }
}

// MARK: - Query Models

/// Query parameters for searching pull requests
struct PRQuery: Sendable {
    let repoPath: String?
    let state: PRState?
    let author: String?
    let dateRange: DateInterval?
    let searchText: String?
    let targetBranch: String?
    let limit: Int
    /// 1-based page. Transports that cannot offset interpret it as a multiplied fetch bound, so
    /// the caller can keep appending and de-duplicating without knowing the transport.
    let page: Int
    /// Relation to the signed-in person; services that cannot decide it pass everything through
    var involvement: QueryInvolvement = .any
    /// GitHub teams requested to review; empty means no team filter
    var requestedTeamPaths: Set<String> = []
    /// Request review-request metadata even when no server-side involvement filter is active.
    /// This lets callers apply involvement/team filters locally without losing accuracy.
    var requiresReviewMetadata: Bool = false

    init(
        repoPath: String? = nil,
        state: PRState? = nil,
        author: String? = nil,
        dateRange: DateInterval? = nil,
        searchText: String? = nil,
        targetBranch: String? = nil,
        limit: Int = 100,
        page: Int = 1,
        involvement: QueryInvolvement = .any,
        requestedTeamPaths: Set<String> = [],
        requiresReviewMetadata: Bool = false
    ) {
        self.repoPath = repoPath
        self.state = state
        self.author = author
        self.dateRange = dateRange
        self.searchText = searchText
        self.targetBranch = targetBranch
        self.limit = limit
        self.page = max(page, 1)
        self.involvement = involvement
        self.requestedTeamPaths = requestedTeamPaths
        self.requiresReviewMetadata = requiresReviewMetadata
    }
}

/// Result of a pull request search
struct PRSearchResult: Sendable {
    let items: [PullRequest]
    let total: Int?
    let nextPageToken: String?
}

// MARK: - Error Types

/// Errors from Git hosting services
enum GitHostingError: LocalizedError {
    case notSupported(String)
    case invalidCredentials
    case missingCredentials
    case apiError(statusCode: Int, message: String)
    case networkError(Error)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .notSupported(let feature):
            return feature
        case .invalidCredentials:
            return "Invalid credentials"
        case .missingCredentials:
            return "Credentials not configured"
        case .apiError(let code, let msg):
            return "API error (\(code)): \(msg)"
        case .networkError(let error):
            return "Network error: \(error.localizedDescription)"
        case .invalidResponse:
            return "Invalid response from server"
        }
    }
}

// MARK: - Extensions

extension GitServiceType {
    /// Convert to existing WorkItem.Source for backwards compatibility
    var toWorkItemSource: WorkItem.Source {
        switch self {
        case .github: return .github
        }
    }
}

// MARK: - Query State Conversion

extension ParsedQuery.QueryState {
    /// Convert to PRState for use with GitHostingService
    var toPRState: PRState? {
        switch self {
        case .all: return nil
        case .open: return .open
        case .closed: return .closed
        case .merged: return .merged
        }
    }
}

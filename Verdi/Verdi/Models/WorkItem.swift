import Foundation

// MARK: - Work Item

struct WorkItem: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let source: Source
    let author: String
    let createdAt: Date
    let updatedAt: Date  // When the item was last updated
    let resolvedAt: Date?  // When the item was resolved/completed
    let url: URL
    let status: String?
    var description: String?
    let repoPath: String?  // GitHub repository path (e.g., "owner/repo-name")
    let branch: String?    // Branch name (for GitHub PRs)
    let components: [String]  // Components (e.g., ["iOS", "Android"])
    let serviceType: GitServiceType?  // Git hosting service type
    var changedFiles: [String] = []   // Files the PR touches (GitHub PRs, up to the API's 100-file cap)
    var overlaps: [PROverlap] = []    // Other open PRs in the listing touching the same files
    var headSha: String?              // Head commit, to tell a new push from an already reviewed one
    var reviewRequests: [String] = [] // Logins and team slugs asked to review
    var assignees: [String] = []      // Assignee logins
    var isDraft = false

    /// Unlike `id`, this remains unique when several repositories contain the same PR number.
    var selectionIdentity: String {
        [source.rawValue, repoPath ?? "", id, url.absoluteString].joined(separator: "|")
    }

    enum Source: String, Codable, Sendable {
        case github
    }

    init(id: String, title: String, source: Source, author: String, createdAt: Date, updatedAt: Date? = nil, resolvedAt: Date? = nil, url: URL, status: String?, description: String?, repoPath: String? = nil, branch: String? = nil, components: [String] = [], serviceType: GitServiceType? = nil) {
        self.id = id
        self.title = title
        self.source = source
        self.author = author
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt  // Default to createdAt if not provided
        self.resolvedAt = resolvedAt
        self.url = url
        self.status = status
        self.description = description
        self.repoPath = repoPath
        self.branch = branch
        self.components = components
        self.serviceType = serviceType
    }

    /// A copy carrying the fetched body, so the detail can render the PR description the list row
    /// does not have.
    func withDescription(_ description: String?) -> WorkItem {
        var copy = self
        copy.description = description
        return copy
    }
}

// MARK: - Work Item Detail

/// Detailed information about a work item including history and comments
struct WorkItemDetail {
    let item: WorkItem
    let history: [HistoryEntry]
    let comments: [Comment]
}

/// A history entry representing a status change or update
struct HistoryEntry: Identifiable {
    let id = UUID()
    let date: Date
    let author: String
    let field: String
    let fromValue: String?
    let toValue: String?
}

/// A comment on a work item
struct Comment: Identifiable {
    let id: String
    let author: String
    let date: Date
    let body: String
    /// GitHub's review state (COMMENTED, APPROVED, CHANGES_REQUESTED) when the comment is a
    /// review's summary. The row shows it as a badge; it used to be spelled into `body`.
    var reviewState: String?
}

struct ParsedQuery {
    let source: WorkItem.Source
    let ticketPrefix: String?
    let dateRange: DateInterval
    let state: QueryState
    let purpose: String
    let rawQuery: String
    /// Relation to the signed-in person; `.any` means no filter
    var involvement: QueryInvolvement = .any
    /// GitHub teams whose review requests should be included; empty means any team
    var requestedTeamPaths: Set<String> = []
    /// Two or more chosen states: `state` fetches all of them, and the results keep only these.
    /// Empty when one state, or all, is fetched as asked.
    var states: Set<QueryState> = []

    /// GitHub PR states
    enum QueryState: String {
        case open
        case closed
        case merged
        case all
    }
}

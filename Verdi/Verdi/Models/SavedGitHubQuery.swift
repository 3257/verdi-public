import Foundation

/// A saved GitHub query with structured fields for PR searches
struct SavedGitHubQuery: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var icon: String  // SF Symbol name
    /// Optional spoken description for user-supplied symbols; nil uses the curated icon label.
    var iconAccessibilityLabel: String?
    var repoPath: String  // Repository path (e.g., "owner/repo-name")
    var ticketPrefix: String?  // Optional filter on the PR title, such as a ticket prefix
    /// GitHub team paths ("org/slug") requested to review; empty means any team
    var requestedTeamPaths: Set<String>

    /// Multi-select state filtering (empty set = All states)
    var states: Set<QueryState>

    /// Legacy single state property (deprecated, kept for migration)
    @available(*, deprecated, message: "Use states instead")
    var state: QueryState {
        get {
            // If states is empty, return .all
            if states.isEmpty {
                return .all
            }
            // If single state, return it
            if states.count == 1, let first = states.first {
                return first
            }
            // If multiple states, return .all (best fallback)
            return .all
        }
        set {
            // Setting state converts to states set
            if newValue == .all {
                states = []
            } else {
                states = [newValue]
            }
        }
    }

    var timeValue: Int
    var timeUnit: String  // "days", "weeks", "months", "years"
    /// Relation to the signed-in person (any, needs me, mine)
    var involvement: QueryInvolvement = .needsMe
    var createdAt: Date
    var updatedAt: Date

    // MARK: - Reminder Properties

    /// Whether a notification reminder is enabled for this query
    var reminderEnabled: Bool
    /// Time of day for the reminder (only hour and minute are used)
    var reminderTime: Date?
    /// Day of week for reminder (nil = daily, 1 = Sunday, 2 = Monday, ..., 7 = Saturday)
    var reminderWeekday: Int?

    /// GitHub PR states for filtering
    enum QueryState: String, Codable, CaseIterable {
        case all = "All"
        case merged = "Merged"
        case open = "Open"
        case closed = "Closed"

        /// Maps to ParsedQuery.QueryState
        var toQueryState: ParsedQuery.QueryState {
            switch self {
            case .all: return .all
            case .merged: return .merged
            case .open: return .open
            case .closed: return .closed
            }
        }

        /// Create from ParsedQuery.QueryState
        static func from(_ queryState: ParsedQuery.QueryState) -> QueryState {
            switch queryState {
            case .all: return .all
            case .merged: return .merged
            case .open: return .open
            case .closed: return .closed
            }
        }
    }

    /// Structured fields for comparing modifications
    struct StructuredFields: Equatable {
        let repoPath: String
        let ticketPrefix: String?
        let states: Set<QueryState>
        let timeValue: Int
        let timeUnit: String
        var requestedTeamPaths: Set<String> = []
    }

    // MARK: - Codable Migration Support

    enum CodingKeys: String, CodingKey {
        case id, name, icon, iconAccessibilityLabel, repoPath, ticketPrefix, states, state
        case timeValue, timeUnit, createdAt, updatedAt
        case reminderEnabled, reminderTime, reminderWeekday
        case involvement, requestedTeamPaths
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        icon = try container.decode(String.self, forKey: .icon)
        iconAccessibilityLabel = try container.decodeIfPresent(String.self, forKey: .iconAccessibilityLabel)
        repoPath = try container.decode(String.self, forKey: .repoPath)
        ticketPrefix = try container.decodeIfPresent(String.self, forKey: .ticketPrefix)
        timeValue = try container.decode(Int.self, forKey: .timeValue)
        timeUnit = try container.decode(String.self, forKey: .timeUnit)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        reminderEnabled = try container.decode(Bool.self, forKey: .reminderEnabled)
        reminderTime = try container.decodeIfPresent(Date.self, forKey: .reminderTime)
        reminderWeekday = try container.decodeIfPresent(Int.self, forKey: .reminderWeekday)
        involvement = try container.decodeIfPresent(QueryInvolvement.self, forKey: .involvement) ?? .any
        requestedTeamPaths = try container.decodeIfPresent(Set<String>.self, forKey: .requestedTeamPaths) ?? []

        // Migration: try to decode states, fallback to old state property
        if let decodedStates = try? container.decode(Set<QueryState>.self, forKey: .states) {
            states = decodedStates
        } else if let oldState = try? container.decode(QueryState.self, forKey: .state) {
            // Migrate old state to new states set
            if oldState == .all {
                states = []
            } else {
                states = [oldState]
            }
        } else {
            // Default to empty (all states)
            states = []
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)

        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(icon, forKey: .icon)
        try container.encodeIfPresent(iconAccessibilityLabel, forKey: .iconAccessibilityLabel)
        try container.encode(repoPath, forKey: .repoPath)
        try container.encodeIfPresent(ticketPrefix, forKey: .ticketPrefix)
        try container.encode(states, forKey: .states)
        try container.encode(timeValue, forKey: .timeValue)
        try container.encode(timeUnit, forKey: .timeUnit)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encode(reminderEnabled, forKey: .reminderEnabled)
        try container.encodeIfPresent(reminderTime, forKey: .reminderTime)
        try container.encodeIfPresent(reminderWeekday, forKey: .reminderWeekday)
        try container.encode(involvement, forKey: .involvement)
        try container.encode(requestedTeamPaths, forKey: .requestedTeamPaths)
    }

    init(
        id: UUID = UUID(),
        name: String,
        icon: String = "arrow.triangle.pull",
        iconAccessibilityLabel: String? = nil,
        repoPath: String = "",
        ticketPrefix: String? = nil,
        states: Set<QueryState> = [],
        timeValue: Int = 2,
        timeUnit: String = "weeks",
        reminderEnabled: Bool = false,
        reminderTime: Date? = nil,
        reminderWeekday: Int? = nil,
        involvement: QueryInvolvement = .needsMe,
        requestedTeamPaths: Set<String> = []
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.iconAccessibilityLabel = iconAccessibilityLabel
        self.repoPath = repoPath
        self.ticketPrefix = ticketPrefix
        self.states = states
        self.timeValue = timeValue
        self.timeUnit = timeUnit
        self.createdAt = Date()
        self.updatedAt = Date()
        self.reminderEnabled = reminderEnabled
        self.reminderTime = reminderTime
        self.reminderWeekday = reminderWeekday
        self.involvement = involvement
        self.requestedTeamPaths = requestedTeamPaths
    }

    /// Build a URL to open this query in the GitHub browser
    /// Note: GitHub doesn't support OR for is: filters, so multiple states will use the first state
    func buildBrowserURL() -> URL? {
        var queryParts: [String] = []

        // State filter - handle multi-select
        // Empty states = all states (no filter)
        // Single state = use that state
        // Multiple states = GitHub doesn't support OR, so we pick the first state (sorted for consistency)
        if !states.isEmpty {
            let sortedStates = states.sorted { $0.rawValue < $1.rawValue }
            if let firstState = sortedStates.first {
                switch firstState {
                case .merged:
                    queryParts.append("is:merged")
                case .open:
                    queryParts.append("is:open")
                case .closed:
                    queryParts.append("is:closed")
                case .all:
                    break
                }
            }
        }

        // Date filter
        let calendar = Calendar.current
        let now = Date()
        let startDate: Date

        switch timeUnit {
        case "days":
            startDate = calendar.date(byAdding: .day, value: -timeValue, to: now) ?? now
        case "weeks":
            startDate = calendar.date(byAdding: .weekOfYear, value: -timeValue, to: now) ?? now
        case "months":
            startDate = calendar.date(byAdding: .month, value: -timeValue, to: now) ?? now
        case "years":
            startDate = calendar.date(byAdding: .year, value: -timeValue, to: now) ?? now
        default:
            startDate = calendar.date(byAdding: .weekOfYear, value: -timeValue, to: now) ?? now
        }

        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let dateString = dateFormatter.string(from: startDate)

        // Date filter based on primary state
        if !states.isEmpty {
            let sortedStates = states.sorted { $0.rawValue < $1.rawValue }
            if let firstState = sortedStates.first {
                switch firstState {
                case .merged:
                    queryParts.append("merged:>=\(dateString)")
                case .closed:
                    queryParts.append("closed:>=\(dateString)")
                default:
                    queryParts.append("created:>=\(dateString)")
                }
            }
        } else {
            // Empty states = all, use created date
            queryParts.append("created:>=\(dateString)")
        }

        // Ticket prefix in title
        if let prefix = ticketPrefix, !prefix.isEmpty {
            queryParts.append("\(prefix) in:title")
        }

        let query = queryParts.joined(separator: " ")
        guard let encodedQuery = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return nil
        }

        return URL(string: "https://github.com/\(repoPath)/pulls?q=\(encodedQuery)")
    }

    /// Convert to ParsedQuery for execution
    /// Note: ParsedQuery only supports a single state, so we use the first state if multiple are selected
    func toParsedQuery() -> ParsedQuery {
        let calendar = Calendar.current
        let now = Date()
        let startDate: Date

        switch timeUnit {
        case "days":
            startDate = calendar.date(byAdding: .day, value: -timeValue, to: now) ?? now
        case "weeks":
            startDate = calendar.date(byAdding: .weekOfYear, value: -timeValue, to: now) ?? now
        case "months":
            startDate = calendar.date(byAdding: .month, value: -timeValue, to: now) ?? now
        case "years":
            startDate = calendar.date(byAdding: .year, value: -timeValue, to: now) ?? now
        default:
            startDate = calendar.date(byAdding: .weekOfYear, value: -timeValue, to: now) ?? now
        }

        // One state is fetched as asked; two or more are fetched as all and filtered to the chosen ones
        let chosen = Set(states.map(\.toQueryState)).subtracting([.all])
        let queryState: ParsedQuery.QueryState = chosen.count == 1 ? chosen.first ?? .all : .all

        return ParsedQuery(
            source: .github,
            ticketPrefix: ticketPrefix,
            dateRange: DateInterval(start: startDate, end: now),
            state: queryState,
            purpose: name,
            rawQuery: name,
            involvement: involvement,
            requestedTeamPaths: requestedTeamPaths,
            states: chosen.count > 1 ? chosen : []
        )
    }

    /// Whether two versions of a query differ in anything but `updatedAt`, which every store
    /// update stamps anew.
    static func differsIgnoringTimestamp(_ lhs: SavedGitHubQuery, _ rhs: SavedGitHubQuery) -> Bool {
        var lhs = lhs
        lhs.updatedAt = rhs.updatedAt
        return lhs != rhs
    }

    /// Whether `stored` fetches or filters differently from `active`, rather than differing only
    /// in name, icon or reminder
    static func changesResults(_ stored: SavedGitHubQuery, comparedTo active: SavedGitHubQuery) -> Bool {
        stored.repoPath != active.repoPath || stored.ticketPrefix != active.ticketPrefix
            || stored.states != active.states || stored.timeValue != active.timeValue
            || stored.timeUnit != active.timeUnit || stored.involvement != active.involvement
            || stored.requestedTeamPaths != active.requestedTeamPaths
    }
}

// MARK: - Available Icons

extension SavedGitHubQuery {
    enum IconCategory: String, CaseIterable, Identifiable, Hashable {
        case pullRequests = "Pull requests"
        case apple = "Apple and iOS"
        case mobile = "Mobile and devices"
        case languages = "Languages"
        case web = "Web"
        case tools = "Tools"

        var id: String { rawValue }
    }

    struct IconOption: Identifiable, Hashable {
        let symbol: String
        let name: String
        let category: IconCategory

        var id: String { symbol }
    }

    static let iconOptions: [IconOption] = [
        .init(symbol: "arrow.triangle.pull", name: "Pull request", category: .pullRequests),
        .init(symbol: "arrow.triangle.branch", name: "Branch", category: .pullRequests),
        .init(symbol: "iphone", name: "iPhone", category: .apple),
        .init(symbol: "ipad.landscape", name: "iPad", category: .apple),
        .init(symbol: "applewatch", name: "Apple Watch", category: .apple),
        .init(symbol: "app.dashed", name: "Android or iOS app", category: .mobile),
        .init(symbol: "laptopcomputer", name: "Laptop", category: .mobile),
        .init(symbol: "desktopcomputer", name: "Desktop", category: .mobile),
        .init(symbol: "swift", name: "Swift", category: .languages),
        .init(symbol: "cup.and.saucer", name: "Java", category: .languages),
        .init(symbol: "curlybraces", name: "Code", category: .languages),
        .init(symbol: "globe", name: "Website", category: .web),
        .init(symbol: "terminal", name: "Command line", category: .tools),
        .init(symbol: "hammer", name: "Build tools", category: .tools)
    ]

    /// Kept as a symbol-only view for callers that only need the persisted values.
    static var availableIcons: [String] { iconOptions.map(\.symbol) }

    var resolvedIconAccessibilityLabel: String {
        if let iconAccessibilityLabel, !iconAccessibilityLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return iconAccessibilityLabel
        }
        return Self.iconOptions.first(where: { $0.symbol == icon })?.name ?? "Custom icon"
    }
}

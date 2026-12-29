import Foundation

/// Unified saved query type that wraps GitHub queries
/// Allows storing queries in a single list while maintaining type safety
enum SavedQuery: Identifiable, Codable, Hashable {
    case github(SavedGitHubQuery)

    var id: UUID {
        switch self {
        case .github(let query): return query.id
        }
    }

    var name: String {
        switch self {
        case .github(let query): return query.name
        }
    }

    var icon: String {
        switch self {
        case .github(let query): return query.icon
        }
    }

    var iconAccessibilityLabel: String {
        switch self {
        case .github(let query): query.resolvedIconAccessibilityLabel
        }
    }

    var accessibilityLabel: String {
        "\(name), \(iconAccessibilityLabel) icon"
    }

    var createdAt: Date {
        switch self {
        case .github(let query): return query.createdAt
        }
    }

    var updatedAt: Date {
        switch self {
        case .github(let query): return query.updatedAt
        }
    }

    /// SF Symbol for the source type (shown on the right of the row)
    var sourceIcon: String {
        switch self {
        case .github: return "arrow.triangle.pull"  // GitHub PR icon
        }
    }

    /// Source type name for accessibility/tooltips
    var sourceTypeName: String {
        switch self {
        case .github: return "GitHub"
        }
    }

    /// Whether this is a GitHub query
    var isGitHub: Bool {
        if case .github = self { return true }
        return false
    }

    // MARK: - Reminder Properties

    /// Whether a reminder is enabled for this query
    var reminderEnabled: Bool {
        switch self {
        case .github(let query): return query.reminderEnabled
        }
    }

    /// Time of day for the reminder
    var reminderTime: Date? {
        switch self {
        case .github(let query): return query.reminderTime
        }
    }

    /// Day of week for reminder (nil = daily)
    var reminderWeekday: Int? {
        switch self {
        case .github(let query): return query.reminderWeekday
        }
    }

    /// Get the underlying GitHub query if this is a GitHub type
    var gitHubQuery: SavedGitHubQuery? {
        if case .github(let query) = self { return query }
        return nil
    }

    /// Build browser URL for opening in browser
    func buildBrowserURL() -> URL? {
        switch self {
        case .github(let query):
            return query.buildBrowserURL()
        }
    }

    // MARK: - Mutating helpers

    /// Update the name of the underlying query
    mutating func updateName(_ newName: String) {
        switch self {
        case .github(var query):
            query.name = newName
            query.updatedAt = Date()
            self = .github(query)
        }
    }

    /// Update the icon of the underlying query
    mutating func updateIcon(_ newIcon: String, accessibilityLabel: String? = nil) {
        switch self {
        case .github(var query):
            query.icon = newIcon
            query.iconAccessibilityLabel = accessibilityLabel
            query.updatedAt = Date()
            self = .github(query)
        }
    }
}

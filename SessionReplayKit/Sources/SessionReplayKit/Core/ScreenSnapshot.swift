import Foundation

/// Captures the current screen state for replay reconstruction
public struct ScreenSnapshot: Codable, Equatable, Sendable {
    /// Screen identifier (e.g., "IssueDetail", "Dashboard")
    public let name: String

    /// Navigation stack (e.g., ["Dashboard", "IssueList", "IssueDetail"])
    public let route: [String]

    /// Key data displayed on screen (e.g., ["issueKey": "MEDIA-123", "title": "Fix login"])
    /// Sensitive data should NEVER be included here
    public let displayData: [String: String]

    /// UI state flags (e.g., ["isExpanded": true, "isLoading": false])
    public let uiState: [String: Bool]

    public init(
        name: String,
        route: [String] = [],
        displayData: [String: String] = [:],
        uiState: [String: Bool] = [:]
    ) {
        self.name = name
        self.route = route
        self.displayData = displayData
        self.uiState = uiState
    }

    public static let unknown = ScreenSnapshot(name: "Unknown")
}

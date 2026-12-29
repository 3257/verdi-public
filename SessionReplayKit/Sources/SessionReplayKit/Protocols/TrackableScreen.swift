import Foundation

/// Protocol for type-safe screen tracking.
///
/// Conform your app's screen enum to this protocol:
/// ```swift
/// enum AppScreen: TrackableScreen {
///     case dashboard
///     case settings(SettingsScreen)
///     case issueDetail(key: String)
///
///     var name: String {
///         switch self {
///         case .dashboard: return "Dashboard"
///         case .settings(let sub): return "Settings/\(sub.name)"
///         case .issueDetail(let key): return "IssueDetail"
///         }
///     }
///
///     var route: [String] {
///         switch self {
///         case .dashboard: return ["Dashboard"]
///         case .settings(let sub): return ["Settings"] + [sub.name]
///         case .issueDetail: return ["Dashboard", "IssueDetail"]
///         }
///     }
///
///     var displayData: [String: String] {
///         switch self {
///         case .issueDetail(let key): return ["issueKey": key]
///         default: return [:]
///         }
///     }
/// }
/// ```
public protocol TrackableScreen: Sendable {
    /// Unique screen identifier (e.g., "Dashboard", "Settings/Debug")
    var name: String { get }

    /// Navigation stack leading to this screen
    var route: [String] { get }

    /// Key data to display (avoid sensitive info)
    var displayData: [String: String] { get }

    /// UI state flags
    var uiState: [String: Bool] { get }
}

// MARK: - Default Implementations

public extension TrackableScreen {
    var route: [String] { [name] }
    var displayData: [String: String] { [:] }
    var uiState: [String: Bool] { [:] }
}

// MARK: - Convenience Conversion

public extension TrackableScreen {
    /// Convert to ScreenSnapshot for recording
    func toSnapshot() -> ScreenSnapshot {
        ScreenSnapshot(
            name: name,
            route: route,
            displayData: displayData,
            uiState: uiState
        )
    }
}

// MARK: - String Conformance

/// Allow using raw strings as screens for simple cases or migration
extension String: TrackableScreen {
    public var name: String { self }
}

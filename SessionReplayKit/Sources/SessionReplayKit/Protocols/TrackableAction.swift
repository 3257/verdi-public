import Foundation

/// Protocol for type-safe action tracking.
///
/// Conform your app's action enum to this protocol:
/// ```swift
/// enum AppAction: TrackableAction {
///     case fetchData
///     case generateSummary
///     case settings(SettingsAction)
///
///     var id: String {
///         switch self {
///         case .fetchData: return "fetchData"
///         case .generateSummary: return "generateSummary"
///         case .settings(let sub): return "settings.\(sub.id)"
///         }
///     }
///
///     var label: String? {
///         switch self {
///         case .fetchData: return "Fetch Data"
///         case .generateSummary: return "Generate Summary"
///         case .settings(let sub): return sub.label
///         }
///     }
/// }
/// ```
public protocol TrackableAction: Sendable {
    /// Unique action identifier (e.g., "fetchData", "settings.toggleDarkMode")
    var id: String { get }

    /// Human-readable label for the action
    var label: String? { get }

    /// Default gesture type (can be overridden per action)
    var gesture: GestureType { get }
}

// MARK: - Default Implementations

public extension TrackableAction {
    var label: String? { nil }
    var gesture: GestureType { .tap }
}

// MARK: - Convenience Conversion

public extension TrackableAction {
    /// Convert to ActionInfo for recording
    func toActionInfo(inputValue: String? = nil) -> ActionInfo {
        ActionInfo(
            gesture: gesture,
            targetId: id,
            targetLabel: label,
            inputValue: inputValue
        )
    }
}

// MARK: - String Conformance

/// Allow using raw strings as actions for simple cases or migration
extension String: TrackableAction {
    public var id: String { self }
}

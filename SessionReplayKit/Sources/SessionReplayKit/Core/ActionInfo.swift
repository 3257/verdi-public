import Foundation

/// Details about a user action
public struct ActionInfo: Codable, Equatable, Sendable {
    /// Type of gesture performed
    public let gesture: GestureType

    /// Identifier of the target element (e.g., "generateSummaryButton")
    public let targetId: String

    /// Human-readable label (e.g., "Generate Summary")
    public let targetLabel: String?

    /// For text inputs, the sanitized value (no passwords/tokens)
    public let inputValue: String?

    public init(
        gesture: GestureType,
        targetId: String,
        targetLabel: String? = nil,
        inputValue: String? = nil
    ) {
        self.gesture = gesture
        self.targetId = targetId
        self.targetLabel = targetLabel
        self.inputValue = inputValue
    }
}

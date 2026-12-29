import Foundation

/// Outcome of an operation
public struct ResultInfo: Codable, Equatable, Sendable {
    /// Whether the operation succeeded
    public let success: Bool

    /// Human-readable summary (e.g., "Loaded 23 issues")
    public let summary: String

    /// How long the operation took
    public let duration: TimeInterval?

    /// Error message if failed (no stack traces or sensitive data)
    public let errorMessage: String?

    public init(
        success: Bool,
        summary: String,
        duration: TimeInterval? = nil,
        errorMessage: String? = nil
    ) {
        self.success = success
        self.summary = summary
        self.duration = duration
        self.errorMessage = errorMessage
    }

    public static func success(_ summary: String, duration: TimeInterval? = nil) -> ResultInfo {
        ResultInfo(success: true, summary: summary, duration: duration)
    }

    public static func failure(_ errorMessage: String, duration: TimeInterval? = nil) -> ResultInfo {
        ResultInfo(success: false, summary: "Failed", duration: duration, errorMessage: errorMessage)
    }
}

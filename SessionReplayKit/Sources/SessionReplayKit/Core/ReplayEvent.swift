import Foundation

/// A single event in the session replay trail
public struct ReplayEvent: Codable, Identifiable, Equatable, Sendable {
    /// Unique identifier for this event
    public let id: UUID

    /// When this event occurred
    public let timestamp: Date

    /// Type of event
    public let type: EventType

    /// Screen state at the time of this event
    public let screen: ScreenSnapshot

    /// Action details (for user interaction events)
    public let action: ActionInfo?

    /// Operation result (for async operations)
    public let result: ResultInfo?

    /// Additional context (service name, operation name, etc.)
    public let context: [String: String]

    /// Source file (for debugging)
    public let file: String

    /// Source function (for debugging)
    public let function: String

    /// Source line (for debugging)
    public let line: Int

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        type: EventType,
        screen: ScreenSnapshot,
        action: ActionInfo? = nil,
        result: ResultInfo? = nil,
        context: [String: String] = [:],
        file: String = #file,
        function: String = #function,
        line: Int = #line
    ) {
        self.id = id
        self.timestamp = timestamp
        self.type = type
        self.screen = screen
        self.action = action
        self.result = result
        self.context = context
        // Strip path, keep just filename
        self.file = (file as NSString).lastPathComponent
        self.function = function
        self.line = line
    }
}

// MARK: - Human-Readable Formatting

extension ReplayEvent {
    /// Format for human-readable log output
    public func formatted() -> String {
        let timeFormatter = DateFormatter()
        timeFormatter.dateFormat = "HH:mm:ss.SSS"
        let timeString = timeFormatter.string(from: timestamp)

        var parts: [String] = ["[\(timeString)]", type.rawValue.uppercased()]

        // Add screen context
        if type == .screenView || type == .navigationPush {
            parts.append(screen.name)
        }

        // Add action details
        if let action = action {
            parts.append("\(action.gesture.rawValue) → \"\(action.targetLabel ?? action.targetId)\"")
        }

        // Add context
        if !context.isEmpty {
            let contextStr = context.map { "\($0.key): \($0.value)" }.joined(separator: ", ")
            parts.append("{\(contextStr)}")
        }

        // Add result
        if let result = result {
            if result.success {
                parts.append("✓ \(result.summary)")
            } else {
                parts.append("✗ \(result.errorMessage ?? "Failed")")
            }
            if let duration = result.duration {
                parts.append(String(format: "(%.2fs)", duration))
            }
        }

        return parts.joined(separator: " ")
    }
}

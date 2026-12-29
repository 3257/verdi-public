import Foundation
import os.log

/// Records user sessions for replay and debugging.
/// Captures screen state, user actions, network calls, and errors.
///
/// This class is platform-agnostic. For lifecycle events (app foreground/background),
/// set up platform-specific observers in your app and call `record(.appForeground)` etc.
public actor SessionRecorder {
    // MARK: - Singleton

    public static let shared = SessionRecorder()

    // MARK: - Console Logging

    /// os.Logger for console output (visible in Xcode) - nonisolated for immediate output
    private nonisolated let consoleLogger = os.Logger(subsystem: "com.sessionreplaykit", category: "Session")

    // MARK: - Configuration

    /// Maximum number of events to keep in memory (ring buffer)
    public var maxEvents: Int = 1000

    /// Whether recording is enabled
    public var isEnabled: Bool = true

    // MARK: - State

    /// The current screen state (updated by views)
    public private(set) var currentScreen: ScreenSnapshot = .unknown

    /// All recorded events (ring buffer)
    public private(set) var events: [ReplayEvent] = []

    /// Number of events recorded this session
    public private(set) var totalEventsRecorded: Int = 0

    // MARK: - Initialization

    public init() {
        // Note: Can't call record() in actor init, will record app launch on first access
    }

    /// Called to initialize and record app launch. Call this once at app startup.
    public func start() {
        record(.appLaunch)
    }

    // MARK: - Configuration Setters

    /// Enable or disable recording
    public func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
    }

    /// Set the maximum number of events to keep in memory
    public func setMaxEvents(_ max: Int) {
        maxEvents = Swift.max(0, max)
        trimToMaxEvents()
    }

    // MARK: - Screen State

    /// Update the current screen state. Call this from views when screen changes.
    public func updateScreen(_ screen: ScreenSnapshot) {
        guard isEnabled else { return }

        let previousScreen = currentScreen
        currentScreen = screen

        // Only record if screen actually changed
        if previousScreen.name != screen.name {
            record(.screenView, screen: screen)
        }
    }

    /// Update screen using a TrackableScreen conforming type
    public func updateScreen<S: TrackableScreen>(_ screen: S) {
        updateScreen(screen.toSnapshot())
    }

    /// Convenience to update screen with just a name
    public func updateScreen(
        name: String,
        route: [String] = [],
        data: [String: String] = [:],
        ui: [String: Bool] = [:]
    ) {
        updateScreen(ScreenSnapshot(name: name, route: route, displayData: data, uiState: ui))
    }

    // MARK: - Recording Events

    /// Record an event with current screen state
    public func record(
        _ type: EventType,
        screen: ScreenSnapshot? = nil,
        action: ActionInfo? = nil,
        result: ResultInfo? = nil,
        context: [String: String] = [:],
        file: String = #file,
        function: String = #function,
        line: Int = #line
    ) {
        guard isEnabled else { return }

        let event = ReplayEvent(
            type: type,
            screen: screen ?? currentScreen,
            action: action,
            result: result,
            context: context,
            file: file,
            function: function,
            line: line
        )

        appendEvent(event)
    }

    // MARK: - Convenience Recording Methods

    /// Record a user tap action
    public func recordTap(
        targetId: String,
        label: String? = nil,
        file: String = #file,
        function: String = #function,
        line: Int = #line
    ) {
        record(
            .tap,
            action: ActionInfo(gesture: .tap, targetId: targetId, targetLabel: label),
            file: file,
            function: function,
            line: line
        )
    }

    /// Record a tap using a TrackableAction
    public func recordTap<A: TrackableAction>(
        _ action: A,
        file: String = #file,
        function: String = #function,
        line: Int = #line
    ) {
        record(
            .tap,
            action: action.toActionInfo(),
            file: file,
            function: function,
            line: line
        )
    }

    /// Record text input (sanitizes sensitive fields)
    public func recordInput(
        targetId: String,
        label: String? = nil,
        value: String? = nil,
        file: String = #file,
        function: String = #function,
        line: Int = #line
    ) {
        // Sanitize sensitive values
        let sanitizedValue: String?
        if let value = value {
            let sensitivePatterns = ["password", "token", "secret", "key", "credential", "auth"]
            let isSensitive = sensitivePatterns.contains { targetId.lowercased().contains($0) }
            sanitizedValue = isSensitive ? "[REDACTED]" : value
        } else {
            sanitizedValue = nil
        }

        record(
            .textInput,
            action: ActionInfo(gesture: .tap, targetId: targetId, targetLabel: label, inputValue: sanitizedValue),
            file: file,
            function: function,
            line: line
        )
    }

    /// Record a network operation start
    public func recordNetworkStart(
        service: String,
        operation: String,
        params: [String: String] = [:],
        file: String = #file,
        function: String = #function,
        line: Int = #line
    ) {
        var context = params
        context["service"] = service
        context["operation"] = operation

        record(.networkStart, context: context, file: file, function: function, line: line)
    }

    /// Record a network operation result
    public func recordNetworkResult(
        service: String,
        operation: String,
        success: Bool,
        summary: String,
        duration: TimeInterval? = nil,
        errorMessage: String? = nil,
        file: String = #file,
        function: String = #function,
        line: Int = #line
    ) {
        let result = ResultInfo(
            success: success,
            summary: summary,
            duration: duration,
            errorMessage: errorMessage
        )

        record(
            success ? .networkSuccess : .networkFailure,
            result: result,
            context: ["service": service, "operation": operation],
            file: file,
            function: function,
            line: line
        )
    }

    /// Record an AI operation start
    public func recordAIStart(
        provider: String,
        operation: String,
        file: String = #file,
        function: String = #function,
        line: Int = #line
    ) {
        record(
            .aiStart,
            context: ["provider": provider, "operation": operation],
            file: file,
            function: function,
            line: line
        )
    }

    /// Record an AI operation result
    public func recordAIResult(
        provider: String,
        operation: String,
        success: Bool,
        summary: String,
        duration: TimeInterval? = nil,
        tokenCount: Int? = nil,
        errorMessage: String? = nil,
        file: String = #file,
        function: String = #function,
        line: Int = #line
    ) {
        var context = ["provider": provider, "operation": operation]
        if let tokenCount = tokenCount {
            context["tokens"] = String(tokenCount)
        }

        let result = ResultInfo(
            success: success,
            summary: summary,
            duration: duration,
            errorMessage: errorMessage
        )

        record(
            success ? .aiComplete : .aiFailure,
            result: result,
            context: context,
            file: file,
            function: function,
            line: line
        )
    }

    /// Record a non-fatal error
    public func recordError(
        category: String,
        message: String,
        context: [String: String] = [:],
        file: String = #file,
        function: String = #function,
        line: Int = #line
    ) {
        var fullContext = context
        fullContext["category"] = category
        fullContext["message"] = message

        record(.errorNonFatal, context: fullContext, file: file, function: function, line: line)
    }

    // MARK: - Management

    /// Clear all recorded events
    public func clear() {
        events.removeAll()
        totalEventsRecorded = 0
    }

    // MARK: - Snapshot for UI

    /// Get a snapshot of current state for UI consumption
    public var snapshot: SessionSnapshot {
        SessionSnapshot(
            events: events,
            currentScreen: currentScreen,
            totalEventsRecorded: totalEventsRecorded,
            isEnabled: isEnabled
        )
    }

    // MARK: - Private

    private func appendEvent(_ event: ReplayEvent) {
        events.append(event)
        totalEventsRecorded += 1

        trimToMaxEvents()

        // Log to console (nonisolated, thread-safe)
        logEventToConsole(event)
    }

    /// Ring buffer: drop the oldest events beyond `maxEvents`.
    private func trimToMaxEvents() {
        let excess = events.count - Swift.max(0, maxEvents)
        if excess > 0 {
            events.removeFirst(excess)
        }
    }

    /// Format and log an event to os.log for Xcode console visibility
    private nonisolated func logEventToConsole(_ event: ReplayEvent) {
        let typeStr = event.type.rawValue.uppercased()
        let screenName = event.screen.name

        // Build context string
        var parts: [String] = []
        if !event.context.isEmpty {
            parts.append(contentsOf: event.context.map { "\($0.key)=\($0.value)" })
        }
        if let result = event.result {
            if result.success {
                parts.append("✓ \(result.summary)")
            } else {
                parts.append("✗ \(result.errorMessage ?? result.summary)")
            }
            if let duration = result.duration {
                parts.append(String(format: "%.2fs", duration))
            }
        }
        let contextStr = parts.isEmpty ? "" : " {\(parts.joined(separator: ", "))}"

        let message = "[\(typeStr)] \(screenName)\(contextStr)"

        // Use appropriate log level based on event type
        switch event.type {
        case .errorNonFatal, .errorFatal, .networkFailure, .aiFailure:
            consoleLogger.error("\(message)")
        default:
            consoleLogger.info("\(message)")
        }
    }
}

// MARK: - Session Snapshot

/// Immutable snapshot of session state for UI consumption
public struct SessionSnapshot: Sendable {
    public let events: [ReplayEvent]
    public let currentScreen: ScreenSnapshot
    public let totalEventsRecorded: Int
    public let isEnabled: Bool

    public static let empty = SessionSnapshot(
        events: [],
        currentScreen: .unknown,
        totalEventsRecorded: 0,
        isEnabled: true
    )
}

// MARK: - Global Convenience Function

/// Global convenience function to record events
/// Usage: await session(.tap, action: ActionInfo(gesture: .tap, targetId: "myButton"))
public func session(
    _ type: EventType,
    screen: ScreenSnapshot? = nil,
    action: ActionInfo? = nil,
    result: ResultInfo? = nil,
    context: [String: String] = [:],
    file: String = #file,
    function: String = #function,
    line: Int = #line
) async {
    await SessionRecorder.shared.record(
        type,
        screen: screen,
        action: action,
        result: result,
        context: context,
        file: file,
        function: function,
        line: line
    )
}

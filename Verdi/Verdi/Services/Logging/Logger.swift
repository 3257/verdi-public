import Foundation
import os.log
import SessionReplayKit

// MARK: - Logger Utility

/// Structured logger that records to console (os.log), session replay, and Sentry when configured.
/// Thread-safe - can be called from any thread without await.
enum Logger {
    enum Level: String {
        case debug = "DEBUG"
        case info = "INFO"
        case warning = "WARNING"
        case error = "ERROR"
    }

    /// os.Logger for console output - thread-safe
    private static let osLogger = os.Logger(subsystem: "com.verdi", category: "App")

    /// Log a message with optional context
    static func log(
        _ level: Level,
        category: String,
        message: String,
        context: [String: String] = [:],
        file: String = #file,
        function: String = #function,
        line: Int = #line
    ) {
        // Console output via os.log (thread-safe)
        let formattedMessage = "[\(category)] \(message)"
        switch level {
        case .debug:
            osLogger.debug("\(formattedMessage)")
        case .info:
            osLogger.info("\(formattedMessage)")
        case .warning:
            osLogger.warning("\(formattedMessage)")
        case .error:
            osLogger.error("\(formattedMessage)")
        }

        // Record to session replay for errors and warnings (dispatch to actor)
        switch level {
        case .error:
            Task {
                await SessionRecorder.shared.recordError(
                    category: category,
                    message: message,
                    context: context,
                    file: file,
                    function: function,
                    line: line
                )
            }
        case .warning:
            var ctx = context
            ctx["level"] = "warning"
            Task {
                await SessionRecorder.shared.record(
                    .errorNonFatal,
                    context: ctx,
                    file: file,
                    function: function,
                    line: line
                )
            }
        case .info, .debug:
            // Only record in session if explicitly needed (to avoid noise)
            break
        }

        // Send to Sentry as a breadcrumb (dispatch to main actor)
        Task { @MainActor in
            CrashReportingService.shared.log("[\(category)] \(message)")
        }
    }

    // MARK: - Convenience Methods

    static func debug(_ category: String, _ message: String, context: [String: String] = [:], file: String = #file, function: String = #function, line: Int = #line) {
        log(.debug, category: category, message: message, context: context, file: file, function: function, line: line)
    }

    static func info(_ category: String, _ message: String, context: [String: String] = [:], file: String = #file, function: String = #function, line: Int = #line) {
        log(.info, category: category, message: message, context: context, file: file, function: function, line: line)
    }

    static func warning(_ category: String, _ message: String, context: [String: String] = [:], file: String = #file, function: String = #function, line: Int = #line) {
        log(.warning, category: category, message: message, context: context, file: file, function: function, line: line)
    }

    static func error(_ category: String, _ message: String, error: Error? = nil, context: [String: String] = [:], file: String = #file, function: String = #function, line: Int = #line) {
        var ctx = context
        if let error = error {
            ctx["errorDescription"] = error.localizedDescription
        }
        log(.error, category: category, message: message, context: ctx, file: file, function: function, line: line)

        // Also report actual errors to Sentry when configured.
        if let error = error {
            let userInfo = ctx.reduce(into: [:]) { $0[$1.key] = $1.value as Any }
            Task { @MainActor in
                CrashReportingService.shared.recordError(error, userInfo: userInfo)
            }
        }
    }
}

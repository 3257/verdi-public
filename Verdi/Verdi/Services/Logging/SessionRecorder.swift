import Foundation
import AppKit
import SessionReplayKit

// MARK: - macOS Session Recorder Extensions
// This file adds macOS-specific functionality to the SessionReplayKit package's SessionRecorder

// MARK: - Lifecycle Observer Setup

/// Sets up macOS app lifecycle observers to automatically track foreground/background/terminate events.
/// Call this once during app initialization.
@MainActor
func setupSessionRecorderLifecycleObservers() {
    // Start session recording
    Task {
        await SessionRecorder.shared.start()
    }

    // App became active
    NotificationCenter.default.addObserver(
        forName: NSApplication.didBecomeActiveNotification,
        object: nil,
        queue: .main
    ) { _ in
        Task {
            await SessionRecorder.shared.record(.appForeground)
        }
    }

    // App resigned active
    NotificationCenter.default.addObserver(
        forName: NSApplication.didResignActiveNotification,
        object: nil,
        queue: .main
    ) { _ in
        Task {
            await SessionRecorder.shared.record(.appBackground)
        }
    }

    // App will terminate
    NotificationCenter.default.addObserver(
        forName: NSApplication.willTerminateNotification,
        object: nil,
        queue: .main
    ) { _ in
        Task {
            await SessionRecorder.shared.record(.appTerminate)
        }
    }
}

// MARK: - Clipboard Extension (macOS)

extension SessionRecorder {
    /// Copy JSONL export to clipboard (macOS only)
    public func copyToClipboard() async {
        let jsonl = exportJSONL()
        await MainActor.run {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(jsonl, forType: .string)
        }
    }

    /// Copy human-readable log to clipboard (macOS only)
    public func copyReadableToClipboard() async {
        let readable = exportReadable()
        await MainActor.run {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(readable, forType: .string)
        }
    }
}

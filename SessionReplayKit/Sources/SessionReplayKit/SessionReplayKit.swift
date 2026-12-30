// SessionReplayKit
// Cross-platform session replay and tracking for Apple platforms
//
// This package provides the infrastructure for session replay logging.
// It is intentionally platform-agnostic - no AppKit/UIKit imports.
//
// ## Package Provides:
// - Protocols: TrackableScreen, TrackableAction
// - Core types: EventType, GestureType, ScreenSnapshot, ActionInfo, ResultInfo, ReplayEvent
// - SessionRecorder: Records events to a ring buffer
// - Export: JSONL and human-readable formats
// - SwiftUI modifier: trackScreen()
//
// ## App Provides:
// - Concrete screen enum conforming to TrackableScreen
// - Concrete action enum conforming to TrackableAction
// - Platform-specific lifecycle observers (optional)
// - Platform-specific clipboard handling (optional)
//
// ## Usage:
//
// 1. Define your app's screens:
//
//    enum AppScreen: TrackableScreen {
//        case dashboard
//        case settings(SettingsScreen)
//        case detail(id: String)
//
//        var name: String {
//            switch self {
//            case .dashboard: return "Dashboard"
//            case .settings(let sub): return "Settings/\(sub.name)"
//            case .detail: return "Detail"
//            }
//        }
//    }
//
// 2. Track screens in your views:
//
//    MyView()
//        .trackScreen(AppScreen.dashboard)
//
// 3. Track user actions:
//
//    enum AppAction: TrackableAction {
//        case fetchData
//        case submit
//        var id: String { ... }
//        var label: String? { ... }
//    }
//
//    Button("Submit") {
//        Task { await SessionRecorder.shared.recordTap(AppAction.submit) }
//    }
//
// 4. Set up lifecycle observers in your app (platform-specific):
//
//    // macOS
//    NotificationCenter.default.addObserver(
//        forName: NSApplication.didBecomeActiveNotification, ...
//    ) { _ in SessionRecorder.shared.record(.appForeground) }
//
//    // iOS
//    NotificationCenter.default.addObserver(
//        forName: UIApplication.didBecomeActiveNotification, ...
//    ) { _ in SessionRecorder.shared.record(.appForeground) }
//
// 5. Export session logs:
//
//    let jsonl = SessionRecorder.shared.exportJSONL()
//
//    // Platform-specific clipboard (in your app):
//    #if os(macOS)
//    NSPasteboard.general.setString(jsonl, forType: .string)
//    #elseif os(iOS)
//    UIPasteboard.general.string = jsonl
//    #endif
//

# SessionReplayKit

A platform-agnostic Swift package for session replay and user action tracking across all Apple platforms.

## Features

- **Pure Swift** - No AppKit/UIKit dependencies in the core package
- **Cross-platform** - Works on macOS, iOS, watchOS, tvOS, and visionOS
- **Type-safe** - Define screens and actions as Swift enums with protocol conformance
- **SwiftUI integration** - View modifiers and tracked button components
- **JSONL export** - Compatible with web-based replay viewers
- **Ring buffer** - Configurable event limit to control memory usage
- **Delegate support** - Forward events to crash reporting or other logging services
- **Automatic sanitization** - Sensitive input fields are automatically redacted

## Requirements

- Swift 6.0+
- macOS 14+ / iOS 17+ / watchOS 10+ / tvOS 17+ / visionOS 1+

## Installation

### Swift Package Manager

Add to your `Package.swift`:

```swift
dependencies: [
    .package(path: "../SessionReplayKit")
]
```

### Xcode Project

1. File → Add Package Dependencies
2. Select **Add Local** and choose the `SessionReplayKit` folder
3. Add `SessionReplayKit` to your target

## Quick Start

### 1. Define Your Screens (Type-Safe)

Create an enum conforming to `TrackableScreen`:

```swift
import SessionReplayKit

enum AppScreen: TrackableScreen, Sendable {
    case dashboard
    case settings(SettingsScreen)
    case issueDetail(key: String)

    enum SettingsScreen: TrackableScreen, Sendable {
        case general, privacy, debug
        var name: String { String(describing: self).capitalized }
    }

    var name: String {
        switch self {
        case .dashboard: return "Dashboard"
        case .settings(let sub): return "Settings/\(sub.name)"
        case .issueDetail: return "IssueDetail"
        }
    }

    var route: [String] {
        switch self {
        case .dashboard: return ["Dashboard"]
        case .settings(let sub): return ["Settings", sub.name]
        case .issueDetail: return ["Dashboard", "IssueDetail"]
        }
    }

    var displayData: [String: String] {
        switch self {
        case .issueDetail(let key): return ["issueKey": key]
        default: return [:]
        }
    }
}
```

### 2. Define Your Actions (Type-Safe)

Create an enum conforming to `TrackableAction`:

```swift
enum AppAction: TrackableAction, Sendable {
    case submitForm
    case deleteItem(id: String)
    case refreshData

    var id: String {
        switch self {
        case .submitForm: return "submit_form"
        case .deleteItem(let id): return "delete_item_\(id)"
        case .refreshData: return "refresh_data"
        }
    }

    var label: String? {
        switch self {
        case .submitForm: return "Submit Form"
        case .deleteItem: return "Delete Item"
        case .refreshData: return "Refresh"
        }
    }
}
```

### 3. Track Screens in SwiftUI

```swift
struct DashboardView: View {
    var body: some View {
        VStack {
            // Your content
        }
        .trackScreen(AppScreen.dashboard)  // Type-safe
    }
}

struct IssueDetailView: View {
    let issueKey: String

    var body: some View {
        VStack {
            // Your content
        }
        .trackScreen(AppScreen.issueDetail(key: issueKey))
    }
}

// String-based tracking (for migration or simple cases)
struct LegacyView: View {
    var body: some View {
        Text("Hello")
            .trackScreen("LegacyScreen", route: ["Home", "Legacy"])
    }
}
```

### 4. Track Button Taps

**Using view modifier:**
```swift
Button("Submit") { performSubmit() }
    .trackTap(AppAction.submitForm, perform: { })

// Or string-based
Button("Delete") { deleteItem() }
    .trackTap(id: "delete_button", label: "Delete", action: { })
```

**Using TrackedButton:**
```swift
// Type-safe
TypedTrackedButton(AppAction.submitForm, action: { performSubmit() }) {
    Text("Submit")
}

// String-based
TrackedButton("Submit", id: "submit_btn") {
    performSubmit()
}
```

### 5. Set Up Lifecycle Observers

Since lifecycle events are platform-specific, set them up in your app:

**macOS:**
```swift
import AppKit

func setupLifecycleTracking() {
    NotificationCenter.default.addObserver(
        forName: NSApplication.didBecomeActiveNotification,
        object: nil, queue: .main
    ) { _ in
        Task { @MainActor in
            SessionRecorder.shared.record(.appForeground)
        }
    }

    NotificationCenter.default.addObserver(
        forName: NSApplication.didResignActiveNotification,
        object: nil, queue: .main
    ) { _ in
        Task { @MainActor in
            SessionRecorder.shared.record(.appBackground)
        }
    }
}
```

**iOS:**
```swift
import UIKit

func setupLifecycleTracking() {
    NotificationCenter.default.addObserver(
        forName: UIApplication.didBecomeActiveNotification,
        object: nil, queue: .main
    ) { _ in
        Task { @MainActor in
            SessionRecorder.shared.record(.appForeground)
        }
    }

    NotificationCenter.default.addObserver(
        forName: UIApplication.didEnterBackgroundNotification,
        object: nil, queue: .main
    ) { _ in
        Task { @MainActor in
            SessionRecorder.shared.record(.appBackground)
        }
    }
}
```

## API Reference

### SessionRecorder

The main singleton for recording events.

```swift
@MainActor
public final class SessionRecorder {
    public static let shared: SessionRecorder

    // Configuration
    public var maxEvents: Int           // Ring buffer size (default: 1000)
    public var isEnabled: Bool          // Enable/disable recording
    public var delegate: SessionRecorderDelegate?

    // State
    public var currentScreen: ScreenSnapshot
    public var events: [ReplayEvent]
    public var totalEventsRecorded: Int

    // Screen tracking
    public func updateScreen(_ screen: ScreenSnapshot)
    public func updateScreen<S: TrackableScreen>(_ screen: S)
    public func updateScreen(name: String, route: [String], data: [String: String], ui: [String: Bool])

    // Event recording
    public func record(_ type: EventType, screen: ScreenSnapshot?, action: ActionInfo?, result: ResultInfo?, context: [String: String])
    public func recordTap(targetId: String, label: String?)
    public func recordTap<A: TrackableAction>(_ action: A)
    public func recordInput(targetId: String, label: String?, value: String?)  // Auto-sanitizes sensitive fields

    // Network tracking
    public func recordNetworkStart(service: String, operation: String, params: [String: String])
    public func recordNetworkResult(service: String, operation: String, success: Bool, summary: String, duration: TimeInterval?, errorMessage: String?)

    // AI operation tracking
    public func recordAIStart(provider: String, operation: String)
    public func recordAIResult(provider: String, operation: String, success: Bool, summary: String, duration: TimeInterval?, tokenCount: Int?, errorMessage: String?)

    // Error tracking
    public func recordError(category: String, message: String, context: [String: String])

    // Export
    public func exportJSONL() -> String      // For replay viewers
    public func exportReadable() -> String   // Human-readable log
    public func exportJSON() -> String?      // JSON array format

    // Management
    public func clear()
}
```

### Global Convenience Function

```swift
// Quick recording without accessing singleton
session(.tap, action: ActionInfo(gesture: .tap, targetId: "myButton"))
```

### Async Operation Tracking

```swift
// Automatically tracks timing, success/failure
let result = try await trackOperation(
    service: "SearchService",
    operation: "search",
    params: ["query": "status=open"]
) {
    try await searchService.search(query)
}
```

### Event Types

```swift
public enum EventType: String, Codable, Sendable {
    case appLaunch, appForeground, appBackground, appTerminate
    case screenView
    case tap, doubleTap, longPress, swipe, pan, scroll
    case textInput, textChange
    case networkStart, networkSuccess, networkFailure
    case aiStart, aiComplete, aiFailure
    case errorNonFatal, errorFatal
    case custom
}
```

### Protocols

**TrackableScreen:**
```swift
public protocol TrackableScreen: Sendable {
    var name: String { get }
    var route: [String] { get }           // Default: [name]
    var displayData: [String: String] { get }  // Default: [:]
    var uiState: [String: Bool] { get }   // Default: [:]
}
```

**TrackableAction:**
```swift
public protocol TrackableAction: Sendable {
    var id: String { get }
    var label: String? { get }            // Default: nil
}
```

## Forwarding to a Crash Reporter

Keep the reporting SDK in the consuming app and forward events through its small app-owned adapter:

```swift
class CrashReporterForwarder: SessionRecorderDelegate {
    func sessionRecorder(_ recorder: SessionRecorder, didRecord event: ReplayEvent) {
        CrashReportingProvider.shared.log(event.formatted())
    }
}

// Set up in app initialization
SessionRecorder.shared.delegate = CrashReporterForwarder()
```

## Export and Replay

### JSONL Format

The primary export format is JSONL (JSON Lines), where each line is a complete JSON object:

```swift
let jsonl = SessionRecorder.shared.exportJSONL()
// Each line is a JSON-encoded ReplayEvent
```

### Human-Readable Format

For debugging and logs:

```swift
let log = SessionRecorder.shared.exportReadable()
// Produces formatted text output
```

### Parsing JSONL

```swift
let events = SessionRecorder.parseJSONL(jsonlString)
```

## Architecture

```
SessionReplayKit/
├── Core/
│   ├── EventType.swift         - Event type enum
│   ├── ReplayEvent.swift       - Main event structure
│   ├── ScreenSnapshot.swift    - Screen state capture
│   ├── ActionInfo.swift        - User action details
│   ├── ResultInfo.swift        - Operation results
│   └── GestureType.swift       - Gesture types
├── Protocols/
│   ├── TrackableScreen.swift   - Screen tracking protocol
│   └── TrackableAction.swift   - Action tracking protocol
├── Recording/
│   └── SessionRecorder.swift   - Main recorder singleton
├── SwiftUI/
│   └── SessionTracking.swift   - View modifiers and components
└── Export/
    └── JSONLExporter.swift     - Export functionality
```

## Best Practices

1. **Use type-safe enums** for screens and actions when possible
2. **Avoid sensitive data** in displayData - it's meant for debugging context
3. **Set appropriate buffer size** based on your app's memory constraints
4. **Forward selected events** through the app's crash reporting adapter when appropriate
5. **Call lifecycle events** in your app's lifecycle handlers
6. **Use `trackOperation`** for async network calls to automatically capture timing

## Thread Safety

`SessionRecorder` is marked `@MainActor` and should be accessed from the main thread. The SwiftUI modifiers handle this automatically.

## License

Apache License 2.0, the same as the repository. See [LICENSE](../LICENSE) and [NOTICE](../NOTICE) in the repository root.

# SessionReplayKit Development Guide

Cross-platform Swift package for session replay and user action tracking.

## Package Overview

This is a **platform-agnostic** Swift Package that provides session recording capabilities without any AppKit/UIKit dependencies. The consuming app is responsible for platform-specific integrations (lifecycle events, clipboard, etc.).

## Architecture

```
Sources/SessionReplayKit/
├── Core/               - Value types (immutable, Sendable)
├── Protocols/          - TrackableScreen, TrackableAction
├── Recording/          - SessionRecorder singleton
├── SwiftUI/            - View modifiers (.trackScreen, .trackTap)
└── Export/             - JSONL and readable export
```

## Key Design Principles

### 1. Platform Agnostic
- **DO NOT** add `import AppKit`, `import UIKit`, or any platform-specific imports
- Lifecycle events (foreground/background) must be triggered by the consuming app
- Clipboard operations happen in the consuming app, not here

### 2. Thread Safety
- `SessionRecorder` is `@MainActor` - all mutations happen on main thread
- All core types are `Sendable`
- SwiftUI modifiers use `Task { @MainActor in ... }` for safe access

### 3. Type Safety
- Prefer protocol-based APIs (`TrackableScreen`, `TrackableAction`) over stringly-typed ones
- String-based APIs exist for migration and simple cases
- `String` conforms to `TrackableScreen` for backwards compatibility

### 4. Memory Bounded
- Ring buffer implementation with configurable `maxEvents`
- Events are dropped from the front when limit is exceeded
- Default limit is 1000 events

## Code Style

### Swift 6 Concurrency
```swift
// Good - explicit @MainActor
@MainActor
public final class SessionRecorder { ... }

// Good - Task wrapper for async main actor access
Task { @MainActor in
    SessionRecorder.shared.updateScreen(screen)
}

// Bad - implicit main thread assumption
DispatchQueue.main.async { ... }
```

### Protocol Conformance
```swift
// Good - Sendable conformance for thread safety
public protocol TrackableScreen: Sendable {
    var name: String { get }
    var route: [String] { get }
    var displayData: [String: String] { get }
    var uiState: [String: Bool] { get }
}

// Good - Default implementations for optional properties
public extension TrackableScreen {
    var route: [String] { [name] }
    var displayData: [String: String] { [:] }
    var uiState: [String: Bool] { [:] }
}
```

### SwiftUI Modifiers
```swift
// Good - generic constraint for type-safe tracking
func trackScreen<S: TrackableScreen>(_ screen: S) -> some View {
    modifier(TypedScreenTrackingModifier(screen: screen))
}

// Good - string-based overload for migration
func trackScreen(_ name: String, route: [String] = []) -> some View {
    modifier(ScreenTrackingModifier(screenName: name, route: route))
}
```

## Adding New Features

### New Event Type
1. Add case to `EventType` enum in `Core/EventType.swift`
2. Add convenience method to `SessionRecorder` if needed
3. Update `ReplayEvent.formatted()` for readable export
4. Add tests

### New SwiftUI Component
1. Add to `SwiftUI/SessionTracking.swift`
2. Follow existing patterns for `@MainActor` access
3. Provide both type-safe and string-based variants if applicable

### New Protocol
1. Add to `Protocols/` directory
2. Include default implementations for optional properties
3. Add `Sendable` conformance
4. Add conversion method to core types (e.g., `toSnapshot()`)

## Testing

### Unit Tests
```bash
swift test
# Or in Xcode: Cmd+U
```

### Test Structure
- Tests are in `Tests/SessionReplayKitTests/`
- Test both type-safe and string-based APIs
- Test ring buffer behavior (overflow)
- Test sanitization of sensitive fields

## Common Tasks

### Building
```bash
swift build
```

### Running Tests
```bash
swift test
```

### Checking for Sendable Violations
```bash
swift build -Xswiftc -strict-concurrency=complete
```

## Integration Notes

### For Consuming Apps

Apps using this package should:

1. **Define app-specific enums** for `TrackableScreen` and `TrackableAction`
2. **Set up lifecycle observers** using platform APIs (NSApplication/UIApplication)
3. **Configure delegate** for an optional crash reporting service
4. **Handle clipboard** for copy-to-clipboard functionality

### Example App Integration
```swift
// In your App file or AppDelegate
func setupSessionRecording() {
    // Configure buffer size
    SessionRecorder.shared.maxEvents = 2000

    // Set up crash reporting forwarding
    SessionRecorder.shared.delegate = CrashReporterForwarder()

    // Set up lifecycle observers (platform-specific)
    setupLifecycleTracking()
}
```

## Versioning

Follow semantic versioning:
- **Major**: Breaking API changes
- **Minor**: New features, backwards compatible
- **Patch**: Bug fixes

## Dependencies

**None** - This package has zero external dependencies by design.

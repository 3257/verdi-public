import SwiftUI

// MARK: - Screen Tracking View Modifier

/// View modifier that automatically tracks screen views in SessionRecorder
public struct ScreenTrackingModifier: ViewModifier {
    let screenName: String
    let route: [String]
    let data: [String: String]
    let uiState: [String: Bool]

    public func body(content: Content) -> some View {
        content
            .onAppear {
                Task {
                    await SessionRecorder.shared.updateScreen(
                        ScreenSnapshot(
                            name: screenName,
                            route: route,
                            displayData: data,
                            uiState: uiState
                        )
                    )
                }
            }
    }
}

/// View modifier that tracks screens using a TrackableScreen type
public struct TypedScreenTrackingModifier<S: TrackableScreen>: ViewModifier {
    let screen: S

    public func body(content: Content) -> some View {
        content
            .onAppear {
                Task {
                    await SessionRecorder.shared.updateScreen(screen)
                }
            }
    }
}

// MARK: - View Extension

public extension View {
    /// Track this view as a screen in the session recorder (string-based)
    /// - Parameters:
    ///   - name: Screen identifier (e.g., "IssueDetail", "Dashboard")
    ///   - route: Navigation stack leading to this screen
    ///   - data: Key data displayed (avoid sensitive info)
    ///   - uiState: UI state flags
    func trackScreen(
        _ name: String,
        route: [String] = [],
        data: [String: String] = [:],
        uiState: [String: Bool] = [:]
    ) -> some View {
        modifier(ScreenTrackingModifier(
            screenName: name,
            route: route,
            data: data,
            uiState: uiState
        ))
    }

    /// Track this view as a screen using a type-safe TrackableScreen
    /// - Parameter screen: The screen to track
    func trackScreen<S: TrackableScreen>(_ screen: S) -> some View {
        modifier(TypedScreenTrackingModifier(screen: screen))
    }
}

// MARK: - Button Tracking Extension

public extension View {
    /// Wrap a button action to automatically track taps (string-based)
    func trackTap(
        id: String,
        label: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        self.simultaneousGesture(
            TapGesture().onEnded { _ in
                Task {
                    await SessionRecorder.shared.recordTap(targetId: id, label: label)
                }
                action()
            }
        )
    }

    /// Wrap a button action to automatically track taps using a TrackableAction
    func trackTap<A: TrackableAction>(
        _ action: A,
        perform: @escaping () -> Void
    ) -> some View {
        self.simultaneousGesture(
            TapGesture().onEnded { _ in
                Task {
                    await SessionRecorder.shared.recordTap(action)
                }
                perform()
            }
        )
    }
}

// MARK: - TrackedButton

/// A button that automatically records taps to the session recorder
public struct TrackedButton<Label: View>: View {
    let id: String
    let trackingLabel: String?
    let action: () -> Void
    let label: () -> Label

    public init(
        id: String,
        trackingLabel: String? = nil,
        action: @escaping () -> Void,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.id = id
        self.trackingLabel = trackingLabel
        self.action = action
        self.label = label
    }

    public var body: some View {
        Button(action: {
            Task {
                await SessionRecorder.shared.recordTap(targetId: id, label: trackingLabel)
            }
            action()
        }, label: label)
    }
}

public extension TrackedButton where Label == Text {
    init(_ title: String, id: String, action: @escaping () -> Void) {
        self.id = id
        self.trackingLabel = title
        self.action = action
        self.label = { Text(title) }
    }
}

// MARK: - Type-Safe TrackedButton

/// A button that automatically records taps using a TrackableAction
public struct TypedTrackedButton<A: TrackableAction, Label: View>: View {
    let trackingAction: A
    let action: () -> Void
    let label: () -> Label

    public init(
        _ trackingAction: A,
        action: @escaping () -> Void,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.trackingAction = trackingAction
        self.action = action
        self.label = label
    }

    public var body: some View {
        Button(action: {
            Task {
                await SessionRecorder.shared.recordTap(trackingAction)
            }
            action()
        }, label: label)
    }
}

// MARK: - Async Operation Tracking

/// Helper to track async operations with timing
public func trackOperation<T>(
    service: String,
    operation: String,
    params: [String: String] = [:],
    execute: () async throws -> T
) async throws -> T {
    await SessionRecorder.shared.recordNetworkStart(service: service, operation: operation, params: params)

    let startTime = Date()

    do {
        let result = try await execute()
        let duration = Date().timeIntervalSince(startTime)

        await SessionRecorder.shared.recordNetworkResult(
            service: service,
            operation: operation,
            success: true,
            summary: "Completed",
            duration: duration
        )

        return result
    } catch {
        let duration = Date().timeIntervalSince(startTime)

        await SessionRecorder.shared.recordNetworkResult(
            service: service,
            operation: operation,
            success: false,
            summary: "Failed",
            duration: duration,
            errorMessage: error.localizedDescription
        )

        throw error
    }
}

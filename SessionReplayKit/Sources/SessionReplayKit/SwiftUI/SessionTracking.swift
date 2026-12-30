import SwiftUI

// MARK: - Screen Tracking View Modifier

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
    /// Track this view as a screen using a type-safe TrackableScreen
    /// - Parameter screen: The screen to track
    func trackScreen<S: TrackableScreen>(_ screen: S) -> some View {
        modifier(TypedScreenTrackingModifier(screen: screen))
    }
}

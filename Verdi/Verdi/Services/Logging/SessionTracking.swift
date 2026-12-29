import SwiftUI
import SessionReplayKit

// NOTE: View extensions (trackScreen, trackTap, TrackedButton, trackOperation) are now provided
// by SessionReplayKit package. This file only contains app-specific tracking utilities.

// The package's SessionReplayKit provides:
// - trackScreen(_:route:data:uiState:) - String-based screen tracking
// - trackScreen<S: TrackableScreen>(_:) - Type-safe screen tracking
// - trackTap(id:label:action:) - String-based tap tracking
// - trackTap<A: TrackableAction>(_:perform:) - Type-safe tap tracking
// - TrackedButton - String-based tracked button
// - TypedTrackedButton - Type-safe tracked button
// - trackOperation(service:operation:params:execute:) - Async operation tracking

// App-specific extensions can be added below if needed.

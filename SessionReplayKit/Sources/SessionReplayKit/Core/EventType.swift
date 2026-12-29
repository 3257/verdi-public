import Foundation

/// All trackable event types for session replay
public enum EventType: String, Codable, CaseIterable, Sendable {
    // Lifecycle
    case appLaunch
    case appBackground
    case appForeground
    case appTerminate

    // Navigation
    case screenView
    case screenDismiss
    case tabSwitch
    case sheetPresent
    case sheetDismiss
    case navigationPush
    case navigationPop

    // User Actions
    case tap
    case doubleTap
    case longPress
    case swipe
    case scroll
    case textInput
    case toggle
    case selection

    // Network Operations
    case networkStart
    case networkSuccess
    case networkFailure

    // AI Operations
    case aiStart
    case aiComplete
    case aiFailure

    // Data Operations
    case dataLoad
    case dataSave
    case dataError
    case cacheHit
    case cacheMiss

    // Auth
    case authStart
    case authSuccess
    case authFailure

    // Errors
    case errorNonFatal
    case errorFatal
}

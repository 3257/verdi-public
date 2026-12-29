import Foundation

/// Types of user gestures that can be tracked
public enum GestureType: String, Codable, Sendable {
    case tap
    case doubleTap
    case longPress
    case swipe
    case drag
    case pinch
}

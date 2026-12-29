import Foundation
import UserNotifications

@MainActor
protocol QueryReminderScheduling: AnyObject {
    func scheduleQueryReminder(for query: SavedQuery) async throws
    func cancelQueryReminder(for queryId: UUID)
}

/// Abstraction over notification operations so fixture mode can intercept them.
@MainActor
protocol NotificationManagerProtocol: QueryReminderScheduling {
    func requestAuthorization() async -> Bool
    func checkAuthorizationStatus() async -> UNAuthorizationStatus
    func sendTestQueryReminder(for query: SavedQuery) async throws
    func sendPRReviewStartedNotification(prNumber: String, prTitle: String)
    func sendPRReviewCompletedNotification(prNumber: String, prTitle: String, repoPath: String?)
    func sendPRReviewFailedNotification(prNumber: String, error: String)
    func sendNeedsReviewNotification(prNumber: String, prTitle: String, repoPath: String, prURL: URL, title: String?, body: String)
    func sendWatcherSummaryNotification(title: String, body: String)
    func cancelAllNotifications()
    var pendingNotificationAction: String? { get }
    func consumePendingAction() -> String?
    
    // Query reminder identification
    func isQueryReminder(_ identifier: String) -> Bool
    func queryId(from identifier: String) -> UUID?
    
    // Watcher notification identification
    func isWatcherSummaryNotification(_ identifier: String) -> Bool
    
    // Needs review notification identification
    func isNeedsReviewNotification(_ identifier: String) -> Bool
    
    // PR review completed notification identification
    func isPRReviewCompletedNotification(_ identifier: String) -> Bool
    func prReviewInfo(from userInfo: [AnyHashable: Any]) -> (prNumber: String, repoPath: String)?
}

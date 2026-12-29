import Foundation
import UserNotifications

/// DEBUG-only: Records all notification calls, never posts to the system.
/// Simulates notification taps via the `notificationTapped` notification.
@MainActor
final class FakeNotificationManager: NSObject, NotificationManagerProtocol {
    /// All recorded calls, in order. Read by tests.
    private(set) var recordedCalls: [NotificationCall] = []
    var authorizationStatus: UNAuthorizationStatus = .authorized
    var authorizationGranted = true

    enum NotificationCall: Equatable {
        case requestAuthorization
        case scheduledReminder(queryName: String)
        case cancelledReminder(queryId: UUID)
        case testReminder(queryName: String)
        case reviewStarted(prNumber: String, prTitle: String)
        case reviewCompleted(prNumber: String, prTitle: String, repoPath: String?)
        case reviewFailed(prNumber: String, error: String)
        case needsReview(prNumber: String, prTitle: String, repoPath: String, title: String?, body: String)
        case watcherSummary(title: String, body: String)
    }

    @MainActor
    private(set) var pendingNotificationAction: String?

    func requestAuthorization() async -> Bool {
        recordedCalls.append(.requestAuthorization)
        return authorizationGranted
    }

    func checkAuthorizationStatus() async -> UNAuthorizationStatus {
        authorizationStatus
    }

    func scheduleQueryReminder(for query: SavedQuery) async throws {
        recordedCalls.append(.scheduledReminder(queryName: query.name))
    }

    func cancelQueryReminder(for queryId: UUID) {
        recordedCalls.append(.cancelledReminder(queryId: queryId))
    }

    func sendTestQueryReminder(for query: SavedQuery) async throws {
        recordedCalls.append(.testReminder(queryName: query.name))
    }

    func sendPRReviewStartedNotification(prNumber: String, prTitle: String) {
        recordedCalls.append(.reviewStarted(prNumber: prNumber, prTitle: prTitle))
    }

    func sendPRReviewCompletedNotification(prNumber: String, prTitle: String, repoPath: String?) {
        recordedCalls.append(.reviewCompleted(prNumber: prNumber, prTitle: prTitle, repoPath: repoPath))
    }

    func sendPRReviewFailedNotification(prNumber: String, error: String) {
        recordedCalls.append(.reviewFailed(prNumber: prNumber, error: error))
    }

    func sendNeedsReviewNotification(prNumber: String, prTitle: String, repoPath: String, prURL: URL, title: String?, body: String) {
        recordedCalls.append(.needsReview(prNumber: prNumber, prTitle: prTitle, repoPath: repoPath, title: title, body: body))
    }

    func sendWatcherSummaryNotification(title: String, body: String) {
        recordedCalls.append(.watcherSummary(title: title, body: body))
    }

    func cancelAllNotifications() {
        // No-op in fixture mode
    }

    @MainActor
    func consumePendingAction() -> String? {
        let action = pendingNotificationAction
        pendingNotificationAction = nil
        return action
    }

    /// Test helper: simulate a user tapping a delivered notification.
    @MainActor
    func simulateNotificationTap(identifier: String, userInfo: [String: String]) {
        pendingNotificationAction = identifier
        NotificationCenter.default.post(
            name: .notificationTapped,
            object: nil,
            userInfo: userInfo
        )
    }

    // MARK: - Protocol requirements for notification identification

    func isQueryReminder(_ identifier: String) -> Bool {
        identifier.hasPrefix("query-reminder-") || identifier.hasPrefix("test-query-reminder-")
    }

    func queryId(from identifier: String) -> UUID? {
        guard isQueryReminder(identifier) else { return nil }
        let uuidString = identifier
            .replacingOccurrences(of: "test-query-reminder-", with: "")
            .replacingOccurrences(of: "query-reminder-", with: "")
        return UUID(uuidString: uuidString)
    }

    func isWatcherSummaryNotification(_ identifier: String) -> Bool {
        identifier.hasPrefix("watcher-summary-")
    }

    func isNeedsReviewNotification(_ identifier: String) -> Bool {
        identifier.hasPrefix("needs-review-")
    }

    func isPRReviewCompletedNotification(_ identifier: String) -> Bool {
        identifier.hasPrefix("pr-review-completed-")
    }

    func prReviewInfo(from userInfo: [AnyHashable: Any]) -> (prNumber: String, repoPath: String)? {
        guard let prNumber = userInfo["prNumber"] as? String,
              let repoPath = userInfo["repoPath"] as? String,
              !repoPath.isEmpty else {
            return nil
        }
        return (prNumber, repoPath)
    }
}

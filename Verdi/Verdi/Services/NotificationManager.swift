import Foundation
import UserNotifications

/// Manages local notifications for scheduled reminders
/// `@unchecked`: the only mutable state is main-actor isolated and UNUserNotificationCenter is thread-safe
final class NotificationManager: NSObject, @unchecked Sendable {
    static let shared = NotificationManager(notificationCenter: SystemNotificationCenterClient())

    private let notificationCenter: any NotificationCenterClient

    /// Pending action from notification tap (for cold launch handling)
    @MainActor
    private(set) var pendingNotificationAction: String?

    init(notificationCenter: any NotificationCenterClient) {
        self.notificationCenter = notificationCenter
        super.init()
        notificationCenter.setDelegate(self)
    }

    /// Check and clear any pending notification action
    @MainActor
    func consumePendingAction() -> String? {
        let action = pendingNotificationAction
        pendingNotificationAction = nil
        return action
    }

    // MARK: - Authorization

    /// Request notification permissions
    func requestAuthorization() async -> Bool {
        do {
            return try await notificationCenter.requestAuthorization()
        } catch {
            Task { @MainActor in
                Logger.error("NotificationManager", "Authorization error", error: error)
            }
            return false
        }
    }

    /// Check current authorization status
    func checkAuthorizationStatus() async -> UNAuthorizationStatus {
        await notificationCenter.authorizationStatus()
    }

    // MARK: - Saved Query Reminders

    /// Schedule a reminder notification for a saved query
    /// - Parameters:
    ///   - query: The saved query to schedule a reminder for
    func scheduleQueryReminder(for query: SavedQuery) async throws {
        guard query.reminderEnabled,
              let reminderTime = query.reminderTime else {
            return
        }

        let content = UNMutableNotificationContent()
        content.title = query.name
        content.body = "Time to check your \(query.sourceTypeName) query"
        content.sound = .default
        content.userInfo = ["queryId": query.id.uuidString]

        let calendar = Calendar.current
        var dateComponents = DateComponents()
        dateComponents.hour = calendar.component(.hour, from: reminderTime)
        dateComponents.minute = calendar.component(.minute, from: reminderTime)

        // If weekday is set, schedule weekly; otherwise daily
        if let weekday = query.reminderWeekday {
            dateComponents.weekday = weekday
        }

        let trigger = UNCalendarNotificationTrigger(dateMatching: dateComponents, repeats: true)

        let request = UNNotificationRequest(
            identifier: queryNotificationId(for: query.id),
            content: content,
            trigger: trigger
        )

        try await notificationCenter.add(request)
    }

    /// Cancel reminder notification for a saved query
    func cancelQueryReminder(for queryId: UUID) {
        let identifier = queryNotificationId(for: queryId)
        notificationCenter.removePendingNotificationRequests(withIdentifiers: [identifier])
    }

    /// Check if a query reminder is scheduled
    func isQueryReminderScheduled(for queryId: UUID) async -> Bool {
        let pending = await getPendingNotifications()
        let identifier = queryNotificationId(for: queryId)
        return pending.contains { $0.identifier == identifier }
    }

    /// Generate notification identifier for a query
    private func queryNotificationId(for queryId: UUID) -> String {
        "query-reminder-\(queryId.uuidString)"
    }

    /// Check if an identifier is a query reminder (including test notifications)
    func isQueryReminder(_ identifier: String) -> Bool {
        identifier.hasPrefix("query-reminder-") || identifier.hasPrefix("test-query-reminder-")
    }

    /// Extract query ID from a query reminder notification identifier
    func queryId(from identifier: String) -> UUID? {
        guard isQueryReminder(identifier) else { return nil }
        // Handle both regular and test notification identifiers
        let uuidString = identifier
            .replacingOccurrences(of: "test-query-reminder-", with: "")
            .replacingOccurrences(of: "query-reminder-", with: "")
        return UUID(uuidString: uuidString)
    }

    // MARK: - General Notifications

    /// Cancel all scheduled notifications
    func cancelAllNotifications() {
        notificationCenter.removeAllPendingNotificationRequests()
    }

    /// Get all pending notification requests
    func getPendingNotifications() async -> [UNNotificationRequest] {
        await notificationCenter.pendingNotificationRequests()
    }

    // MARK: - Test Notifications

    /// Send an immediate test notification for a saved query
    func sendTestQueryReminder(for query: SavedQuery) async throws {
        let content = UNMutableNotificationContent()
        content.title = query.name
        content.body = "Time to check your \(query.sourceTypeName) query"
        content.sound = .default
        content.userInfo = ["queryId": query.id.uuidString]

        // Trigger in 1 second
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)

        let request = UNNotificationRequest(
            identifier: "test-\(queryNotificationId(for: query.id))",
            content: content,
            trigger: trigger
        )

        try await notificationCenter.add(request)
    }

    // MARK: - PR Review Notifications

    /// Send notification that a PR review has started
    func sendPRReviewStartedNotification(prNumber: String, prTitle: String) {
        let content = UNMutableNotificationContent()
        content.title = "PR Review Started"
        content.body = "Reviewing PR #\(prNumber): \(prTitle)"
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "pr-review-started-\(prNumber)-\(UUID().uuidString)",
            content: content,
            trigger: nil  // Deliver immediately
        )

        notificationCenter.add(request) { error in
            if let error = error {
                Task { @MainActor in
                    Logger.error("NotificationManager", "Failed to send PR review started notification", error: error)
                }
            }
        }
    }

    /// Send notification that a PR review has completed
    func sendPRReviewCompletedNotification(prNumber: String, prTitle: String, repoPath: String? = nil) {
        let content = UNMutableNotificationContent()
        content.title = "PR Review Complete"
        content.body = "Review ready for PR #\(prNumber): \(prTitle)"
        content.sound = .default
        content.userInfo = [
            "prNumber": prNumber,
            "prTitle": prTitle,
            "repoPath": repoPath ?? ""
        ]

        // Create a safe identifier from repoPath (replace / with -)
        let repoId = repoPath?.replacing("/", with: "-") ?? "unknown"
        let request = UNNotificationRequest(
            identifier: "pr-review-completed-\(prNumber)-\(repoId)",
            content: content,
            trigger: nil  // Deliver immediately
        )

        notificationCenter.add(request) { error in
            if let error = error {
                Task { @MainActor in
                    Logger.error("NotificationManager", "Failed to send PR review completed notification", error: error)
                }
            }
        }
    }

    /// A PR needs the person's review: sent by the watcher, with the PR link for the tap handler
    func sendNeedsReviewNotification(prNumber: String, prTitle: String, repoPath: String, prURL: URL, title: String? = nil, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title ?? "PR #\(prNumber) needs you"
        content.subtitle = prTitle
        content.body = body
        content.sound = .default
        content.userInfo = ["prNumber": prNumber, "prTitle": prTitle, "repoPath": repoPath, "prURL": prURL.absoluteString]
        let repoId = repoPath.replacing("/", with: "-")
        let request = UNNotificationRequest(identifier: "needs-review-\(prNumber)-\(repoId)-\(Int(Date().timeIntervalSince1970))", content: content, trigger: nil)
        notificationCenter.add(request) { error in
            if let error {
                Task { @MainActor in
                    Logger.error("NotificationManager", "Failed to send needs-review notification", error: error)
                }
            }
        }
    }

    /// One notification for a whole watcher check; tapping opens the Activity list
    func sendWatcherSummaryNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["open": "activity"]
        let request = UNNotificationRequest(identifier: "watcher-summary-\(Int(Date().timeIntervalSince1970))", content: content, trigger: nil)
        notificationCenter.add(request) { error in
            if let error {
                Task { @MainActor in
                    Logger.error("NotificationManager", "Failed to send watcher summary", error: error)
                }
            }
        }
    }

    func isWatcherSummaryNotification(_ identifier: String) -> Bool {
        identifier.hasPrefix("watcher-summary-")
    }

    func isNeedsReviewNotification(_ identifier: String) -> Bool {
        identifier.hasPrefix("needs-review-")
    }

    /// Check if an identifier is a PR review completed notification
    func isPRReviewCompletedNotification(_ identifier: String) -> Bool {
        identifier.hasPrefix("pr-review-completed-")
    }

    /// Extract PR info from a PR review completed notification
    func prReviewInfo(from userInfo: [AnyHashable: Any]) -> (prNumber: String, repoPath: String)? {
        guard let prNumber = userInfo["prNumber"] as? String,
              let repoPath = userInfo["repoPath"] as? String,
              !repoPath.isEmpty else {
            return nil
        }
        return (prNumber, repoPath)
    }

    /// Send notification that a PR review has failed
    func sendPRReviewFailedNotification(prNumber: String, error: String) {
        let content = UNMutableNotificationContent()
        content.title = "PR Review Failed"
        content.body = "Failed to review PR #\(prNumber): \(error)"
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "pr-review-failed-\(prNumber)-\(UUID().uuidString)",
            content: content,
            trigger: nil  // Deliver immediately
        )

        notificationCenter.add(request) { error in
            if let error = error {
                Task { @MainActor in
                    Logger.error("NotificationManager", "Failed to send PR review failed notification", error: error)
                }
            }
        }
    }
}

// MARK: - UNUserNotificationCenterDelegate

extension NotificationManager: UNUserNotificationCenterDelegate {
    /// Handle notification when app is in foreground
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        // Show notification even when app is in foreground
        return [.banner, .sound]
    }

    /// Handle notification tap/action
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let identifier = response.notification.request.identifier
        // Flatten to strings here: [AnyHashable: Any] cannot cross to the main actor
        var stringInfo: [String: String] = ["identifier": identifier]
        for (key, value) in response.notification.request.content.userInfo {
            guard let stringKey = key as? String else { continue }
            stringInfo[stringKey] = (value as? String) ?? (value as? NSNumber)?.stringValue ?? String(describing: value)
        }

        // Store as pending action (for cold launch)
        // and post notification (for warm launch)
        await MainActor.run {
            // Store for cold launch case where ContentView isn't ready yet
            self.pendingNotificationAction = identifier

            // Build userInfo with identifier and any notification-specific data
            let userInfo: [String: Any] = stringInfo

            // Also post for warm launch case
            NotificationCenter.default.post(
                name: .notificationTapped,
                object: nil,
                userInfo: userInfo
            )
        }
    }
}

// MARK: - Protocol Conformance (fixture runtime)

extension NotificationManager: NotificationManagerProtocol {}

// MARK: - Notification Names

extension Notification.Name {
    static let notificationTapped = Notification.Name("notificationTapped")
}

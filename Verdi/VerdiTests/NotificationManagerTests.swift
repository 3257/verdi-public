import Foundation
import Testing
import UserNotifications
@testable import Verdi

@Suite(.serialized)
struct NotificationManagerTests {
    @Test("Production notification requests are inspectable without OS authorization")
    func productionRequestConstruction() async throws {
        let center = CapturingNotificationCenter()
        let manager = NotificationManager(notificationCenter: center)
        let queryID = UUID()
        let daily = SavedQuery.github(SavedGitHubQuery(
            id: queryID,
            name: "Daily fixture",
            reminderEnabled: true,
            reminderTime: Date(timeIntervalSince1970: 1_700_000_000)
        ))
        let weekly = SavedQuery.github(SavedGitHubQuery(
            name: "Weekly fixture",
            reminderEnabled: true,
            reminderTime: Date(timeIntervalSince1970: 1_700_000_000),
            reminderWeekday: 6
        ))

        try await manager.scheduleQueryReminder(for: daily)
        try await manager.scheduleQueryReminder(for: weekly)
        try await manager.sendTestQueryReminder(for: daily)
        manager.sendPRReviewStartedNotification(prNumber: "41", prTitle: "Started")
        manager.sendPRReviewCompletedNotification(prNumber: "42", prTitle: "Completed", repoPath: "owner/repo")
        manager.sendNeedsReviewNotification(
            prNumber: "43", prTitle: "Needs review", repoPath: "owner/repo",
            prURL: URL(string: "https://example.test/pull/43")!, title: nil, body: "Needs you"
        )
        manager.sendWatcherSummaryNotification(title: "Watcher", body: "One update")
        manager.sendPRReviewFailedNotification(prNumber: "44", error: "Fixture failure")

        let requests = center.requests
        #expect(requests.count == 8)
        let dailyRequest = try #require(requests.first { $0.identifier == "query-reminder-\(queryID.uuidString)" })
        let dailyTrigger = try #require(dailyRequest.trigger as? UNCalendarNotificationTrigger)
        #expect(dailyTrigger.repeats)
        #expect(dailyTrigger.dateComponents.weekday == nil)
        #expect(dailyRequest.content.userInfo["queryId"] as? String == queryID.uuidString)

        let weeklyRequest = try #require(requests.first { $0.identifier == "query-reminder-\(weekly.id.uuidString)" })
        let weeklyTrigger = try #require(weeklyRequest.trigger as? UNCalendarNotificationTrigger)
        #expect(weeklyTrigger.dateComponents.weekday == 6)
        let testReminder = try #require(requests.first { $0.identifier == "test-query-reminder-\(queryID.uuidString)" })
        #expect(testReminder.content.userInfo["queryId"] as? String == queryID.uuidString)
        let started = try #require(requests.first { $0.identifier.hasPrefix("pr-review-started-41-") })
        #expect(started.content.body == "Reviewing PR #41: Started")

        let completed = try #require(requests.first { $0.identifier.hasPrefix("pr-review-completed-42-") })
        #expect(completed.content.userInfo["prTitle"] as? String == "Completed")
        #expect(completed.content.userInfo["repoPath"] as? String == "owner/repo")
        let needsReview = try #require(requests.first { $0.identifier.hasPrefix("needs-review-43-") })
        #expect(needsReview.content.userInfo["prURL"] as? String == "https://example.test/pull/43")
        let summary = try #require(requests.first { $0.identifier.hasPrefix("watcher-summary-") })
        #expect(summary.content.userInfo["open"] as? String == "activity")
        let failed = try #require(requests.first { $0.identifier.hasPrefix("pr-review-failed-44-") })
        #expect(failed.content.body == "Failed to review PR #44: Fixture failure")
        #expect(center.authorizationStatusValue == .authorized)
        #expect(await manager.requestAuthorization())
        #expect(await manager.isQueryReminderScheduled(for: queryID))
        manager.cancelQueryReminder(for: queryID)
        #expect(center.removedIdentifiers == ["query-reminder-\(queryID.uuidString)"])
        #expect(await manager.isQueryReminderScheduled(for: queryID) == false)
    }

    @Test("Authorization denial is surfaced and bulk cancellation reaches the injected client")
    func authorizationDenialAndBulkCancellation() async {
        let center = CapturingNotificationCenter(authorizationGranted: false, authorizationStatus: .denied)
        let manager = NotificationManager(notificationCenter: center)

        #expect(await manager.requestAuthorization() == false)
        #expect(await manager.checkAuthorizationStatus() == .denied)
        manager.cancelAllNotifications()
        #expect(center.removeAllCount == 1)
    }

    private final class CapturingNotificationCenter: NotificationCenterClient, @unchecked Sendable {
        private let lock = NSLock()
        private var storedRequests: [UNNotificationRequest] = []
        private var storedRemovedIdentifiers: [String] = []
        private var storedRemoveAllCount = 0
        let authorizationGranted: Bool
        let authorizationStatusValue: UNAuthorizationStatus

        init(authorizationGranted: Bool = true, authorizationStatus: UNAuthorizationStatus = .authorized) {
            self.authorizationGranted = authorizationGranted
            self.authorizationStatusValue = authorizationStatus
        }

        var requests: [UNNotificationRequest] {
            lock.withLock { storedRequests }
        }
        var removedIdentifiers: [String] {
            lock.withLock { storedRemovedIdentifiers }
        }
        var removeAllCount: Int {
            lock.withLock { storedRemoveAllCount }
        }

        func setDelegate(_ delegate: UNUserNotificationCenterDelegate?) {}
        func requestAuthorization() async throws -> Bool { authorizationGranted }
        func authorizationStatus() async -> UNAuthorizationStatus { authorizationStatusValue }

        func add(_ request: UNNotificationRequest) async throws {
            lock.withLock { storedRequests.append(request) }
        }

        func add(_ request: UNNotificationRequest, completion: @escaping @Sendable (Error?) -> Void) {
            lock.withLock { storedRequests.append(request) }
            completion(nil)
        }

        func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
            lock.withLock {
                storedRemovedIdentifiers.append(contentsOf: identifiers)
                storedRequests.removeAll { identifiers.contains($0.identifier) }
            }
        }

        func removeAllPendingNotificationRequests() {
            lock.withLock {
                storedRemoveAllCount += 1
                storedRequests.removeAll()
            }
        }

        func pendingNotificationRequests() async -> [UNNotificationRequest] { requests }
    }
}

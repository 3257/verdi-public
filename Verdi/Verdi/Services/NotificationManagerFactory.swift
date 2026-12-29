import Foundation

@MainActor
enum NotificationManagerFactory {
#if FIXTURE_RUNTIME
    private static let fixtureManager = FakeNotificationManager()
#endif

    static func makeShared() -> NotificationManagerProtocol {
#if FIXTURE_RUNTIME
        // Fixture binary only (compiled out of production).
        if FixtureContext.shared?.isActive == true {
            return fixtureManager
        }
#endif
        return NotificationManager.shared
    }
}

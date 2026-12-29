import Foundation
import Testing
@testable import Verdi

/// The menu bar item and the Dock badge are the watcher's only voice while the window is closed,
/// so the two pure functions behind them are pinned here.
@Suite("Watcher Menu Tests")
struct WatcherMenuTests {

    private static let nextCheck = Date(timeIntervalSince1970: 1_726_660_800)
    private static var nextCheckTime: String {
        nextCheck.formatted(date: .omitted, time: .shortened)
    }

    @Test("An idle watcher names its next check")
    func idle() {
        let text = WatcherMenuSummary.text(queued: 0, isPaused: false, isChecking: false, nextCheck: Self.nextCheck)
        #expect(text == "Nothing queued · next check \(Self.nextCheckTime)")
    }

    @Test("A paused watcher says only that")
    func paused() {
        let text = WatcherMenuSummary.text(queued: 4, isPaused: true, isChecking: true, nextCheck: Self.nextCheck)
        #expect(text == "Paused")
    }

    @Test("A check in flight replaces the next check")
    func checking() {
        let text = WatcherMenuSummary.text(queued: 2, isPaused: false, isChecking: true, nextCheck: Self.nextCheck)
        #expect(text == "2 queued · checking now")
    }

    @Test("A queue is counted")
    func queued() {
        let text = WatcherMenuSummary.text(queued: 3, isPaused: false, isChecking: false, nextCheck: Self.nextCheck)
        #expect(text == "3 queued · next check \(Self.nextCheckTime)")
    }

    @Test("A stopped watcher has no next check to name")
    func withoutNextCheck() {
        let text = WatcherMenuSummary.text(queued: 1, isPaused: false, isChecking: false, nextCheck: nil)
        #expect(text == "1 queued")
    }

    @Test("The Dock badge counts the queue and disappears when it empties")
    func dockBadge() {
        #expect(DockBadge.label(for: 0) == nil)
        #expect(DockBadge.label(for: 1) == "1")
        #expect(DockBadge.label(for: 12) == "12")
    }

    @Test("Settings search finds the two switches that hide the watcher")
    func settingsSearchFindsTheToggles() {
        #expect(SettingsPane.watch.matches(search: "menu bar"))
        #expect(SettingsPane.watch.matches(search: "dock badge"))
    }
}

// MARK: - New Activity Count

@Suite("Sidebar new-activity count")
@MainActor
struct NewActivityCountCacheTests {
    @Test("The count is rebuilt only when the journal or the last visit changes")
    func newActivityCountIsCached() {
        let cache = NewActivityCountCache()
        let watcher = ObjectIdentifier(cache)
        var builds = 0
        let key = NewActivityCountCache.Key(watcher: watcher, revision: 1, since: nil)
        #expect(cache.count(for: key) { builds += 1; return 3 } == 3)
        #expect(cache.count(for: key) { builds += 1; return 99 } == 3)
        #expect(builds == 1)
        #expect(cache.count(for: .init(watcher: watcher, revision: 2, since: nil)) { builds += 1; return 4 } == 4)
        let visited = NewActivityCountCache.Key(watcher: watcher, revision: 2, since: FixedClock.now)
        #expect(cache.count(for: visited) { builds += 1; return 0 } == 0)
        #expect(builds == 3)
    }
}

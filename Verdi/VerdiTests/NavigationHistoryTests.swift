import AppKit
import Foundation
import Testing
@testable import Verdi

// Helper to create distinct test places
private func makeSelection(_ name: String) -> AppLocation {
    AppLocation(.savedQuery(.github(SavedGitHubQuery(name: name, repoPath: "owner/repo"))))
}

@Suite("NavigationHistory Tests")
struct NavigationHistoryTests {

    @Test("Browsing destination survives store recreation")
    @MainActor
    func browsingDestinationRoundTrips() {
        let suite = "test.browsingState.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        let draft = BrowsingQueryDraft(
            repoPath: "owner/repo",
            ticketPrefix: "APP",
            states: [.open, .merged],
            timeValue: 3,
            timeUnit: "months",
            involvement: .mine,
            requestedTeamPaths: ["owner/reviewers"]
        )

        let store = BrowsingStateStore(defaults: defaults)
        store.save(destination: .savedQuery(id))
        store.save(queryDraft: draft, for: id)

        let restored = BrowsingStateStore(defaults: defaults).state
        #expect(restored.destination == .savedQuery(id))
        #expect(restored.queryDrafts[id.uuidString] == draft)
    }

    @Test("Invalid or absent browsing state uses new-user defaults")
    @MainActor
    func browsingStateDefaults() {
        let suite = "test.browsingState.invalid.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(BrowsingStateStore(defaults: defaults).state == .initial)
        defaults.set(Data("invalid".utf8), forKey: "browsing.lastLocation.v1")
        #expect(BrowsingStateStore(defaults: defaults).state == .initial)
    }

    @Test("Clearing browsing location leaves saved query data untouched")
    @MainActor
    func clearingBrowsingLocationIsIndependent() {
        let suite = "test.browsingState.clear.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("saved-query-definition", forKey: "savedQueries.fixture")
        let store = BrowsingStateStore(defaults: defaults)

        store.save(destination: .watcherActivity)
        store.save(destination: nil)

        #expect(store.state == .initial)
        #expect(defaults.string(forKey: "savedQueries.fixture") == "saved-query-definition")
    }

    @Test("Initial state has no history")
    @MainActor
    func initialState() {
        let history = NavigationHistory()

        #expect(history.canGoBack == false)
        #expect(history.canGoForward == false)
        #expect(history.history.isEmpty)
    }

    @Test("Push adds to history")
    @MainActor
    func pushAddsToHistory() {
        let history = NavigationHistory()
        let selection = makeSelection("Test")

        history.push(selection)

        #expect(history.history.count == 1)
        #expect(history.canGoBack == false) // Only one item, can't go back
        #expect(history.canGoForward == false)
    }

    @Test("Can go back after multiple pushes")
    @MainActor
    func canGoBackAfterPushes() {
        let history = NavigationHistory()

        history.push(makeSelection("First"))
        history.push(makeSelection("Second"))
        history.push(makeSelection("Third"))

        #expect(history.history.count == 3)
        #expect(history.canGoBack == true)
        #expect(history.canGoForward == false)
    }

    @Test("Back returns previous selection")
    @MainActor
    func backReturnsPrevious() {
        let history = NavigationHistory()

        history.push(makeSelection("First"))
        history.push(makeSelection("Second"))

        let previous = history.back()

        #expect(previous != nil)
        #expect(history.canGoBack == false) // Now at first item
        #expect(history.canGoForward == true)
    }

    @Test("Forward returns next selection")
    @MainActor
    func forwardReturnsNext() {
        let history = NavigationHistory()

        history.push(makeSelection("First"))
        history.push(makeSelection("Second"))
        _ = history.back()

        let next = history.forward()

        #expect(next != nil)
        #expect(history.canGoBack == true)
        #expect(history.canGoForward == false)
    }

    @Test("Push after back truncates forward history")
    @MainActor
    func pushTruncatesForwardHistory() {
        let history = NavigationHistory()

        history.push(makeSelection("First"))
        history.push(makeSelection("Second"))
        history.push(makeSelection("Third"))
        _ = history.back() // At Second
        _ = history.back() // At First

        // Push new item - should truncate Second and Third
        history.push(makeSelection("New"))

        #expect(history.history.count == 2) // First, New
        #expect(history.canGoForward == false)
    }

    @Test("Duplicate selection is not pushed")
    @MainActor
    func duplicateNotPushed() {
        let history = NavigationHistory()
        let selection = makeSelection("Same")

        history.push(selection)
        let pushed = history.push(selection)

        #expect(pushed == false)
        #expect(history.history.count == 1)
    }

    @Test("Clear removes all history")
    @MainActor
    func clearRemovesAll() {
        let history = NavigationHistory()

        history.push(makeSelection("First"))
        history.push(makeSelection("Second"))
        history.clear()

        #expect(history.history.isEmpty)
        #expect(history.canGoBack == false)
        #expect(history.canGoForward == false)
    }

    @Test("Back returns nil when at start")
    @MainActor
    func backReturnsNilAtStart() {
        let history = NavigationHistory()
        history.push(makeSelection("Only"))

        let result = history.back()

        #expect(result == nil)
    }

    @Test("Forward returns nil when at end")
    @MainActor
    func forwardReturnsNilAtEnd() {
        let history = NavigationHistory()
        history.push(makeSelection("Only"))

        let result = history.forward()

        #expect(result == nil)
    }
}

@Suite("First-run onboarding decision")
struct FirstRunOnboardingDecisionTests {
    @Test("A fresh install opens onboarding")
    func freshInstallOpensOnboarding() {
        #expect(FirstRunOnboardingDecision.shouldPresent(hasBeenEvaluated: false, hasExistingSetup: false))
    }

    @Test("Existing setup and previously evaluated launches go to the app")
    func existingAndEvaluatedInstallationsSkipOnboarding() {
        #expect(!FirstRunOnboardingDecision.shouldPresent(hasBeenEvaluated: false, hasExistingSetup: true))
        #expect(!FirstRunOnboardingDecision.shouldPresent(hasBeenEvaluated: true, hasExistingSetup: false))
    }

    @Test("Repository verification uses the configured path spelling for case-insensitive duplicates")
    func duplicateRepositoryUsesConfiguredPath() {
        #expect(FirstRunOnboardingDecision.configuredRepositoryPath(
            for: "Owner/Repo",
            among: ["owner/repo"]
        ) == "owner/repo")
        #expect(FirstRunOnboardingDecision.configuredRepositoryPath(
            for: "Owner/Repo",
            among: ["other/repo"]
        ) == "Owner/Repo")
    }

    @Test("Setup finishes only when GitHub, a provider, and a repository are ready")
    func setupRequiresReadiness() {
        #expect(FirstRunOnboardingDecision.canFinish(hasGitHubAccess: true, providerIsReady: true, repositoryCount: 1))
        #expect(!FirstRunOnboardingDecision.canFinish(hasGitHubAccess: false, providerIsReady: true, repositoryCount: 1))
        #expect(!FirstRunOnboardingDecision.canFinish(hasGitHubAccess: true, providerIsReady: false, repositoryCount: 1))
        #expect(!FirstRunOnboardingDecision.canFinish(hasGitHubAccess: true, providerIsReady: true, repositoryCount: 0))
    }

    @Test("Repository verification guidance adds the path without repeating the recovery text")
    func repositoryVerificationFailureCopy() {
        #expect(FirstRunOnboardingCopy.repositoryVerificationFailure(
            repoPath: "fixture/missing-repo",
            reason: "Check the repository name, visibility and your GitHub account access."
        ) == "Could not verify fixture/missing-repo. Check the repository name, visibility and your GitHub account access.")
    }

    @Test("Activation refresh is debounced after a recent readiness check")
    func activationRefreshCooldown() {
        let now = Date(timeIntervalSince1970: 1_000)
        #expect(FirstRunSetupRefreshPolicy.shouldRefreshOnActivation(lastRefresh: nil, now: now))
        #expect(!FirstRunSetupRefreshPolicy.shouldRefreshOnActivation(
            lastRefresh: now.addingTimeInterval(-1), now: now
        ))
        #expect(FirstRunSetupRefreshPolicy.shouldRefreshOnActivation(
            lastRefresh: now.addingTimeInterval(-2), now: now
        ))
    }
}

@Suite("WindowStateStore Tests")
struct WindowStateStoreTests {

    @Test("Arranged window chrome survives store recreation")
    @MainActor
    func windowStateRoundTrips() {
        let suite = "test.windowState.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = WindowStateStore(defaults: defaults)
        store.setColumnVisibility(.doubleColumn)
        store.setQueryControlsCollapsed(true)
        store.setSearchText("memory", scope: "query-1")
        store.setRepositoryFilter("owner/repo", scope: "query-1")
        store.setSearchText("cache", scope: "query-2")

        let restored = WindowStateStore(defaults: defaults)
        #expect(restored.columnVisibility == .doubleColumn)
        #expect(restored.queryControlsCollapsed)
        #expect(restored.searchText(scope: "query-1") == "memory")
        #expect(restored.repositoryFilter(scope: "query-1") == "owner/repo")
        #expect(restored.searchText(scope: "query-2") == "cache", "each list keeps its own filter")
        #expect(restored.searchText(scope: "query-3").isEmpty)
    }

    @Test("Visibility names map to and from the persisted value")
    @MainActor
    func visibilityNames() {
        #expect(WindowStateStore.visibility(named: "all") == .all)
        #expect(WindowStateStore.visibility(named: "doubleColumn") == .doubleColumn)
        #expect(WindowStateStore.visibility(named: "detailOnly") == .detailOnly)
        #expect(WindowStateStore.visibility(named: "automatic") == .automatic)
        #expect(WindowStateStore.visibility(named: "nonsense") == .all, "an unknown name falls back to all")
        #expect(WindowStateStore.name(for: .doubleColumn) == "doubleColumn")
    }

    @Test("Absent or invalid window state uses the new-window defaults")
    @MainActor
    func windowStateDefaults() {
        let suite = "test.windowState.invalid.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let fresh = WindowStateStore(defaults: defaults)
        #expect(fresh.columnVisibility == .all)
        #expect(!fresh.queryControlsCollapsed)
        #expect(fresh.searchText(scope: "x").isEmpty)

        defaults.set(Data("invalid".utf8), forKey: "browsing.window.v1")
        let broken = WindowStateStore(defaults: defaults)
        #expect(broken.columnVisibility == .all)
        #expect(!broken.queryControlsCollapsed)
    }
}

// MARK: - Detail Siblings

@Suite("Detail sibling navigation")
@MainActor
struct DetailSiblingNavigationTests {
    @Test("Sibling routes keep one entry per key, in first-seen order")
    func siblingRoutesAreUnique() {
        let first = DetailRoute.reviewProgress(prNumber: "1", repoPath: "o/r")
        let second = DetailRoute.reviewProgress(prNumber: "2", repoPath: "o/r")
        let routes = [first, second, first, second, first].uniquedByKey()
        #expect(routes.map(\.key) == [first.key, second.key])

        let navigator = WindowNavigator()
        navigator.open(second, within: routes)
        navigator.stepDetail(by: -1)
        #expect(navigator.detailRoute?.key == first.key)
        navigator.stepDetail(by: 1)
        #expect(navigator.detailRoute?.key == second.key)
    }

    @Test("Option-arrow belongs to text while a text view has focus")
    func optionArrowBelongsToText() {
        #expect(WindowNavigator.keyBelongsToText(NSTextView()))
        #expect(!WindowNavigator.keyBelongsToText(NSView()))
        #expect(!WindowNavigator.keyBelongsToText(nil))
    }
}

import Foundation
import Testing
@testable import Verdi

/// The restoration decision: which destination a persisted location is allowed to restore to,
/// and the safe destination when it no longer exists.
@Suite("Browsing restoration")
struct BrowsingRestorationTests {

    private let queryID = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
    private let otherQueryID = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000002")!
    private let reviewID = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000001")!

    private func snapshot(
        githubEnabled: Bool = true,
        reviewedSectionEnabled: Bool = true,
        watcherEnabled: Bool = true,
        repos: Set<String> = ["acme/app"],
        savedQueryRepoPaths: [UUID: String] = [:],
        reviewedPRIDs: Set<UUID> = [],
        reviewsInProgress: Bool = false
    ) -> BrowsingRestoration.Snapshot {
        BrowsingRestoration.Snapshot(
            githubEnabled: githubEnabled,
            reviewedSectionEnabled: reviewedSectionEnabled,
            watcherEnabled: watcherEnabled,
            enabledRepositoryPaths: repos,
            savedQueryRepoPaths: savedQueryRepoPaths,
            reviewedPRIDs: reviewedPRIDs,
            hasActiveReviewsInProgress: reviewsInProgress
        )
    }

    @Test("No persisted location restores nothing")
    func noDestination() {
        #expect(BrowsingRestoration.resolve(destination: nil, snapshot()) == .none)
    }

    @Test("A saved query with an enabled repository restores to itself")
    func savedQueryRestores() {
        let snap = snapshot(savedQueryRepoPaths: [queryID: "acme/app"])
        #expect(BrowsingRestoration.resolve(destination: .savedQuery(queryID), snap) == .savedQuery(queryID))
    }

    @Test("A removed saved query falls back to All PRs")
    func removedQueryFallsBackToAllPRs() {
        #expect(BrowsingRestoration.resolve(destination: .savedQuery(queryID), snapshot()) == .allPRs)
    }

    @Test("A saved query whose repository was disabled falls back to All PRs")
    func disabledRepositoryQueryFallsBack() {
        let snap = snapshot(
            repos: ["acme/other"],
            savedQueryRepoPaths: [queryID: "acme/app"]
        )
        #expect(BrowsingRestoration.resolve(destination: .savedQuery(queryID), snap) == .allPRs)
    }

    @Test("The Reviewed PRs list restores when the section is shown and has reviews")
    func reviewedListRestores() {
        let snap = snapshot(reviewedPRIDs: [reviewID])
        #expect(BrowsingRestoration.resolve(destination: .reviewedPRs, snap) == .reviewedPRs)
    }

    @Test("An empty or hidden Reviewed PRs list falls back to All PRs")
    func emptyReviewedListFallsBack() {
        #expect(BrowsingRestoration.resolve(destination: .reviewedPRs, snapshot()) == .allPRs)
        let hidden = snapshot(reviewedSectionEnabled: false, reviewedPRIDs: [reviewID])
        #expect(BrowsingRestoration.resolve(destination: .reviewedPRs, hidden) == .allPRs)
    }

    @Test("A present review restores to itself")
    func reviewedPRRestores() {
        let snap = snapshot(reviewedPRIDs: [reviewID])
        #expect(BrowsingRestoration.resolve(destination: .reviewedPR(reviewID), snap) == .reviewedPR(reviewID))
    }

    @Test("A removed review falls back to Reviewed PRs when others remain")
    func removedReviewFallsBackToReviewedList() {
        let gone = UUID()
        let snap = snapshot(reviewedPRIDs: [reviewID])
        #expect(BrowsingRestoration.resolve(destination: .reviewedPR(gone), snap) == .reviewedPRs)
    }

    @Test("A removed review with no reviews left falls back to All PRs")
    func removedLastReviewFallsBackToAllPRs() {
        #expect(BrowsingRestoration.resolve(destination: .reviewedPR(UUID()), snapshot()) == .allPRs)
    }

    @Test("In-progress restores only while something is running or queued")
    func inProgressRestoresWhileActive() {
        #expect(BrowsingRestoration.resolve(destination: .reviewsInProgress, snapshot(reviewsInProgress: true)) == .reviewsInProgress)
        #expect(BrowsingRestoration.resolve(destination: .reviewsInProgress, snapshot()) == .allPRs)
    }

    @Test("Activity restores only while the watcher and reviewed section are on")
    func activityRestoresWhileEnabled() {
        #expect(BrowsingRestoration.resolve(destination: .watcherActivity, snapshot()) == .watcherActivity)
        #expect(BrowsingRestoration.resolve(destination: .watcherActivity, snapshot(watcherEnabled: false)) == .allPRs)
        #expect(BrowsingRestoration.resolve(destination: .watcherActivity, snapshot(reviewedSectionEnabled: false)) == .allPRs)
    }

    @Test("With GitHub off, the reviewed section is hidden too, so nothing restores")
    func githubOffHidesReviewedSection() {
        // showReviewedPRsSection implies githubEnabled, so a realistic GitHub-off snapshot also
        // hides the reviewed section and has nothing safe to show.
        let hidden = snapshot(githubEnabled: false, reviewedSectionEnabled: false, reviewedPRIDs: [reviewID])
        #expect(BrowsingRestoration.resolve(destination: .savedQuery(queryID), hidden) == .none)
    }

    @Test("With GitHub off and no repositories, a gone destination restores nothing")
    func githubOffNoRepos() {
        let snap = snapshot(githubEnabled: false, reviewedSectionEnabled: false, repos: [], reviewedPRIDs: [reviewID])
        #expect(BrowsingRestoration.resolve(destination: .watcherActivity, snap) == .none)
    }

    @Test("Only the queried id is restored, not a similarly named one")
    func onlyTheQueriedIDRestores() {
        let snap = snapshot(savedQueryRepoPaths: [otherQueryID: "acme/app"])
        #expect(BrowsingRestoration.resolve(destination: .savedQuery(queryID), snap) == .allPRs)
    }
}

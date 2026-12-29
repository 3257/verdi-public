import Testing
import Foundation
@testable import Verdi

/// A PR's fate (open/merged/closed) is optional on `ReviewedPR` so every file saved before this
/// feature existed keeps loading, the refresher only spends on PRs that can still change, and the
/// reviewed-list filter narrows on the same value the badge shows. These cover all three.
@Suite("Reviewed PR Fate Tests")
struct ReviewedPRFateTests {

    @Test("Addressed previous findings and posted recommendations use independent denominators")
    func findingSummarySeparatesPostedAndAddressed() {
        let ids = (0..<10).map { _ in UUID().uuidString }
        let resolved = ids.prefix(3).map {
            ResolvedFinding(id: $0, title: "Fixed", file: nil, line: nil,
                            severity: nil, type: nil, status: .addressed, note: nil)
        }
        let outcomes = FindingOutcomes(sinceSha: "prior", addressed: 3, stillOpen: 7, obsolete: 0,
                                       newFindings: 3, resolved: resolved)
        let previouslyPosted = Set([ids[0], ids[1], ids[3], ids[4], ids[5]])
        let summary = ReviewFindingSummary(currentTotal: 10, currentPosted: 5,
                                           outcomes: outcomes, previousPostedIds: previouslyPosted)
        #expect(summary.allPreviousSummary == "All previous findings: 3 of 10 addressed")
        #expect(summary.postedPreviousAddressed == 2)
        #expect(summary.postedPreviousSummary == "Previously posted findings: 2 of 5 addressed")
        #expect(summary.currentSummary == "Current recommendations: 5 of 10 posted · 5 not posted")
        #expect(summary.postedPreviousShortSummary == "2 of 5 posted addressed")
    }

    @Test("Missing history and legacy finding IDs do not imply zero posted findings addressed")
    func missingPostingHistoryIsExplicit() {
        let outcomes = FindingOutcomes(sinceSha: "prior", addressed: 3, stillOpen: 7, obsolete: 0, newFindings: 3)
        let legacy = ReviewFindingSummary(currentTotal: 10, currentPosted: 0, outcomes: outcomes,
                                          previousPostedIds: [UUID().uuidString])
        #expect(legacy.postedPreviousAddressed == nil)
        #expect(legacy.postedPreviousSummary?.contains("addressed count unavailable") == true)
        let missing = ReviewFindingSummary(currentTotal: 10, currentPosted: 0, outcomes: outcomes, previousPostedIds: nil)
        #expect(missing.postedPreviousSummary?.contains("history unavailable") == true)
        let nonePosted = ReviewFindingSummary(currentTotal: 10, currentPosted: 0, outcomes: outcomes, previousPostedIds: [])
        #expect(nonePosted.postedPreviousAddressed == 0)
        let initial = ReviewFindingSummary(currentTotal: 10, currentPosted: 0, outcomes: nil, previousPostedIds: nil)
        #expect(initial.allPreviousSummary == nil && initial.postedPreviousSummary == nil)
        #expect(initial.currentUnposted == 10)
        // The follow-up line says nothing about posted findings when none were posted
        #expect(nonePosted.postedPreviousShortSummary == nil)
        #expect(legacy.postedPreviousShortSummary == "1 posted, addressed count unavailable")
        #expect(missing.postedPreviousShortSummary == "posted history unavailable")
        #expect(initial.postedPreviousShortSummary == nil)
    }

    @Test("Follow-up posting history is matched by repository, PR, commit and review time")
    func previousPostingHistoryMatchesReviewBasis() {
        var prior = ReviewedPR(prNumber: "1", prTitle: "Test", prURL: URL(string: "https://github.com/o/r/pull/1")!,
                               repoPath: "o/r", author: "author", reviewedAt: Date(timeIntervalSince1970: 10),
                               reviewFilePath: "prior.md", commitSha: "prior")
        var current = prior
        current.id = UUID()
        current.reviewedAt = Date(timeIntervalSince1970: 20)
        current.commitSha = "current"
        current.findingOutcomes = FindingOutcomes(sinceSha: "prior", addressed: 1, stillOpen: 0, obsolete: 0, newFindings: 0)
        var otherRepo = prior
        otherRepo.id = UUID()
        otherRepo.repoPath = "other/repo"
        var later = prior
        later.id = UUID()
        later.reviewedAt = Date(timeIntervalSince1970: 30)
        #expect(current.previousReview(in: [otherRepo, later, prior, current])?.id == prior.id)
        prior.prNumber = "2"
        #expect(current.previousReview(in: [prior]) == nil)
    }

    @Test("Posting badges include verdict-only submissions without marking a newer review posted")
    func postedReviewStatus() {
        var review = ReviewedPR(prNumber: "1", prTitle: "Test", prURL: URL(string: "https://github.com/o/r/pull/1")!,
                                repoPath: "o/r", author: "author", reviewedAt: Date(), reviewFilePath: "review.md")
        #expect(!review.hasPostedReview)
        let unposted = review
        review.postedRecommendationIds = [UUID().uuidString]
        #expect(review.hasPostedReview)
        review.postedRecommendationIds = []
        review.postedVerdict = "APPROVE"
        #expect(review.hasPostedReview)
        let group = PRReviewGroup(id: "1-o/r", prNumber: "1", prTitle: "Test", prURL: review.prURL,
                                  repoPath: "o/r", author: "author", reviews: [unposted, review], latest: unposted)
        #expect(group.postingStatusLabel == "Earlier review posted")
        let latestPosted = PRReviewGroup(id: "1-o/r", prNumber: "1", prTitle: "Test", prURL: review.prURL,
                                         repoPath: "o/r", author: "author", reviews: [review, unposted], latest: review)
        #expect(latestPosted.postingStatusLabel == "Posted")
    }

    // MARK: - WS-aro.1: Model and store

    @Test("A ReviewedPR saved before fate existed decodes with fate nil")
    func olderReviewedPRDecodes() throws {
        let json = #"""
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "prNumber": "42",
          "prTitle": "Test PR",
          "prURL": "https://github.com/owner/repo/pull/42",
          "repoPath": "owner/repo",
          "author": "octocat",
          "reviewedAt": 780000000,
          "reviewFilePath": "pr-42-repo-2024.md",
          "postedRecommendationIds": []
        }
        """#
        let decoded = try JSONDecoder().decode(ReviewedPR.self, from: Data(json.utf8))
        #expect(decoded.fate == nil)
        #expect(decoded.prNumber == "42")
    }

    @Test("isSettled is true only for merged and closed")
    func isSettledPerState() {
        let checkedAt = Date()
        #expect(PRFate(state: .open, mergedAt: nil, closedAt: nil, checkedAt: checkedAt).isSettled == false)
        #expect(PRFate(state: .merged, mergedAt: checkedAt, closedAt: nil, checkedAt: checkedAt).isSettled == true)
        #expect(PRFate(state: .closed, mergedAt: nil, closedAt: checkedAt, checkedAt: checkedAt).isSettled == true)
    }

    @Test("updateFate persists and survives reload")
    @MainActor
    func updateFateSurvivesReload() throws {
        final class InMemoryStorage: StorageProvider, @unchecked Sendable {
            var storedData: Data?
            func load() throws -> Data? { storedData }
            func save(_ data: Data) throws { storedData = data }
        }

        let storage = InMemoryStorage()
        let store = ReviewedPRStore(storage: storage, reviewsDirectory: ReviewedPRStoreTests.disposableReviewsDirectory())
        let review = ReviewedPR(
            prNumber: "7",
            prTitle: "Fix bug",
            prURL: URL(string: "https://github.com/owner/repo/pull/7")!,
            repoPath: "owner/repo",
            author: "octocat",
            reviewedAt: Date(),
            reviewFilePath: "pr-7-repo.md"
        )
        store.add(review)

        let fate = PRFate(state: .merged, mergedAt: Date(), closedAt: nil, checkedAt: Date())
        store.updateFate(reviewId: review.id, fate: fate)
        #expect(store.review(withId: review.id)?.fate?.state == .merged)

        // Reload from the same backing storage, as if the app relaunched
        store.flushPendingWrites()
        let reloaded = ReviewedPRStore(storage: storage, reviewsDirectory: ReviewedPRStoreTests.disposableReviewsDirectory())
        #expect(reloaded.review(withId: review.id)?.fate?.state == .merged)
    }

    @Test("Updating multiple fates writes the reviewed-PR store once")
    @MainActor
    func updateFatesWritesOnce() {
        final class CountingStorage: StorageProvider, @unchecked Sendable {
            var storedData: Data?
            var saveCount = 0
            func load() throws -> Data? { storedData }
            func save(_ data: Data) throws {
                storedData = data
                saveCount += 1
            }
        }

        let storage = CountingStorage()
        let store = ReviewedPRStore(storage: storage, reviewsDirectory: ReviewedPRStoreTests.disposableReviewsDirectory())
        let reviews = (1...3).map { number in
            ReviewedPR(
                prNumber: "\(number)",
                prTitle: "PR \(number)",
                prURL: URL(string: "https://github.com/owner/repo/pull/\(number)")!,
                repoPath: "owner/repo",
                author: "octocat",
                reviewedAt: Date(),
                reviewFilePath: "pr-\(number)-repo.md"
            )
        }
        reviews.forEach(store.add)
        store.flushPendingWrites()
        let writesBeforeBatch = storage.saveCount
        let fate = PRFate(state: .open, mergedAt: nil, closedAt: nil, checkedAt: Date())

        store.updateFates(reviews.map { (reviewId: $0.id, fate: fate) })
        store.flushPendingWrites()

        #expect(storage.saveCount == writesBeforeBatch + 1)
        #expect(reviews.allSatisfy { store.review(withId: $0.id)?.fate == fate })
    }

    // MARK: - WS-aro.2: Parsing and the skip rule

    @Test("parseFate reads OPEN, MERGED and CLOSED from gh's JSON")
    func parseFateThreeStates() {
        let checkedAt = Date()

        let open = GitHubService.parseFate(
            json: Data(#"{"state":"OPEN","mergedAt":null,"closedAt":null}"#.utf8),
            checkedAt: checkedAt
        )
        #expect(open?.state == .open)
        #expect(open?.mergedAt == nil)
        #expect(open?.closedAt == nil)
        #expect(open?.checkedAt == checkedAt)

        let merged = GitHubService.parseFate(
            json: Data(#"{"state":"MERGED","mergedAt":"2026-01-02T03:04:05Z","closedAt":null}"#.utf8),
            checkedAt: checkedAt
        )
        #expect(merged?.state == .merged)
        #expect(merged?.mergedAt != nil)

        let closed = GitHubService.parseFate(
            json: Data(#"{"state":"CLOSED","mergedAt":null,"closedAt":"2026-01-02T03:04:05Z"}"#.utf8),
            checkedAt: checkedAt
        )
        #expect(closed?.state == .closed)
        #expect(closed?.closedAt != nil)
    }

    @Test("parseFate returns nil for an unrecognised state or malformed JSON")
    func parseFateRejectsUnknown() {
        #expect(GitHubService.parseFate(json: Data(#"{"state":"DRAFT"}"#.utf8), checkedAt: Date()) == nil)
        #expect(GitHubService.parseFate(json: Data("not json".utf8), checkedAt: Date()) == nil)
    }

    @Test("The refresher skips PRs with no fate yet, keeps settled ones alone, and honours the hourly throttle")
    func skipRule() {
        let now = Date()

        // No fate recorded yet: always worth a first check
        #expect(ReviewedPRFateRefresher.needsRefresh(fate: nil, now: now, force: false) == true)

        // Settled fates never change, so they are skipped even immediately and even when forced
        let merged = PRFate(state: .merged, mergedAt: now, closedAt: nil, checkedAt: now)
        #expect(ReviewedPRFateRefresher.needsRefresh(fate: merged, now: now, force: false) == false)
        #expect(ReviewedPRFateRefresher.needsRefresh(fate: merged, now: now, force: true) == false)

        let closed = PRFate(state: .closed, mergedAt: nil, closedAt: now, checkedAt: now)
        #expect(ReviewedPRFateRefresher.needsRefresh(fate: closed, now: now, force: false) == false)

        // An open PR checked moments ago stays quiet until the hour is up, unless forced
        let justChecked = PRFate(state: .open, mergedAt: nil, closedAt: nil, checkedAt: now)
        #expect(ReviewedPRFateRefresher.needsRefresh(fate: justChecked, now: now, force: false) == false)
        #expect(ReviewedPRFateRefresher.needsRefresh(fate: justChecked, now: now, force: true) == true)

        // An open PR checked over an hour ago is due again even without forcing
        let staleCheck = PRFate(state: .open, mergedAt: nil, closedAt: nil, checkedAt: now.addingTimeInterval(-3601))
        #expect(ReviewedPRFateRefresher.needsRefresh(fate: staleCheck, now: now, force: false) == true)
    }

    // MARK: - WS-aro.3: Filter

    @Test("The fate filter narrows by state and an empty choice keeps everything")
    func fateFilterMatches() {
        let openFate = PRFate(state: .open, mergedAt: nil, closedAt: nil, checkedAt: Date())
        let mergedFate = PRFate(state: .merged, mergedAt: Date(), closedAt: nil, checkedAt: Date())
        let closedFate = PRFate(state: .closed, mergedAt: nil, closedAt: Date(), checkedAt: Date())

        // No choice keeps every review, including one whose fate is not known yet
        #expect(ReviewedFateFilter.matches(fate: nil, states: []) == true)
        #expect(ReviewedFateFilter.matches(fate: openFate, states: []) == true)

        // A PR with no fetched fate is out as soon as any state is chosen
        for state in PRFate.State.chipOptions {
            #expect(ReviewedFateFilter.matches(fate: nil, states: [state]) == false)
        }

        #expect(ReviewedFateFilter.matches(fate: openFate, states: [.open]) == true)
        #expect(ReviewedFateFilter.matches(fate: openFate, states: [.merged]) == false)
        #expect(ReviewedFateFilter.matches(fate: openFate, states: [.merged, .closed]) == false)

        #expect(ReviewedFateFilter.matches(fate: mergedFate, states: [.merged]) == true)
        #expect(ReviewedFateFilter.matches(fate: mergedFate, states: [.open]) == false)

        #expect(ReviewedFateFilter.matches(fate: closedFate, states: [.closed]) == true)
        #expect(ReviewedFateFilter.matches(fate: closedFate, states: [.merged]) == false)

        // The predicate remains useful for any multi-state caller, although this panel selects one fate.
        #expect(ReviewedFateFilter.matches(fate: openFate, states: [.open, .merged]) == true)
        #expect(ReviewedFateFilter.matches(fate: mergedFate, states: [.open, .merged]) == true)
        #expect(ReviewedFateFilter.matches(fate: closedFate, states: [.open, .merged]) == false)
    }

    @Test("Fate filter segments select all or one fate")
    func fateFilterSegments() {
        #expect(ReviewedFateSelection.options.map(\.label) == ["All", "Open", "Merged", "Closed"])
        #expect(ReviewedFateSelection.all.states.isEmpty)
        #expect(ReviewedFateSelection.state(.open).states == [.open])
        #expect(ReviewedFateSelection.state(.merged).states == [.merged])
        #expect(ReviewedFateSelection.state(.closed).states == [.closed])
    }

    // MARK: - Refresher orchestration (stubbed fetcher)

    private actor FateFetchLog {
        private(set) var keys: [String] = []
        func record(_ key: String) { keys.append(key) }
    }

    @Test("Refresh asks only for eligible PRs, shares a fetch per PR, and leaves the saved review alone")
    @MainActor
    func refreshUpdatesEligibleOnlyAndPreservesReview() async {
        final class InMemoryStorage: StorageProvider, @unchecked Sendable {
            var storedData: Data?
            func load() throws -> Data? { storedData }
            func save(_ data: Data) throws { storedData = data }
        }

        let store = ReviewedPRStore(storage: InMemoryStorage(), reviewsDirectory: ReviewedPRStoreTests.disposableReviewsDirectory())
        let open = ReviewedPR(
            prNumber: "1", prTitle: "Still open", prURL: URL(string: "https://github.com/o/r/pull/1")!,
            repoPath: "o/r", author: "author", reviewedAt: Date(timeIntervalSince1970: 10),
            reviewFilePath: "r1.md", commitSha: "sha-1"
        )
        var secondReview = open
        secondReview.id = UUID()  // same PR, reviewed again
        var settled = open
        settled.id = UUID()
        settled.prNumber = "2"
        settled.fate = PRFate(state: .merged, mergedAt: Date(), closedAt: nil, checkedAt: Date())
        [open, secondReview, settled].forEach(store.add)

        let log = FateFetchLog()
        let checkedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let fetched = PRFate(state: .open, mergedAt: nil, closedAt: nil, checkedAt: checkedAt)
        let fetcher: @Sendable (String, String) async -> PRFate? = { prNumber, repoPath in
            await log.record("\(prNumber)-\(repoPath)")
            return prNumber == "1" ? fetched : nil
        }

        await ReviewedPRFateRefresher.refresh(store: store, now: Date(), fetcher: fetcher)

        #expect(await log.keys == ["1-o/r"], "the settled PR is never asked about; the duplicate review shares one fetch")
        #expect(store.review(withId: open.id)?.fate == fetched)
        #expect(store.review(withId: secondReview.id)?.fate == fetched)
        #expect(store.review(withId: settled.id)?.fate?.state == .merged, "a settled fate is not overwritten")

        // The saved review's own content is untouched by a fate refresh
        #expect(store.review(withId: open.id)?.prTitle == "Still open")
        #expect(store.review(withId: open.id)?.commitSha == "sha-1")
        #expect(store.review(withId: open.id)?.reviewFilePath == "r1.md")
    }
}

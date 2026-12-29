import Foundation
import Testing
@testable import Verdi

/// Phase 1: the watcher loop reads time, calendar, foreground state, preferences, repository
/// eligibility, the last-visit mark and storage from an injected environment. These tests drive
/// the real scheduling and queue code with a controllable clock and disposable stores, beyond the
/// pure weekday calculations, without real sleeps, a desktop session or a configured account.
@MainActor
@Suite(.serialized)
struct PRWatcherEnvironmentTests {

    private final class MemoryStorage: StorageProvider, @unchecked Sendable {
        var data: Data?
        func load() throws -> Data? { data }
        func save(_ data: Data) throws { self.data = data }
    }

    @MainActor
    private final class TestEnvironment: WatcherEnvironment {
        var now: Date
        var calendar: Calendar
        var isAppActive = false
        var defaults: UserDefaults
        var lastVisit: Date?
        var watched: [ConfiguredRepository] = []
        var storedQueue: [QueuedWatchReview] = []
        var storedJournal: [WatcherEvent] = []
        var identity: GitHubIdentity?
        var pullRequests: [WorkItem] = []
        var readinessReports: [String: PRReadinessReport] = [:]
        private(set) var readinessLogins: [String?] = []
        private(set) var reviewAttempts: [String] = []
        var suspendNextReview = false
        /// What a started review returns; an oversized gate unless a test sets it
        var reviewResult: Result<ReviewedPR, Error> = .failure(ReviewGateError.oversized(lines: 3_000, limit: 2_000))
        private var suspendedReview: CheckedContinuation<Result<ReviewedPR, Error>, Never>?
        private(set) var waits: [TimeInterval] = []
        private var waiters: [CheckedContinuation<Void, Never>] = []

        init(now: Date, calendar: Calendar, defaults: UserDefaults) {
            self.now = now
            self.calendar = calendar
            self.defaults = defaults
        }

        func wait(for duration: TimeInterval) async {
            waits.append(duration)
            await withCheckedContinuation { waiters.append($0) }
        }

        /// Let the loop finish its suspended wait so the task can exit.
        func releaseWaiter() {
            let pending = waiters
            waiters.removeAll()
            pending.forEach { $0.resume() }
        }

        func watchedRepositories() -> [ConfiguredRepository] { watched }
        func isRepositoryActive(id: UUID) -> Bool { watched.contains { $0.id == id } }
        func currentIdentity(repoPath: String) async -> GitHubIdentity? { identity }
        func listPullRequests(repoPath: String, query: ParsedQuery) async throws -> [WorkItem] { pullRequests }
        func readinessReport(repoPath: String, prNumber: String, ignoringThreadsBy login: String?) async -> PRReadinessReport? {
            readinessLogins.append(login)
            return readinessReports[prNumber] ?? PRReadinessReport(issues: [])
        }
        func isReviewRunning(prNumber: String, repoPath: String) -> Bool { false }
        var sameChange = false
        var approvalStanding: Bool? = true
        private(set) var sameChangeChecks: [String] = []
        func prChangeIsSame(repoPath: String, prNumber: String, reviewedSha: String, headSha: String) async -> Bool {
            sameChangeChecks.append("\(reviewedSha)>\(headSha)")
            return sameChange
        }
        func approvalStands(repoPath: String, prNumber: String, login: String) async -> Bool? { approvalStanding }
        func runQueuedReview(item: WorkItem, repo: ConfiguredRepository, prNumber: String,
                             incrementalFrom: ReviewedPR?, store: ReviewedPRStore) async -> Result<ReviewedPR, Error> {
            reviewAttempts.append(prNumber)
            if suspendNextReview {
                suspendNextReview = false
                return await withCheckedContinuation { suspendedReview = $0 }
            }
            return reviewResult
        }
        /// Automatic posting: canned verdicts in, every GitHub write recorded
        var verdicts: [UUID: InvestigationVerdict] = [:]
        private(set) var verifiedFindings: [[UUID]] = []
        private(set) var automaticPosts: [(findings: [UUID], verdict: GitHubService.ReviewVerdict)] = []
        func verifyFindings(_ findings: [PRRecommendation], review: ReviewedPR,
                            store: ReviewedPRStore) async -> [UUID: InvestigationVerdict] {
            verifiedFindings.append(findings.map(\.id))
            return verdicts
        }
        var recheckVerdicts: [UUID: InvestigationVerdict] = [:]
        private(set) var recheckedFindings: [[UUID]] = []
        func recheckFindings(_ findings: [PRRecommendation], review: ReviewedPR,
                             store: ReviewedPRStore) async -> [UUID: InvestigationVerdict] {
            recheckedFindings.append(findings.map(\.id))
            return recheckVerdicts
        }
        func postAutomaticReview(_ findings: [PRRecommendation], verdict: GitHubService.ReviewVerdict, summary: String,
                                 review: ReviewedPR, store: ReviewedPRStore) async -> ReviewPostingCoordinator.Outcome {
            automaticPosts.append((findings.map(\.id), verdict))
            store.markRecommendationsPosted(reviewId: review.id, recommendationIds: findings.map { $0.id.uuidString },
                                            verdict: verdict.rawValue)
            return ReviewPostingCoordinator.Outcome(postedIds: findings.map(\.id), postedVerdict: verdict)
        }
        private(set) var notReadyComments: [(prNumber: String, body: String)] = []
        func postNotReadyComment(repoPath: String, prNumber: String, body: String) async -> String? {
            notReadyComments.append((prNumber, body))
            return nil
        }
        var hasSuspendedReview: Bool { suspendedReview != nil }
        func finishSuspendedReview() {
            guard let continuation = suspendedReview else { return }
            suspendedReview = nil
            continuation.resume(returning: .failure(ReviewGateError.oversized(lines: 3_000, limit: 2_000)))
        }
        func loadJournal() -> [WatcherEvent] { storedJournal }
        func saveJournal(_ events: [WatcherEvent]) async { storedJournal = events }
        func loadQueue() -> [QueuedWatchReview] { storedQueue }
        func saveQueue(_ queue: [QueuedWatchReview]) async { storedQueue = queue }
    }

    private struct Harness {
        let watcher: PRWatcher
        let environment: TestEnvironment
        let suiteName: String
        let store: ReviewedPRStore
    }

    /// Monday 2024-01-08 10:00 UTC unless `now` is given; duty days default to Monday only.
    private func makeHarness(now: Date? = nil, weekdays: Set<Int> = [2]) -> Harness {
        let suiteName = "test.watcher.env.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let moment = now ?? calendar.date(from: DateComponents(year: 2024, month: 1, day: 8, hour: 10))!
        let environment = TestEnvironment(now: moment, calendar: calendar, defaults: defaults)
        PRWatchSettings.setEnabled(true, in: defaults)
        PRWatchSettings.setPaused(false, in: defaults)
        PRWatchSettings.saveActiveWeekdays(weekdays, in: defaults)
        let store = ReviewedPRStore(
            storage: MemoryStorage(),
            reviewsDirectory: FileManager.default.temporaryDirectory.appending(path: "verdi-watcher-\(UUID())"))
        let watcher = PRWatcher(environment: environment)
        watcher.configure(store: store)
        return Harness(watcher: watcher, environment: environment, suiteName: suiteName, store: store)
    }

    private func cleanup(_ harness: Harness) {
        UserDefaults.standard.removePersistentDomain(forName: harness.suiteName)
    }

    /// Wait until the loop has finished its first check and reached its wait.
    private func awaitWait(_ environment: TestEnvironment, timeout: TimeInterval = 3) async throws {
        try await awaitWaits(environment, count: 1, timeout: timeout)
    }

    /// Wait until the loop has reached at least `count` waits.
    private func awaitWaits(_ environment: TestEnvironment, count: Int, timeout: TimeInterval = 3) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while environment.waits.count < count && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(environment.waits.count >= count, "the loop should reach its wait")
    }

    private func awaitStoredQueue(_ expected: [QueuedWatchReview], in environment: TestEnvironment) async throws {
        let deadline = Date().addingTimeInterval(2)
        while environment.storedQueue != expected && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(environment.storedQueue == expected, "queue changes should reach the injected store")
    }

    private func awaitSuspendedReview(in environment: TestEnvironment) async throws {
        let deadline = Date().addingTimeInterval(3)
        while !environment.hasSuspendedReview && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(environment.hasSuspendedReview, "the review runner should be suspended")
    }

    private func expectedNextCheck(_ environment: TestEnvironment, weekdays: Set<Int>) -> Date {
        PRWatchSettings.nextAutomaticCheck(
            after: environment.now,
            intervalMinutes: PRWatchSettings.intervalMinutes(in: environment.defaults),
            weekdays: weekdays,
            calendar: environment.calendar)
    }

    @Test("An on-duty start checks and schedules the next interval from the injected clock")
    func onDutyStartChecksAndSchedules() async throws {
        let harness = makeHarness(weekdays: [2]) // Monday
        defer { harness.watcher.stop(); harness.environment.releaseWaiter(); cleanup(harness) }

        harness.watcher.start(checkNow: true)
        try await awaitWait(harness.environment)

        #expect(harness.watcher.lastCheck == harness.environment.now)
        #expect(harness.watcher.nextCheck == expectedNextCheck(harness.environment, weekdays: [2]))
        #expect((harness.environment.waits.first ?? 0) > 0)
    }

    @Test("An off-duty start performs no check and schedules the next duty day")
    func offDutyStartSkipsCheck() async throws {
        let harness = makeHarness(weekdays: [3]) // Tuesday, now is Monday
        defer { harness.watcher.stop(); harness.environment.releaseWaiter(); cleanup(harness) }

        harness.watcher.start(checkNow: true)
        try await awaitWait(harness.environment)

        #expect(harness.watcher.lastCheck == nil, "an off-duty day must not run a check")
        #expect(harness.watcher.nextCheck == expectedNextCheck(harness.environment, weekdays: [3]))
    }

    @Test("Pause stops the loop, persists the hold and clears the next check")
    func pauseStopsLoop() async throws {
        let harness = makeHarness()
        defer { harness.environment.releaseWaiter(); cleanup(harness) }

        harness.watcher.start(checkNow: true)
        try await awaitWait(harness.environment)
        #expect(harness.watcher.isRunning)

        harness.watcher.pause()

        #expect(!harness.watcher.isRunning)
        #expect(harness.watcher.isPaused)
        #expect(harness.watcher.nextCheck == nil)
        #expect(PRWatchSettings.paused(in: harness.environment.defaults))
    }

    @Test("An interval-only restart does not check immediately while running")
    func restartViaIntervalDoesNotCheck() async throws {
        let harness = makeHarness()
        defer { harness.watcher.stop(); harness.environment.releaseWaiter(); cleanup(harness) }

        harness.watcher.start(checkNow: true)
        try await awaitWait(harness.environment)
        let waitsAfterFirstCheck = harness.environment.waits.count

        // The settings view calls restart() after an interval change; a running watcher must wait
        // one interval rather than check again, so no second check happens before the next wait.
        harness.watcher.restart()
        try await awaitWaits(harness.environment, count: waitsAfterFirstCheck + 1)

        #expect(harness.environment.waits.count == waitsAfterFirstCheck + 1,
                "restart must not add an extra check (only one new wait)")
    }

    @Test("A check that cannot read a repository says so, and a clean check clears it")
    func failedCheckIsVisible() async {
        let harness = makeHarness()
        defer { cleanup(harness) }
        harness.environment.watched = [
            ConfiguredRepository(displayName: "Demo", owner: "owner", repoName: "repo", isWatched: true)
        ]

        await harness.watcher.check()
        #expect(harness.watcher.lastCheckProblems.count == 1, "no GitHub account was found for the repository")
        #expect(harness.watcher.lastCheckProblems.first?.contains("Demo") == true)
        #expect(WatcherMenuSummary.text(queued: 0, isPaused: false, isChecking: false, nextCheck: nil,
                                        problems: harness.watcher.lastCheckProblems.count)
                == "Nothing queued · 1 repository not checked")

        harness.environment.identity = GitHubIdentity(login: "reviewer", teamSlugs: [], fetchedAt: harness.environment.now)
        await harness.watcher.check()
        #expect(harness.watcher.lastCheckProblems.isEmpty)
    }

    @Test("A paused watcher restores no queue, so nothing shows as queued with no check to run it")
    func pausedWatcherRestoresNothing() async {
        let harness = makeHarness()
        defer { cleanup(harness) }
        harness.environment.watched = [
            ConfiguredRepository(displayName: "Demo", owner: "owner", repoName: "repo", isWatched: true)
        ]
        harness.environment.storedQueue = [QueuedWatchReview(
            prNumber: "7", prTitle: "Fixture", repoPath: "owner/repo",
            prURL: URL(string: "https://github.com/owner/repo/pull/7")!, isIncremental: false)]
        PRWatchSettings.setPaused(true, in: harness.environment.defaults)

        await harness.watcher.restorePersistedQueue()

        #expect(harness.watcher.queued.isEmpty)
    }

    @Test("Restoring the queue keeps only entries for repositories still watched")
    func restoreQueueRevalidates() async throws {
        let harness = makeHarness()
        defer { cleanup(harness) }
        let item = QueuedWatchReview(
            prNumber: "7", prTitle: "Fixture", repoPath: "owner/repo",
            prURL: URL(string: "https://github.com/owner/repo/pull/7")!, isIncremental: false)
        harness.environment.storedQueue = [item]

        await harness.watcher.restorePersistedQueue()
        #expect(harness.watcher.queued.isEmpty, "an unwatched repository's queued review is dropped")

        harness.environment.watched = [
            ConfiguredRepository(displayName: "Demo", owner: "owner", repoName: "repo", isWatched: true)
        ]
        await harness.watcher.restorePersistedQueue()
        #expect(harness.watcher.queued.map(\.id) == [item.id])
    }

    @Test("Skip, skip-all and Stop remove only pending queue entries and persist the result")
    func queueActionsPersist() async throws {
        let harness = makeHarness()
        defer { harness.watcher.stop(); harness.environment.releaseWaiter(); cleanup(harness) }

        let repository = ConfiguredRepository(displayName: "Demo", owner: "owner", repoName: "repo", isWatched: true)
        harness.environment.watched = [repository]
        func item(_ number: String) -> QueuedWatchReview {
            QueuedWatchReview(
                prNumber: number, prTitle: "Fixture #\(number)", repoPath: repository.repoPath,
                prURL: URL(string: "https://github.com/owner/repo/pull/\(number)")!, isIncremental: false)
        }
        let first = item("7")
        let second = item("8")
        harness.environment.storedQueue = [first, second]
        await harness.watcher.restorePersistedQueue()
        #expect(harness.watcher.queued == [first, second])

        harness.watcher.skip(first)
        #expect(harness.watcher.queued == [second])
        try await awaitStoredQueue([second], in: harness.environment)

        harness.watcher.skipAll()
        #expect(harness.watcher.queued.isEmpty)
        try await awaitStoredQueue([], in: harness.environment)

        // Stop while an interval wait is suspended: no check starts, but the recoverable queue is
        // cleared and its empty snapshot is flushed to the injected store.
        harness.environment.storedQueue = [first, second]
        await harness.watcher.restorePersistedQueue()
        harness.watcher.start(checkNow: false)
        try await awaitWait(harness.environment)
        harness.watcher.stop()
        #expect(harness.watcher.queued.isEmpty)
        try await awaitStoredQueue([], in: harness.environment)
    }

    @Test("The per-check cap starts only its limit and leaves later PRs for the next check")
    func perCheckReviewCap() async {
        let harness = makeHarness()
        defer { harness.watcher.stop(); harness.environment.releaseWaiter(); cleanup(harness) }

        let repository = ConfiguredRepository(displayName: "Demo", owner: "owner", repoName: "repo", isWatched: true)
        harness.environment.watched = [repository]
        harness.environment.isAppActive = true // keep the check summary in the journal, not an OS notification
        harness.environment.identity = GitHubIdentity(login: "reviewer", teamSlugs: [], fetchedAt: harness.environment.now)
        harness.environment.pullRequests = (1...4).map { number in
            var item = WorkItem(
                id: "#\(number)", title: "Fixture #\(number)", source: .github, author: "author",
                createdAt: harness.environment.now, url: URL(string: "https://github.com/owner/repo/pull/\(number)")!,
                status: "open", description: nil, repoPath: repository.repoPath, serviceType: .github)
            item.headSha = "head-\(number)"
            item.reviewRequests = ["reviewer"]
            return item
        }
        harness.environment.defaults.set(true, forKey: "watch.autoReview")
        harness.environment.defaults.set(2, forKey: "watch.maxReviewsPerCheck")

        await harness.watcher.check()

        #expect(harness.environment.reviewAttempts == ["1", "2"])
        #expect(harness.watcher.log.contains { $0.contains("4 need you, 2 reviews started") })
        #expect(harness.watcher.events.filter { $0.kind == .oversized }.map(\.prNumber) == ["1", "2"])

        // The cap-deferred heads were not marked handled, while stable gate outcomes from started
        // reviews were. The next check therefore considers only the two deferred PRs.
        await harness.watcher.check()

        #expect(harness.environment.reviewAttempts == ["1", "2", "3", "4"])
        #expect(harness.watcher.events.filter { $0.kind == .oversized }.map(\.prNumber) == ["1", "2", "3", "4"])
    }

    @Test("A review you stopped is not started again, and no failure is reported")
    func stoppedReviewIsNotRetried() async {
        let harness = makeHarness()
        defer { harness.watcher.stop(); harness.environment.releaseWaiter(); cleanup(harness) }

        let repository = ConfiguredRepository(displayName: "Demo", owner: "owner", repoName: "repo", isWatched: true)
        harness.environment.watched = [repository]
        harness.environment.isAppActive = true
        harness.environment.identity = GitHubIdentity(login: "reviewer", teamSlugs: [],
                                                      fetchedAt: harness.environment.now)
        var item = WorkItem(
            id: "#1", title: "Fixture #1", source: .github, author: "author",
            createdAt: harness.environment.now, url: URL(string: "https://github.com/owner/repo/pull/1")!,
            status: "open", description: nil, repoPath: repository.repoPath, serviceType: .github)
        item.headSha = "head-1"
        item.reviewRequests = ["reviewer"]
        harness.environment.pullRequests = [item]
        harness.environment.defaults.set(true, forKey: "watch.autoReview")
        harness.environment.reviewResult = .failure(OrchestratorError.cancelled)

        await harness.watcher.check()
        await harness.watcher.check()
        await harness.watcher.check()

        #expect(harness.environment.reviewAttempts == ["1"], "Stop holds until a new push")
        #expect(harness.watcher.events.filter { $0.kind == .failed }.isEmpty)
    }

    @Test("A readiness blocker is not reviewed and is reported again only when its problems change")
    func readinessBlockerDeduplicatesBySignature() async {
        let harness = makeHarness()
        defer { harness.watcher.stop(); harness.environment.releaseWaiter(); cleanup(harness) }

        let repository = ConfiguredRepository(displayName: "Demo", owner: "owner", repoName: "repo", isWatched: true)
        harness.environment.watched = [repository]
        harness.environment.isAppActive = true
        harness.environment.identity = GitHubIdentity(login: "reviewer", teamSlugs: [], fetchedAt: harness.environment.now)
        var item = WorkItem(
            id: "#11", title: "Fixture #11", source: .github, author: "author",
            createdAt: harness.environment.now, url: URL(string: "https://github.com/owner/repo/pull/11")!,
            status: "open", description: nil, repoPath: repository.repoPath, serviceType: .github)
        item.headSha = "head-11"
        item.reviewRequests = ["reviewer"]
        harness.environment.pullRequests = [item]
        harness.environment.defaults.set(true, forKey: "watch.autoReview")

        let failingChecks = PRReadinessReport(issues: [PRReadinessIssue(kind: .failingChecks, detail: "CI failed")])
        harness.environment.readinessReports["11"] = failingChecks
        await harness.watcher.check()
        await harness.watcher.check()

        #expect(harness.environment.reviewAttempts.isEmpty)
        #expect(harness.watcher.events.filter { $0.kind == .notReady }.map(\.note) == ["CI failed"])

        harness.environment.readinessReports["11"] = PRReadinessReport(
            issues: [PRReadinessIssue(kind: .conflicts, detail: "Merge conflict")])
        await harness.watcher.check()

        #expect(harness.environment.reviewAttempts.isEmpty)
        #expect(harness.watcher.events.filter { $0.kind == .notReady }.map(\.note) == ["CI failed", "Merge conflict"])
        // The repository's own account, not the app-wide cached login, owns the ignored threads
        #expect(harness.environment.readinessLogins == ["reviewer", "reviewer", "reviewer"])
    }

    @Test("Watched authors replace the needs-me rule and skip the readiness gate; drafts and other authors wait")
    func watchedAuthorsAreReviewedAtOnce() async {
        let harness = makeHarness()
        defer { harness.watcher.stop(); harness.environment.releaseWaiter(); cleanup(harness) }

        let repository = ConfiguredRepository(displayName: "Demo", owner: "owner", repoName: "repo", isWatched: true)
        harness.environment.watched = [repository]
        harness.environment.isAppActive = true
        harness.environment.identity = GitHubIdentity(login: "reviewer", teamSlugs: [], fetchedAt: harness.environment.now)
        func item(_ number: Int, author: String, draft: Bool = false, requested: Bool = false) -> WorkItem {
            var item = WorkItem(
                id: "#\(number)", title: "Fixture #\(number)", source: .github, author: author,
                createdAt: harness.environment.now, url: URL(string: "https://github.com/owner/repo/pull/\(number)")!,
                status: "open", description: nil, repoPath: repository.repoPath, serviceType: .github)
            item.headSha = "head-\(number)"
            item.isDraft = draft
            if requested { item.reviewRequests = ["reviewer"] }
            return item
        }
        harness.environment.pullRequests = [
            item(21, author: "app/release-bot"),           // nobody asked for a review, and it is not ready
            item(22, author: "release-bot", draft: true),  // held back by its author
            item(23, author: "someone-else", requested: true),
        ]
        harness.environment.readinessReports["21"] = PRReadinessReport(
            issues: [PRReadinessIssue(kind: .failingChecks, detail: "CI failed")])
        harness.environment.defaults.set(true, forKey: "watch.autoReview")
        PRWatchSettings.setWatchedAuthors(["@Release-Bot[bot]"], in: harness.environment.defaults)

        await harness.watcher.check()

        #expect(harness.environment.reviewAttempts == ["21"])
        #expect(harness.environment.readinessLogins.isEmpty, "A watched author's PR is not asked for readiness")
        #expect(harness.watcher.events.filter { $0.kind == .notReady }.isEmpty)

        // Without authors the usual rule is back: only the PR that asks for this reviewer
        PRWatchSettings.setWatchedAuthors([], in: harness.environment.defaults)
        harness.environment.readinessReports["21"] = nil
        await harness.watcher.check()
        #expect(harness.environment.reviewAttempts == ["21", "23"])
    }

    @Test("The author rule combines with the needs-me rule, and its readiness bypass can be turned off")
    func watchedAuthorOptionsCombine() async {
        let harness = makeHarness()
        defer { harness.watcher.stop(); harness.environment.releaseWaiter(); cleanup(harness) }

        let repository = ConfiguredRepository(displayName: "Demo", owner: "owner", repoName: "repo", isWatched: true)
        harness.environment.watched = [repository]
        harness.environment.isAppActive = true
        harness.environment.identity = GitHubIdentity(login: "reviewer", teamSlugs: [], fetchedAt: harness.environment.now)
        func item(_ number: Int, author: String, requested: Bool = false) -> WorkItem {
            var item = WorkItem(
                id: "#\(number)", title: "Fixture #\(number)", source: .github, author: author,
                createdAt: harness.environment.now, url: URL(string: "https://github.com/owner/repo/pull/\(number)")!,
                status: "open", description: nil, repoPath: repository.repoPath, serviceType: .github)
            item.headSha = "head-\(number)"
            if requested { item.reviewRequests = ["reviewer"] }
            return item
        }
        harness.environment.pullRequests = [
            item(41, author: "release-bot"),                    // not ready
            item(42, author: "someone-else", requested: true),  // not ready
            item(43, author: "someone-else", requested: true),
        ]
        let notReady = PRReadinessReport(issues: [PRReadinessIssue(kind: .failingChecks, detail: "CI failed")])
        harness.environment.readinessReports["41"] = notReady
        harness.environment.readinessReports["42"] = notReady
        let defaults = harness.environment.defaults
        defaults.set(true, forKey: "watch.autoReview")
        PRWatchSettings.setWatchedAuthors(["release-bot"], in: defaults)
        defaults.set(true, forKey: "watch.authors.alsoNeedsMe")

        await harness.watcher.check()
        // The author's PR skips the gate; the other authors' PRs keep it
        #expect(harness.environment.reviewAttempts == ["41", "43"])
        #expect(harness.watcher.events.filter { $0.kind == .notReady }.map(\.prNumber) == ["42"])

        // With the bypass off, the author's next head waits like the others
        defaults.set(false, forKey: "watch.authors.skipReady")
        harness.environment.pullRequests[0].headSha = "head-41b"
        await harness.watcher.check()
        #expect(harness.environment.reviewAttempts == ["41", "43"])
        #expect(harness.watcher.events.filter { $0.kind == .notReady }.map(\.prNumber).contains("41"))
        #expect(harness.environment.notReadyComments.isEmpty, "Off by default")

        // The comment: dry run first, then once per head and set of problems, and only for the author
        defaults.set(true, forKey: "watch.notReady.comment")
        harness.environment.pullRequests[0].headSha = "head-41c"
        await harness.watcher.check()
        #expect(harness.environment.notReadyComments.isEmpty, "The dry run writes nothing")
        #expect(harness.watcher.events.last?.note == "dry run: would comment that the PR is not ready (1 reason)")

        defaults.set(false, forKey: "watch.autoPost.dryRun")
        harness.environment.pullRequests[0].headSha = "head-41d"
        await harness.watcher.check()
        await harness.watcher.check()
        #expect(harness.environment.notReadyComments.map(\.prNumber) == ["41"])
        #expect(harness.environment.notReadyComments[0].body
            == "Automated review by Verdi: this PR is not ready for review yet.\n\n- CI failed\n\n"
            + "The review starts when this is sorted. Resolve a thread, or answer in it why it does not apply and then resolve it.")

        // Pending checks alone are not worth a comment
        let pending = PRReadinessReport(issues: [PRReadinessIssue(kind: .pendingChecks, detail: "1 check pending")])
        #expect(WatcherAutoPost.authorActions(in: pending).isEmpty)
    }

    @Test("An approval waits for the review threads other people and bots left open")
    func autoPostApprovalWaitsForThreads() async throws {
        let harness = makeHarness()
        defer { harness.watcher.stop(); harness.environment.releaseWaiter(); cleanup(harness) }
        let scenario = try autoPostScenario(harness)
        let defaults = harness.environment.defaults
        defaults.set(true, forKey: "watch.autoPost")
        defaults.set(false, forKey: "watch.autoPost.dryRun")
        defaults.set(false, forKey: "watch.requireReady")
        defaults.set(true, forKey: "watch.autoPost.approve")
        try "# Review\n\nNothing to report.\n".write(
            to: harness.store.reviewFilePath(for: scenario.review), atomically: true, encoding: .utf8)
        harness.environment.readinessReports["31"] = PRReadinessReport(
            issues: [PRReadinessIssue(kind: .unresolvedThreads, detail: "2 unresolved review threads")])

        await harness.watcher.check()
        #expect(harness.environment.automaticPosts.isEmpty)
        #expect(harness.watcher.events.last?.note
            == "not posted automatically: not approved yet: 2 unresolved review threads; Verdi approves when they are resolved")

        // Same head, threads still open: the next check posts nothing and starts no review
        await harness.watcher.check()
        #expect(harness.environment.automaticPosts.isEmpty)
        #expect(harness.environment.reviewAttempts == ["31"])

        // The threads are resolved, with no new push: the approval goes out on the next check
        harness.environment.readinessReports["31"] = PRReadinessReport(issues: [])
        await harness.watcher.check()
        #expect(harness.environment.automaticPosts.map(\.verdict) == [.approve])
        #expect(harness.environment.reviewAttempts == ["31"], "No second review for the same head")
        #expect(harness.watcher.events.last?.note == "approved automatically: the open review threads are resolved")

        // Once approved, later checks do not approve again
        await harness.watcher.check()
        #expect(harness.environment.automaticPosts.count == 1)
    }

    @Test("With the wait off, the approval does not look at other reviewers' threads")
    func autoPostApprovalIgnoresThreadsWhenOff() async throws {
        let harness = makeHarness()
        defer { harness.watcher.stop(); harness.environment.releaseWaiter(); cleanup(harness) }
        let scenario = try autoPostScenario(harness)
        let defaults = harness.environment.defaults
        defaults.set(true, forKey: "watch.autoPost")
        defaults.set(false, forKey: "watch.autoPost.dryRun")
        defaults.set(false, forKey: "watch.requireReady")
        defaults.set(true, forKey: "watch.autoPost.approve")
        defaults.set(false, forKey: "watch.autoPost.waitForThreads")
        try "# Review\n\nNothing to report.\n".write(
            to: harness.store.reviewFilePath(for: scenario.review), atomically: true, encoding: .utf8)
        harness.environment.readinessReports["31"] = PRReadinessReport(
            issues: [PRReadinessIssue(kind: .unresolvedThreads, detail: "2 unresolved review threads")])

        await harness.watcher.check()
        #expect(harness.environment.automaticPosts.map(\.verdict) == [.approve])
    }

    /// A watched author's PR with a saved review of three findings, as the watcher's review returns it
    private func autoPostScenario(_ harness: Harness) throws -> (findings: [PRRecommendation], review: ReviewedPR) {
        let repository = ConfiguredRepository(displayName: "Demo", owner: "owner", repoName: "repo", isWatched: true)
        harness.environment.watched = [repository]
        harness.environment.isAppActive = true
        harness.environment.identity = GitHubIdentity(login: "reviewer", teamSlugs: [], fetchedAt: harness.environment.now)
        var item = WorkItem(
            id: "#31", title: "Fixture #31", source: .github, author: "release-bot",
            createdAt: harness.environment.now, url: URL(string: "https://github.com/owner/repo/pull/31")!,
            status: "open", description: nil, repoPath: repository.repoPath, serviceType: .github)
        item.headSha = "head-31"
        harness.environment.pullRequests = [item]
        harness.environment.defaults.set(true, forKey: "watch.autoReview")
        PRWatchSettings.setWatchedAuthors(["release-bot"], in: harness.environment.defaults)

        let findings = ["Crash", "Leak", "Style"].enumerated().map { index, title in
            PRRecommendation(file: "a.swift", line: index + 1, type: .bug, severity: .warning,
                             title: title, comment: "\(title) comment")
        }
        let review = ReviewedPR(
            prNumber: "31", prTitle: "Fixture #31", prURL: item.url, repoPath: repository.repoPath,
            author: "release-bot", reviewedAt: harness.environment.now,
            reviewFilePath: harness.store.generateReviewFilename(prNumber: "31", repoPath: repository.repoPath),
            // An older commit than the PR's head, so the watcher has a review to run
            commitSha: "head-30", postedRecommendationIds: [], usage: nil, effort: nil,
            findingOutcomes: nil, carriedRecommendationIds: nil, conversation: nil)
        let file = harness.store.reviewFilePath(for: review)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ("# Review\n\n" + RecommendationParser.serialize(findings)).write(to: file, atomically: true, encoding: .utf8)
        harness.store.add(review)
        harness.environment.reviewResult = .success(review)
        return (findings, review)
    }

    @Test("Automatic posting is off by default, and a dry run writes nothing")
    func autoPostOffAndDryRun() async throws {
        let harness = makeHarness()
        defer { harness.watcher.stop(); harness.environment.releaseWaiter(); cleanup(harness) }
        let scenario = try autoPostScenario(harness)
        harness.environment.verdicts = [scenario.findings[0].id: .confirmed]

        await harness.watcher.check()
        #expect(harness.environment.verifiedFindings.isEmpty, "Off by default: no extra check, no post")
        #expect(harness.environment.automaticPosts.isEmpty)

        // On, with the dry run that is its default
        harness.environment.defaults.set(true, forKey: "watch.autoPost")
        harness.environment.pullRequests[0].headSha = "head-31b"
        harness.environment.verdicts = [
            scenario.findings[0].id: .confirmed, scenario.findings[1].id: .confirmed, scenario.findings[2].id: .refuted,
        ]
        await harness.watcher.check()
        #expect(harness.environment.verifiedFindings.count == 1)
        #expect(harness.environment.automaticPosts.isEmpty)
        #expect(harness.watcher.events.last?.note == "dry run: would request changes with 2 confirmed findings")
    }

    @Test("Automatic posting requests changes with the confirmed findings, then approves when none is left")
    func autoPostRequestsChangesThenApproves() async throws {
        let harness = makeHarness()
        defer { harness.watcher.stop(); harness.environment.releaseWaiter(); cleanup(harness) }
        let scenario = try autoPostScenario(harness)
        let defaults = harness.environment.defaults
        defaults.set(true, forKey: "watch.autoPost")
        defaults.set(false, forKey: "watch.autoPost.dryRun")
        defaults.set(true, forKey: "watch.autoPost.approve")
        harness.environment.verdicts = [
            scenario.findings[0].id: .confirmed, scenario.findings[1].id: .confirmed, scenario.findings[2].id: .refuted,
        ]

        await harness.watcher.check()
        #expect(harness.environment.automaticPosts.map(\.verdict) == [.requestChanges])
        #expect(Set(harness.environment.automaticPosts[0].findings) == Set(scenario.findings.prefix(2).map(\.id)))
        #expect(PRWatchSettings.autoPostRounds(for: "owner/repo#31", in: defaults) == 1)
        #expect(harness.watcher.events.last?.note == "requested changes with 2 of 2 confirmed findings (round 1)")

        // The author pushed; the next review finds nothing
        let file = harness.store.reviewFilePath(for: scenario.review)
        try "# Review\n\nNothing to report.\n".write(to: file, atomically: true, encoding: .utf8)
        harness.environment.pullRequests[0].headSha = "head-31b"
        await harness.watcher.check()
        #expect(harness.environment.automaticPosts.map(\.verdict) == [.requestChanges, .approve])
        #expect(PRWatchSettings.autoPostRounds(for: "owner/repo#31", in: defaults) == 0)
        #expect(harness.watcher.events.last?.note == "approved automatically")
    }

    @Test("A push that leaves the PR's own change as it was keeps the review, unless the setting is off")
    func sameChangeKeepsTheReview() async throws {
        let harness = makeHarness()
        defer { harness.watcher.stop(); harness.environment.releaseWaiter(); cleanup(harness) }
        let scenario = try autoPostScenario(harness)
        harness.environment.sameChange = true

        await harness.watcher.check()
        #expect(harness.environment.sameChangeChecks == ["head-30>head-31"])
        #expect(harness.environment.reviewAttempts.isEmpty)
        #expect(harness.environment.automaticPosts.isEmpty)
        #expect(harness.watcher.events.last?.note == "not reviewed again: the PR's own change is the same as at head-30")
        #expect(harness.store.isReviewed(prNumber: "31", repoPath: scenario.review.repoPath)?.sameChangeThroughSha == "head-31")

        // A relaunch forgets the handled heads; the saved mark answers without another comparison
        let relaunched = PRWatcher(environment: harness.environment)
        relaunched.configure(store: harness.store)
        await relaunched.check()
        #expect(harness.environment.sameChangeChecks.count == 1)
        #expect(harness.environment.reviewAttempts.isEmpty)

        harness.environment.defaults.set(false, forKey: "watch.skipSameChange")
        harness.environment.pullRequests[0].headSha = "head-32"
        await harness.watcher.check()
        #expect(harness.environment.sameChangeChecks.count == 1)
        #expect(harness.environment.reviewAttempts == ["31"])
    }

    @Test("A kept review that was approved is approved again only when GitHub dropped the approval")
    func sameChangeRenewsTheApproval() async throws {
        let harness = makeHarness()
        defer { harness.watcher.stop(); harness.environment.releaseWaiter(); cleanup(harness) }
        let scenario = try autoPostScenario(harness)
        let defaults = harness.environment.defaults
        defaults.set(true, forKey: "watch.autoPost")
        defaults.set(false, forKey: "watch.autoPost.dryRun")
        defaults.set(true, forKey: "watch.autoPost.approve")
        harness.store.markRecommendationsPosted(
            reviewId: scenario.review.id, recommendationIds: [], verdict: GitHubService.ReviewVerdict.approve.rawValue)
        harness.environment.sameChange = true

        // The approval still counts: nothing to post
        await harness.watcher.check()
        #expect(harness.environment.automaticPosts.isEmpty)

        harness.environment.approvalStanding = false
        harness.environment.pullRequests[0].headSha = "head-32"
        await harness.watcher.check()
        #expect(harness.environment.reviewAttempts.isEmpty)
        #expect(harness.environment.automaticPosts.map(\.verdict) == [.approve])
        #expect(harness.watcher.events.last?.note
            == "not reviewed again: the PR's own change is the same as at head-30; approved again automatically")

        // Without the approval setting the approval stays with the person
        defaults.set(false, forKey: "watch.autoPost.approve")
        harness.environment.pullRequests[0].headSha = "head-33"
        await harness.watcher.check()
        #expect(harness.environment.automaticPosts.count == 1)
    }

    @Test("Two diffs make the same change when their files and their added and removed lines agree")
    func sameOwnChange() {
        func diff(context: String, hunk: String, added: String, index: String = "1111111..2222222") -> String {
            """
            diff --git a/A.swift b/A.swift
            index \(index) 100644
            --- a/A.swift
            +++ b/A.swift
            @@ \(hunk) @@
             \(context)
            -old
            +\(added)
            diff --git a/icon.png b/icon.png
            index 3333333..4444444 100644
            Binary files a/icon.png and b/icon.png differ

            """
        }
        let reviewed = diff(context: "before", hunk: "-1,2 +1,2", added: "new")
        // The base branch moved the hunk and changed the lines around it
        #expect(DeltaDiff.sameOwnChange(reviewed, diff(context: "from base", hunk: "-40,2 +44,2", added: "new", index: "9999999..2222222")))
        #expect(!DeltaDiff.sameOwnChange(reviewed, diff(context: "before", hunk: "-1,2 +1,2", added: "newer")))
        #expect(!DeltaDiff.sameOwnChange(reviewed, reviewed.replacing("3333333..4444444", with: "3333333..5555555")))
        #expect(!DeltaDiff.sameOwnChange(reviewed, reviewed + "diff --git a/B.swift b/B.swift\n--- a/B.swift\n+++ b/B.swift\n@@ -1 +1 @@\n-x\n+y\n"))
        #expect(!DeltaDiff.sameOwnChange("", ""))
    }

    @Test("Automatic posting never approves until the person turns the approval on")
    func autoPostDoesNotApproveByDefault() async throws {
        let harness = makeHarness()
        defer { harness.watcher.stop(); harness.environment.releaseWaiter(); cleanup(harness) }
        let scenario = try autoPostScenario(harness)
        let defaults = harness.environment.defaults
        defaults.set(true, forKey: "watch.autoPost")
        defaults.set(false, forKey: "watch.autoPost.dryRun")
        try "# Review\n\nNothing to report.\n".write(
            to: harness.store.reviewFilePath(for: scenario.review), atomically: true, encoding: .utf8)

        await harness.watcher.check()
        #expect(harness.environment.automaticPosts.isEmpty)
        #expect(harness.watcher.events.last?.note == "not posted automatically: no finding is left; approval is yours")
    }

    @Test("Nothing is posted automatically for a review whose provider loaded instructions the PR changes")
    func autoPostHoldsOnChangedInstructions() async throws {
        let harness = makeHarness()
        defer { harness.watcher.stop(); harness.environment.releaseWaiter(); cleanup(harness) }
        let scenario = try autoPostScenario(harness)
        let defaults = harness.environment.defaults
        defaults.set(true, forKey: "watch.autoPost")
        defaults.set(false, forKey: "watch.autoPost.dryRun")
        defaults.set(true, forKey: "watch.autoPost.approve")
        harness.environment.verdicts = [scenario.findings[0].id: .confirmed]
        let pack = ReviewContextPack(
            prNumber: "31", repoPath: "owner/repo", prURL: scenario.review.prURL, prTitle: "Fixture #31",
            changedFiles: ["AGENTS.md"], agents: [], createdAt: harness.environment.now,
            instructionWarning: "Warning: Codex loads instruction files from the checkout itself")
        try pack.encoded().write(to: harness.store.contextPackURL(for: scenario.review))

        await harness.watcher.check()
        #expect(harness.environment.automaticPosts.isEmpty)
        #expect(harness.environment.verifiedFindings.isEmpty, "No verification is paid for a post that cannot go out")
        #expect(harness.watcher.events.last?.note
            == "not posted automatically: the reviewer loaded instruction files that this PR changes; posting is yours")

        // A review whose pack carries no warning posts as before
        var clean = pack
        clean.instructionWarning = nil
        try clean.encoded().write(to: harness.store.contextPackURL(for: scenario.review))
        harness.environment.pullRequests[0].headSha = "head-31b"
        await harness.watcher.check()
        #expect(harness.environment.automaticPosts.map(\.verdict) == [.requestChanges])
    }

    @Test("Approval is off until chosen, and a stored choice is kept")
    func autoPostApproveDefault() throws {
        let suite = "verdi-tests-auto-approve-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(!PRWatchSettings.autoPostApprove(in: defaults))
        defaults.set(true, forKey: "watch.autoPost.approve")
        #expect(PRWatchSettings.autoPostApprove(in: defaults))
        defaults.set(false, forKey: "watch.autoPost.approve")
        #expect(!PRWatchSettings.autoPostApprove(in: defaults))
    }

    @Test("The automatic post plan holds for undecided findings, open earlier findings and the round limit")
    func autoPostPlan() {
        let a = UUID(), b = UUID(), c = UUID()
        func plan(_ findings: [UUID], posted: Set<UUID> = [], _ verdicts: [UUID: InvestigationVerdict] = [:],
                  rounds: Int = 0, mayApprove: Bool = true) -> WatcherAutoPost.Plan {
            WatcherAutoPost.plan(findings: findings, postedIds: posted, verdicts: verdicts,
                                 rounds: rounds, maxRounds: 3, mayApprove: mayApprove)
        }
        #expect(plan([]) == .approve)
        #expect(plan([], mayApprove: false) == .hold("no finding is left; approval is yours"))
        #expect(plan([a, b], [a: .refuted, b: .refuted]) == .approve)
        // Confirmed findings go up even when another one is undecided; only the confirmed ones
        #expect(plan([a, b, c], [a: .confirmed, b: .needsHuman, c: .refuted]) == .requestChanges([a]))
        #expect(plan([a, b], [a: .refuted, b: .needsHuman]) == .hold("1 finding could not be confirmed and needs you"))
        #expect(plan([a, b], [a: .refuted]) == .hold("1 finding could not be confirmed and needs you"))
        // A finding GitHub already has, and the review still reports, blocks the approval
        #expect(plan([a], posted: [a]) == .hold("1 earlier finding is still open"))
        #expect(plan([a, b], posted: [a], [b: .confirmed]) == .requestChanges([b]))
        #expect(plan([a], [a: .confirmed], rounds: 3)
            == .hold("the limit of 3 automatic rounds is reached; this PR needs you"))
    }

    @Test("A finding that needs a human holds the plan unless it is treated as a low finding")
    func autoPostPlanNeedsHuman() {
        let a = UUID(), b = UUID()
        func plan(_ findings: [UUID], _ verdicts: [UUID: InvestigationVerdict], needsHumanBlocks: Bool) -> WatcherAutoPost.Plan {
            WatcherAutoPost.plan(findings: findings, postedIds: [], verdicts: verdicts, rounds: 0, maxRounds: 3,
                                 mayApprove: true, needsHumanBlocks: needsHumanBlocks)
        }
        #expect(plan([a], [a: .needsHuman], needsHumanBlocks: true)
            == .hold("1 finding could not be confirmed and needs you"))
        #expect(plan([a], [a: .needsHuman], needsHumanBlocks: false) == .approve)
        #expect(plan([a, b], [a: .needsHuman, b: .refuted], needsHumanBlocks: false) == .approve)
        // A finding whose check gave no verdict still waits for the person
        #expect(plan([a, b], [a: .needsHuman], needsHumanBlocks: false)
            == .hold("1 finding could not be confirmed and needs you"))
        // It is never posted, also beside a confirmed finding
        #expect(plan([a, b], [a: .needsHuman, b: .confirmed], needsHumanBlocks: false) == .requestChanges([b]))
    }

    @Test("The needs-a-human setting holds by default, checks again once, or treats the finding as low")
    func autoPostNeedsHumanPolicy() async throws {
        let harness = makeHarness()
        defer { harness.watcher.stop(); harness.environment.releaseWaiter(); cleanup(harness) }
        let scenario = try autoPostScenario(harness)
        let defaults = harness.environment.defaults
        defaults.set(true, forKey: "watch.autoPost")
        defaults.set(false, forKey: "watch.autoPost.dryRun")
        defaults.set(true, forKey: "watch.autoPost.approve")
        let ids = scenario.findings.map(\.id)
        harness.environment.verdicts = [ids[0]: .refuted, ids[1]: .needsHuman, ids[2]: .refuted]
        #expect(PRWatchSettings.autoPostNeedsHuman(in: defaults) == .hold)

        await harness.watcher.check()
        #expect(harness.environment.recheckedFindings.isEmpty)
        #expect(harness.environment.automaticPosts.isEmpty)
        #expect(harness.watcher.events.last?.note == "not posted automatically: 1 finding could not be confirmed and needs you")

        // Check again: only the finding that needs a human, and the same answer still holds
        defaults.set(AutoPostNeedsHumanPolicy.checkAgain.rawValue, forKey: "watch.autoPost.needsHuman")
        harness.environment.recheckVerdicts = [ids[1]: .needsHuman]
        harness.environment.pullRequests[0].headSha = "head-31b"
        await harness.watcher.check()
        #expect(harness.environment.recheckedFindings == [[ids[1]]])
        #expect(harness.environment.automaticPosts.isEmpty)

        // Check again: the second answer decides
        harness.environment.recheckVerdicts = [ids[1]: .refuted]
        harness.environment.pullRequests[0].headSha = "head-31c"
        await harness.watcher.check()
        #expect(harness.environment.automaticPosts.map(\.verdict) == [.approve])
        #expect(harness.watcher.events.last?.note == "approved automatically")
    }

    @Test("A finding that needs a human, treated as low, is not posted and the approval names it")
    func autoPostNeedsHumanTreatedAsLow() async throws {
        let harness = makeHarness()
        defer { harness.watcher.stop(); harness.environment.releaseWaiter(); cleanup(harness) }
        let scenario = try autoPostScenario(harness)
        let defaults = harness.environment.defaults
        defaults.set(true, forKey: "watch.autoPost")
        defaults.set(false, forKey: "watch.autoPost.dryRun")
        defaults.set(true, forKey: "watch.autoPost.approve")
        defaults.set(AutoPostNeedsHumanPolicy.treatAsLow.rawValue, forKey: "watch.autoPost.needsHuman")
        let ids = scenario.findings.map(\.id)
        harness.environment.verdicts = [ids[0]: .refuted, ids[1]: .needsHuman, ids[2]: .refuted]

        await harness.watcher.check()
        #expect(harness.environment.recheckedFindings.isEmpty)
        #expect(harness.environment.automaticPosts.map(\.verdict) == [.approve])
        #expect(harness.environment.automaticPosts[0].findings.isEmpty)
        #expect(harness.watcher.events.last?.note
            == "approved automatically; 1 finding that needs a human was not posted")
    }

    @Test("Findings below the blocking severity are comments: they do not block and do not hold the approval")
    func autoPostPlanBelowBlockingSeverity() {
        let high = UUID(), low = UUID(), low2 = UUID()
        func plan(_ findings: [UUID], posted: Set<UUID> = [], _ verdicts: [UUID: InvestigationVerdict] = [:],
                  rounds: Int = 0, mayApprove: Bool = true) -> WatcherAutoPost.Plan {
            WatcherAutoPost.plan(findings: findings, postedIds: posted, verdicts: verdicts,
                                 rounds: rounds, maxRounds: 3, mayApprove: mayApprove, blocking: [high])
        }
        #expect(plan([low], [low: .confirmed]) == .comment([low], approve: true))
        #expect(plan([low], [low: .confirmed], mayApprove: false) == .comment([low], approve: false))
        // The round limit is about requests for changes only
        #expect(plan([low], [low: .confirmed], rounds: 3) == .comment([low], approve: true))
        // One blocking finding makes the whole review a request for changes
        #expect(plan([high, low], [high: .confirmed, low: .confirmed]) == .requestChanges([high, low]))
        // A blocking finding that is undecided or still open keeps the approval back
        #expect(plan([high, low], [low: .confirmed]) == .comment([low], approve: false))
        #expect(plan([high, low], posted: [high], [low: .confirmed]) == .comment([low], approve: false))
        // A low finding that is posted, or not confirmed, holds nothing back
        #expect(plan([low], posted: [low]) == .approve)
        #expect(plan([low, low2], posted: [low], [low2: .needsHuman]) == .approve)

        let review = ReviewedPR(
            prNumber: "1", prTitle: "Fixture", prURL: URL(string: "https://github.com/owner/repo/pull/1")!, repoPath: "/tmp/repo",
            author: "release-bot", reviewedAt: Date(timeIntervalSince1970: 0), reviewFilePath: "review.md",
            commitSha: "abcdef1234", postedRecommendationIds: [], usage: nil, effort: nil,
            findingOutcomes: nil, carriedRecommendationIds: nil, conversation: nil)
        #expect(WatcherAutoPost.summary(for: .comment([low], approve: true), review: review, signature: "Automatic review by the team bot")
            == "Automatic review by the team bot at `abcdef1`: 1 finding, each confirmed by a second check. None of them blocks this PR.")
    }

    @Test("Author logins parse from free text and match every way GitHub names a bot")
    func watchedAuthorParsing() {
        #expect(PRWatchSettings.parseAuthors(" @octocat, release-bot\nOctoCat;  ") == ["octocat", "release-bot"])
        #expect(PRWatchSettings.parseAuthors("   ").isEmpty)
        let authors = ["release-bot"]
        #expect(PRWatchSettings.isWatchedAuthor("release-bot[bot]", in: authors))
        #expect(PRWatchSettings.isWatchedAuthor("app/Release-Bot", in: authors))
        #expect(!PRWatchSettings.isWatchedAuthor("release-bot-2", in: authors))
        #expect(!PRWatchSettings.isWatchedAuthor("", in: authors))
    }

    @Test("Notify-only mode records each head once without starting a review")
    func notifyOnlySuppressesDuplicateHead() async {
        let harness = makeHarness()
        defer { harness.watcher.stop(); harness.environment.releaseWaiter(); cleanup(harness) }

        let repository = ConfiguredRepository(displayName: "Demo", owner: "owner", repoName: "repo", isWatched: true)
        harness.environment.watched = [repository]
        harness.environment.isAppActive = true
        harness.environment.identity = GitHubIdentity(login: "reviewer", teamSlugs: [], fetchedAt: harness.environment.now)
        var item = WorkItem(
            id: "#12", title: "Fixture #12", source: .github, author: "author",
            createdAt: harness.environment.now, url: URL(string: "https://github.com/owner/repo/pull/12")!,
            status: "open", description: nil, repoPath: repository.repoPath, serviceType: .github)
        item.headSha = "head-12"
        item.reviewRequests = ["reviewer"]
        harness.environment.pullRequests = [item]
        harness.environment.defaults.set(false, forKey: "watch.autoReview")

        await harness.watcher.check()
        await harness.watcher.check()

        #expect(harness.environment.reviewAttempts.isEmpty)
        #expect(harness.watcher.events.filter { $0.kind == .needsYou }.map(\.prNumber) == ["12"])
    }

    @Test("An explicit check runs while the automatic watcher is paused")
    func explicitCheckWhilePaused() async {
        let harness = makeHarness()
        defer { harness.watcher.stop(); harness.environment.releaseWaiter(); cleanup(harness) }

        let repository = ConfiguredRepository(displayName: "Demo", owner: "owner", repoName: "repo", isWatched: true)
        harness.environment.watched = [repository]
        harness.environment.isAppActive = true
        harness.environment.identity = GitHubIdentity(login: "reviewer", teamSlugs: [], fetchedAt: harness.environment.now)
        var item = WorkItem(
            id: "#13", title: "Fixture #13", source: .github, author: "author",
            createdAt: harness.environment.now, url: URL(string: "https://github.com/owner/repo/pull/13")!,
            status: "open", description: nil, repoPath: repository.repoPath, serviceType: .github)
        item.headSha = "head-13"
        item.reviewRequests = ["reviewer"]
        harness.environment.pullRequests = [item]
        harness.environment.defaults.set(true, forKey: "watch.autoReview")
        harness.watcher.pause()

        #expect(harness.watcher.isPaused)
        await harness.watcher.check() // Settings → Watch's Check now action calls this directly.

        #expect(harness.watcher.isPaused, "a one-off check must not resume automatic polling")
        #expect(harness.environment.reviewAttempts == ["13"])
    }

    @Test("Pause lets an active review finish and defers pending PRs to the next check")
    func pauseDuringReviewDefersPendingWork() async throws {
        let harness = makeHarness()
        defer {
            harness.watcher.stop()
            harness.environment.releaseWaiter()
            harness.environment.finishSuspendedReview()
            cleanup(harness)
        }

        let repository = ConfiguredRepository(displayName: "Demo", owner: "owner", repoName: "repo", isWatched: true)
        harness.environment.watched = [repository]
        harness.environment.isAppActive = true
        harness.environment.identity = GitHubIdentity(login: "reviewer", teamSlugs: [], fetchedAt: harness.environment.now)
        harness.environment.pullRequests = (21...22).map { number in
            var item = WorkItem(
                id: "#\(number)", title: "Fixture #\(number)", source: .github, author: "author",
                createdAt: harness.environment.now, url: URL(string: "https://github.com/owner/repo/pull/\(number)")!,
                status: "open", description: nil, repoPath: repository.repoPath, serviceType: .github)
            item.headSha = "head-\(number)"
            item.reviewRequests = ["reviewer"]
            return item
        }
        harness.environment.defaults.set(true, forKey: "watch.autoReview")
        harness.environment.defaults.set(3, forKey: "watch.maxReviewsPerCheck")
        harness.environment.suspendNextReview = true

        let check = Task { await harness.watcher.check() }
        try await awaitSuspendedReview(in: harness.environment)
        #expect(harness.environment.reviewAttempts == ["21"])
        #expect(harness.watcher.queued.map(\.prNumber) == ["22"])

        harness.watcher.pause()
        #expect(harness.watcher.isPaused)
        #expect(harness.watcher.queued.isEmpty, "pause drops pending work but does not cancel the active review")
        harness.environment.finishSuspendedReview()
        await check.value

        #expect(harness.environment.reviewAttempts == ["21"], "the active review should finish; queued PR #22 should not start")
        #expect(harness.watcher.events.filter { $0.kind == .oversized }.map(\.prNumber) == ["21"])
        #expect(harness.watcher.isPaused, "finishing the active review must not resume polling")

        // The aborted head was deliberately left unhandled, so an explicit next check can retry it.
        await harness.watcher.check()
        #expect(harness.environment.reviewAttempts == ["21", "22"])
    }
}

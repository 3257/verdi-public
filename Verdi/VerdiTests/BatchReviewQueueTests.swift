import Testing
import Foundation
@testable import Verdi

// MARK: - BatchReviewStatus Tests

@Suite("BatchReviewStatus Tests")
struct BatchReviewStatusTests {

    @Test("isPending returns true only for pending status")
    func isPendingReturnsCorrectValue() {
        #expect(BatchReviewStatus.pending.isPending == true)
        #expect(BatchReviewStatus.inProgress.isPending == false)
        #expect(BatchReviewStatus.completed.isPending == false)
        #expect(BatchReviewStatus.failed("error").isPending == false)
    }

    @Test("isInProgress returns true only for inProgress status")
    func isInProgressReturnsCorrectValue() {
        #expect(BatchReviewStatus.pending.isInProgress == false)
        #expect(BatchReviewStatus.inProgress.isInProgress == true)
        #expect(BatchReviewStatus.completed.isInProgress == false)
        #expect(BatchReviewStatus.failed("error").isInProgress == false)
    }

    @Test("isCompleted returns true only for completed status")
    func isCompletedReturnsCorrectValue() {
        #expect(BatchReviewStatus.pending.isCompleted == false)
        #expect(BatchReviewStatus.inProgress.isCompleted == false)
        #expect(BatchReviewStatus.completed.isCompleted == true)
        #expect(BatchReviewStatus.failed("error").isCompleted == false)
    }

    @Test("isFailed returns true only for failed status")
    func isFailedReturnsCorrectValue() {
        #expect(BatchReviewStatus.pending.isFailed == false)
        #expect(BatchReviewStatus.inProgress.isFailed == false)
        #expect(BatchReviewStatus.completed.isFailed == false)
        #expect(BatchReviewStatus.failed("error").isFailed == true)
    }

    @Test("isFinished returns true for completed and failed")
    func isFinishedReturnsCorrectValue() {
        #expect(BatchReviewStatus.pending.isFinished == false)
        #expect(BatchReviewStatus.inProgress.isFinished == false)
        #expect(BatchReviewStatus.completed.isFinished == true)
        #expect(BatchReviewStatus.failed("error").isFinished == true)
    }

    @Test("Failed status preserves error message")
    func failedStatusPreservesErrorMessage() {
        let status = BatchReviewStatus.failed("Test error message")
        if case .failed(let message) = status {
            #expect(message == "Test error message")
        } else {
            Issue.record("Expected failed status")
        }
    }

    @Test("Statuses are equatable")
    func statusesAreEquatable() {
        #expect(BatchReviewStatus.pending == BatchReviewStatus.pending)
        #expect(BatchReviewStatus.inProgress == BatchReviewStatus.inProgress)
        #expect(BatchReviewStatus.completed == BatchReviewStatus.completed)
        #expect(BatchReviewStatus.failed("error") == BatchReviewStatus.failed("error"))
        #expect(BatchReviewStatus.failed("error1") != BatchReviewStatus.failed("error2"))
        #expect(BatchReviewStatus.pending != BatchReviewStatus.completed)
    }
}

// MARK: - QueuedReview Tests

@Suite("QueuedReview Tests")
struct QueuedReviewTests {

    private func createTestWorkItem(
        id: String = "#123",
        title: String = "Test PR",
        author: String = "testuser",
        repoPath: String = "example-org/sample-ios"
    ) -> WorkItem {
        WorkItem(
            id: id,
            title: title,
            source: .github,
            author: author,
            createdAt: Date(),
            url: URL(string: "https://github.com/test/repo/pull/123")!,
            status: "open",
            description: nil,
            repoPath: repoPath
        )
    }

    @Test("Creates QueuedReview from WorkItem")
    func createsFromWorkItem() {
        let workItem = createTestWorkItem(id: "#456", title: "My PR", author: "dev1", repoPath: "example-org/sample-android")

        let review = QueuedReview(from: workItem)

        #expect(review.prNumber == "456")
        #expect(review.prTitle == "My PR")
        #expect(review.author == "dev1")
        #expect(review.repoPath == "example-org/sample-android")
        #expect(review.status == .pending)
    }

    @Test("Strips hash from PR number")
    func stripsHashFromPRNumber() {
        let workItem = createTestWorkItem(id: "#789")

        let review = QueuedReview(from: workItem)

        #expect(review.prNumber == "789")
    }

    @Test("Handles PR number without hash")
    func handlesPRNumberWithoutHash() {
        let workItem = createTestWorkItem(id: "999")

        let review = QueuedReview(from: workItem)

        #expect(review.prNumber == "999")
    }

    @Test("Generates unique ID from PR number and repo")
    func generatesUniqueId() {
        let iosWorkItem = createTestWorkItem(id: "#100", repoPath: "example-org/sample-ios")
        let androidWorkItem = createTestWorkItem(id: "#100", repoPath: "example-org/sample-android")

        let iosReview = QueuedReview(from: iosWorkItem)
        let androidReview = QueuedReview(from: androidWorkItem)

        #expect(iosReview.id == "100-example-org/sample-ios")
        #expect(androidReview.id == "100-example-org/sample-android")
        #expect(iosReview.id != androidReview.id)
    }

    @Test("Creates QueuedReview with direct initializer")
    func createsWithDirectInitializer() {
        let review = QueuedReview(
            prNumber: "555",
            prTitle: "Direct PR",
            prURL: URL(string: "https://github.com/test/repo/pull/555")!,
            repoPath: "example-org/sample-ios",
            author: "directuser"
        )

        #expect(review.prNumber == "555")
        #expect(review.prTitle == "Direct PR")
        #expect(review.author == "directuser")
        #expect(review.repoPath == "example-org/sample-ios")
        #expect(review.id == "555-example-org/sample-ios")
    }

    @Test("Default status is pending")
    func defaultStatusIsPending() {
        let review = QueuedReview(
            prNumber: "1",
            prTitle: "Test",
            prURL: URL(string: "https://example.com")!,
            repoPath: "example-org/sample-ios",
            author: "user"
        )

        #expect(review.status == .pending)
    }

    @Test("QueuedReview is identifiable")
    func isIdentifiable() {
        let review1 = QueuedReview(from: createTestWorkItem(id: "#1", repoPath: "test/repo"))
        let review2 = QueuedReview(from: createTestWorkItem(id: "#1", repoPath: "test/repo"))
        let review3 = QueuedReview(from: createTestWorkItem(id: "#2", repoPath: "test/repo"))

        #expect(review1.id == review2.id)
        #expect(review1.id != review3.id)
    }

    @Test("QueuedReview is equatable")
    func isEquatable() {
        var review1 = QueuedReview(from: createTestWorkItem(id: "#1", repoPath: "test/repo"))
        var review2 = QueuedReview(from: createTestWorkItem(id: "#1", repoPath: "test/repo"))

        #expect(review1 == review2)

        review1.status = .completed
        #expect(review1 != review2)

        review2.status = .completed
        #expect(review1 == review2)
    }
}

// MARK: - BatchReviewQueue Tests

@Suite("BatchReviewQueue Tests")
@MainActor
struct BatchReviewQueueTests {

    private func createTestWorkItem(
        id: String = "#123",
        title: String = "Test PR",
        author: String = "testuser",
        repoPath: String = "example-org/sample-ios"
    ) -> WorkItem {
        WorkItem(
            id: id,
            title: title,
            source: .github,
            author: author,
            createdAt: Date(),
            url: URL(string: "https://github.com/test/repo/pull/\(id.replacingOccurrences(of: "#", with: ""))")!,
            status: "open",
            description: nil,
            repoPath: repoPath
        )
    }

    // MARK: - Initial State Tests

    @Test("Queue starts empty")
    func queueStartsEmpty() {
        let queue = BatchReviewQueue()

        #expect(queue.isEmpty == true)
        #expect(queue.totalCount == 0)
        #expect(queue.pendingCount == 0)
        #expect(queue.completedCount == 0)
        #expect(queue.failedCount == 0)
        #expect(queue.finishedCount == 0)
        #expect(queue.isProcessing == false)
        #expect(queue.isFinished == false)
        #expect(queue.currentReview == nil)
    }

    // MARK: - Count Computed Properties Tests

    @Test("Count properties return correct values")
    func countPropertiesReturnCorrectValues() {
        let queue = BatchReviewQueue()

        // Simulate adding items with different statuses
        // We can't easily test this without mocking since enqueue starts processing
        // But we can test the computed properties work correctly
        #expect(queue.pendingCount == 0)
        #expect(queue.inProgressCount == 0)
        #expect(queue.completedCount == 0)
        #expect(queue.failedCount == 0)
    }

    // MARK: - isFinished Tests

    @Test("isFinished is false when queue is empty")
    func isFinishedFalseWhenEmpty() {
        let queue = BatchReviewQueue()

        #expect(queue.isFinished == false)
    }

    // MARK: - Clear Tests

    @Test("Clear removes all items when not processing")
    func clearRemovesAllItems() {
        let queue = BatchReviewQueue()
        // Note: We can't easily add items without triggering processing
        // but we can verify clear works on empty queue
        queue.clear()

        #expect(queue.isEmpty == true)
    }

    @Test("ClearFinished removes only finished items")
    func clearFinishedRemovesOnlyFinishedItems() {
        let queue = BatchReviewQueue()
        // Verify the method exists and doesn't crash on empty queue
        queue.clearFinished()

        #expect(queue.isEmpty == true)
    }

    // MARK: - Cancel Tests

    @Test("Cancel sets shouldCancel flag")
    func cancelSetsShouldCancelFlag() {
        let queue = BatchReviewQueue()

        queue.cancel()

        // The shouldCancel flag is private, but cancel shouldn't crash
        // and isProcessing should still be false since we never started
        #expect(queue.isProcessing == false)
    }
}

// MARK: - Selection Logic Tests

/// Tests for selection logic that would be in a view model or similar
@Suite("Batch Selection Logic Tests")
struct BatchSelectionLogicTests {

    private func createTestWorkItems() -> [WorkItem] {
        [
            WorkItem(id: "#1", title: "PR 1", source: .github, author: "user1", createdAt: Date(), url: URL(string: "https://example.com/1")!, status: "open", description: nil, repoPath: "example-org/sample-ios"),
            WorkItem(id: "#2", title: "PR 2", source: .github, author: "user2", createdAt: Date(), url: URL(string: "https://example.com/2")!, status: "open", description: nil, repoPath: "example-org/sample-android"),
            WorkItem(id: "#3", title: "PR 3", source: .github, author: "user3", createdAt: Date(), url: URL(string: "https://example.com/3")!, status: "closed", description: nil),
        ]
    }

    @Test("Can identify GitHub PRs for batch review")
    func canIdentifyGitHubPRsForBatchReview() {
        let items = createTestWorkItems()

        let batchReviewable = items.filter { $0.source == .github && $0.repoPath != nil }

        #expect(batchReviewable.count == 2)
        #expect(batchReviewable.allSatisfy { $0.source == .github })
    }

    @Test("Items without repoPath are not batch reviewable")
    func itemsWithoutRepoPathNotBatchReviewable() {
        let items = createTestWorkItems()

        let nonReviewable = items.filter { $0.repoPath == nil }

        #expect(nonReviewable.count == 1)
        #expect(nonReviewable.first?.id == "#3")
    }

    @Test("Selection set tracks selected items")
    func selectionSetTracksSelectedItems() {
        var selectedIds: Set<String> = []

        selectedIds.insert("#1")
        selectedIds.insert("#2")

        #expect(selectedIds.contains("#1"))
        #expect(selectedIds.contains("#2"))
        #expect(!selectedIds.contains("#3"))

        selectedIds.remove("#1")

        #expect(!selectedIds.contains("#1"))
        #expect(selectedIds.count == 1)
    }

    @Test("Selection identity keeps matching PR numbers from separate repositories distinct")
    func selectionIdentityIncludesRepository() {
        let ios = WorkItem(id: "#42", title: "iOS", source: .github, author: "a", createdAt: Date(), url: URL(string: "https://example.com/ios/42")!, status: "open", description: nil, repoPath: "example/ios")
        let android = WorkItem(id: "#42", title: "Android", source: .github, author: "b", createdAt: Date(), url: URL(string: "https://example.com/android/42")!, status: "open", description: nil, repoPath: "example/android")

        let selected = Set([ios.selectionIdentity])
        #expect(ios.selectionIdentity != android.selectionIdentity)
        #expect(selected.contains(ios.selectionIdentity))
        #expect(!selected.contains(android.selectionIdentity))
    }

    @Test("Toggle selection adds and removes items")
    func toggleSelectionAddsAndRemovesItems() {
        var selectedIds: Set<String> = []

        // Toggle on
        if selectedIds.contains("#1") {
            selectedIds.remove("#1")
        } else {
            selectedIds.insert("#1")
        }

        #expect(selectedIds.contains("#1"))

        // Toggle off
        if selectedIds.contains("#1") {
            selectedIds.remove("#1")
        } else {
            selectedIds.insert("#1")
        }

        #expect(!selectedIds.contains("#1"))
    }

    @Test("Select all adds all filtered items")
    func selectAllAddsAllFilteredItems() {
        let items = createTestWorkItems()
        var selectedIds: Set<String> = []

        for item in items {
            selectedIds.insert(item.id)
        }

        #expect(selectedIds.count == 3)
        #expect(items.allSatisfy { selectedIds.contains($0.id) })
    }

    @Test("Deselect all clears selection")
    func deselectAllClearsSelection() {
        var selectedIds: Set<String> = ["#1", "#2", "#3"]

        selectedIds.removeAll()

        #expect(selectedIds.isEmpty)
    }

    @Test("Filter selection by batch reviewable items")
    func filterSelectionByBatchReviewableItems() {
        let items = createTestWorkItems()
        let selectedIds: Set<String> = ["#1", "#2", "#3"]

        let reviewableSelected = items
            .filter { selectedIds.contains($0.id) }
            .filter { $0.source == .github && $0.repoPath != nil }

        #expect(reviewableSelected.count == 2)
        #expect(reviewableSelected.contains { $0.id == "#1" })
        #expect(reviewableSelected.contains { $0.id == "#2" })
        #expect(!reviewableSelected.contains { $0.id == "#3" })
    }
}

// MARK: - Queue totals and summary

@Suite("Batch Review Queue Summary")
@MainActor
struct BatchReviewQueueSummaryTests {
    private func queued(_ number: String) -> QueuedReview {
        QueuedReview(
            prNumber: number, prTitle: "PR #\(number)",
            prURL: URL(string: "https://github.com/owner/repo/pull/\(number)")!,
            repoPath: "owner/repo", author: "user")
    }

    @Test("outcomeSummary reports only the outcomes that happened")
    func outcomeSummaryReportsTotals() {
        let queue = BatchReviewQueue()
        queue.replaceForTesting([queued("1"), queued("2"), queued("3"), queued("4"), queued("5")])
        queue.setStatusForTesting(at: 0, .completed)
        queue.setStatusForTesting(at: 1, .completed)
        queue.setStatusForTesting(at: 2, .skipped("not ready"))
        queue.setStatusForTesting(at: 3, .failed("boom"))

        #expect(queue.completedCount == 2)
        #expect(queue.skippedCount == 1)
        #expect(queue.failedCount == 1)
        #expect(queue.pendingCount == 1)
        #expect(queue.outcomeSummary == "2 reviewed · 1 skipped · 1 failed")
        #expect(queue.finishedCount == 4)
        #expect(!queue.isFinished, "a pending entry keeps the run unfinished")
    }

    @Test("A queue whose entries all finished is finished")
    func fullyFinishedQueue() {
        let queue = BatchReviewQueue()
        queue.replaceForTesting([queued("1"), queued("2")])
        queue.setStatusForTesting(at: 0, .completed)
        queue.setStatusForTesting(at: 1, .skipped("too large"))

        #expect(queue.isFinished)
        #expect(queue.outcomeSummary == "1 reviewed · 1 skipped")
    }

    @Test("Cancel settles the PRs that had not started, so a later enqueue reviews only its own")
    func cancelSettlesPending() {
        let queue = BatchReviewQueue()
        queue.replaceForTesting([queued("1"), queued("2"), queued("3")])
        queue.setProcessingForTesting(true)
        queue.setStatusForTesting(at: 0, .completed)

        queue.cancel()

        #expect(queue.pendingCount == 0)
        #expect(queue.skippedCount == 2)
        #expect(queue.completedCount == 1, "a finished review keeps its result")
        #expect(queue.isFinished)
    }

    @Test("Progress status text tracks pending, running and finished runs")
    func progressStatusText() {
        let queue = BatchReviewQueue()
        queue.replaceForTesting([queued("1"), queued("2"), queued("3")])
        #expect(queue.progressStatusText == "3 reviews pending")

        queue.setProcessingForTesting(true)
        queue.setStatusForTesting(at: 0, .inProgress)
        #expect(queue.progressStatusText == "Reviewing 1 of 3")

        queue.setStatusForTesting(at: 0, .completed)
        queue.setStatusForTesting(at: 1, .completed)
        queue.setStatusForTesting(at: 2, .completed)
        queue.setProcessingForTesting(false)
        #expect(queue.progressStatusText == "All 3 reviews completed")

        let mixed = BatchReviewQueue()
        mixed.replaceForTesting([queued("1"), queued("2"), queued("3")])
        mixed.setStatusForTesting(at: 0, .completed)
        mixed.setStatusForTesting(at: 1, .skipped("too large"))
        mixed.setStatusForTesting(at: 2, .failed("boom"))
        #expect(mixed.progressStatusText == "1 reviewed · 1 skipped · 1 failed")
    }

    @Test("clearFinished keeps pending and in-progress entries")
    func clearFinishedKeepsActiveEntries() {
        let queue = BatchReviewQueue()
        queue.replaceForTesting([queued("1"), queued("2"), queued("3")])
        queue.setStatusForTesting(at: 0, .completed)
        queue.setStatusForTesting(at: 1, .inProgress)
        queue.setStatusForTesting(at: 2, .failed("boom"))

        queue.clearFinished()

        #expect(queue.queue.map(\.prNumber) == ["2"])
        #expect(queue.totalCount == 1)
    }
}

// MARK: - Scheduling, concurrency and skip reasons

/// Tracks how many fake reviews ran at once, overall and per repository.
actor BatchRunLog {
    private var active = 0
    private var activeByRepo: [String: Int] = [:]
    private(set) var started: [String] = []
    private(set) var maxConcurrent = 0
    private(set) var maxPerRepo: [String: Int] = [:]

    func begin(_ id: String, repo: String) {
        started.append(id)
        active += 1
        maxConcurrent = max(maxConcurrent, active)
        let perRepo = (activeByRepo[repo] ?? 0) + 1
        activeByRepo[repo] = perRepo
        maxPerRepo[repo] = max(maxPerRepo[repo] ?? 0, perRepo)
    }

    func end(repo: String) {
        active -= 1
        activeByRepo[repo, default: 0] -= 1
    }

    func snapshot() -> (started: [String], maxConcurrent: Int, maxPerRepo: [String: Int]) {
        (started, maxConcurrent, maxPerRepo)
    }
}

@Suite("Batch Review Scheduling")
@MainActor
struct BatchReviewSchedulingTests {
    final class InMemoryStorage: StorageProvider, @unchecked Sendable {
        var storedData: Data?
        func load() throws -> Data? { storedData }
        func save(_ data: Data) throws { storedData = data }
    }

    private func store() -> ReviewedPRStore {
        ReviewedPRStore(
            storage: InMemoryStorage(),
            reviewsDirectory: FileManager.default.temporaryDirectory.appending(path: "batch-\(UUID().uuidString)")
        )
    }

    private func item(_ number: String, repo: String = "fixture/batch") -> WorkItem {
        WorkItem(
            id: "#\(number)", title: "PR #\(number)", source: .github, author: "user",
            createdAt: Date(), url: URL(string: "https://github.com/\(repo)/pull/\(number)")!,
            status: "open", description: nil, repoPath: repo
        )
    }

    private func waitUntilIdle(_ queue: BatchReviewQueue, timeout: Duration = .seconds(5)) async {
        let deadline = ContinuousClock.now + timeout
        while queue.isProcessing && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test("The scheduler never runs more than the configured ceiling and reports final totals")
    func respectsConcurrencyCeiling() async {
        let log = BatchRunLog()
        let runner: BatchReviewQueue.ReviewRunner = { review, _ in
            await log.begin(review.id, repo: review.repoPath)
            try? await Task.sleep(for: .milliseconds(60))
            await log.end(repo: review.repoPath)
            return .success(())
        }
        let queue = BatchReviewQueue(
            reviewRunner: runner, concurrencyLimit: 2, repositoryConcurrencyLimit: { _ in 2 }
        )

        queue.enqueue((1...4).map { item("\($0)") }, store: store())
        await waitUntilIdle(queue)

        let snapshot = await log.snapshot()
        #expect(snapshot.started.count == 4)
        #expect(snapshot.maxConcurrent == 2, "two at a time, never all four")
        #expect(queue.completedCount == 4)
        #expect(queue.pendingCount == 0)
        #expect(queue.outcomeSummary == "4 reviewed")
    }

    @Test("A per-repository cap is honoured below the app-wide ceiling")
    func perRepositoryCapWins() async {
        let log = BatchRunLog()
        let runner: BatchReviewQueue.ReviewRunner = { review, _ in
            await log.begin(review.id, repo: review.repoPath)
            try? await Task.sleep(for: .milliseconds(40))
            await log.end(repo: review.repoPath)
            return .success(())
        }
        let queue = BatchReviewQueue(
            reviewRunner: runner, concurrencyLimit: 4,
            repositoryConcurrencyLimit: { path in path == "fixture/slow" ? 1 : 4 }
        )

        queue.enqueue(
            [item("1", repo: "fixture/slow"), item("2", repo: "fixture/slow"), item("3", repo: "fixture/fast")],
            store: store()
        )
        await waitUntilIdle(queue)

        let snapshot = await log.snapshot()
        #expect(snapshot.started.count == 3)
        #expect(snapshot.maxPerRepo["fixture/slow"] == 1, "the repository's lower cap holds")
        #expect(queue.completedCount == 3)
    }

    @Test("Cancel stops the scheduler from starting more reviews")
    func cancelStopsScheduling() async {
        let log = BatchRunLog()
        let runner: BatchReviewQueue.ReviewRunner = { review, _ in
            await log.begin(review.id, repo: review.repoPath)
            try? await Task.sleep(for: .milliseconds(60))
            await log.end(repo: review.repoPath)
            return .success(())
        }
        let queue = BatchReviewQueue(
            reviewRunner: runner, concurrencyLimit: 1, repositoryConcurrencyLimit: { _ in 1 }
        )

        queue.enqueue((1...3).map { item("\($0)") }, store: store())
        var started = await log.snapshot().started
        while started.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
            started = await log.snapshot().started
        }
        queue.cancel()
        await waitUntilIdle(queue)

        #expect(await log.snapshot().started.count == 1, "cancel stops new reviews from starting")
        #expect(queue.completedCount == 1)
        #expect(queue.pendingCount == 0, "a later enqueue must not run the cancelled reviews")
        #expect(queue.skippedCount == 2, "the reviews that never started are settled as skipped")
    }

    @Test("Gate outcomes become skip reasons; other failures stay failures")
    func statusMappings() {
        #expect(BatchReviewQueue.status(for: ReviewGateError.oversized(lines: 4200, limit: 3000))
            == .skipped("4200 changed lines, above the 3000-line limit. Review it on its own to confirm."))
        #expect(BatchReviewQueue.status(for: ReviewGateError.notReady(issues: ["CI failing", "Draft"]))
            == .skipped("Not ready: CI failing · Draft"))
        #expect(BatchReviewQueue.status(for: ReviewGateError.noNewCommits(sha: "0123456789abcdef"))
            == .skipped("No new commits since the last review (0123456)."))
        #expect(BatchReviewQueue.status(for: ReviewGateError.alreadyRunning)
            == .skipped("A review of this PR is already running."))
        #expect(BatchReviewQueue.status(for: OrchestratorError.cancelled) == .failed("Stopped by user"))
    }

    @Test("Stop cancels the running review's process, never a pending one")
    func stopOnlyRunning() {
        let queue = BatchReviewQueue()
        let repo = "fixture/stop"
        let running = QueuedReview(prNumber: "1", prTitle: "One",
                                   prURL: URL(string: "https://github.com/\(repo)/pull/1")!,
                                   repoPath: repo, author: "user")
        let pending = QueuedReview(prNumber: "2", prTitle: "Two",
                                   prURL: URL(string: "https://github.com/\(repo)/pull/2")!,
                                   repoPath: repo, author: "user")
        queue.replaceForTesting([running, pending])
        queue.setStatusForTesting(at: 0, .inProgress)
        let key = ReviewProcessRegistry.key(prNumber: "1", repoPath: repo)
        defer { ReviewProcessRegistry.shared.finish(key) }

        queue.stop(reviewId: pending.id)
        #expect(!ReviewProcessRegistry.shared.isCancelled(key), "a pending review has no process to stop")

        queue.stop(reviewId: running.id)
        #expect(ReviewProcessRegistry.shared.isCancelled(key))
    }
}

@Suite("Batch reviews that ended before they started")
@MainActor
struct BatchReviewOutcomeVisibilityTests {
    private func queued(_ number: String) -> QueuedReview {
        QueuedReview(
            prNumber: number, prTitle: "PR #\(number)",
            prURL: URL(string: "https://github.com/fixture/batch/pull/\(number)")!,
            repoPath: "fixture/batch", author: "user")
    }

    private func store() -> ReviewedPRStore {
        ReviewedPRStore(
            storage: BatchReviewSchedulingTests.InMemoryStorage(),
            reviewsDirectory: FileManager.default.temporaryDirectory.appending(path: "batch-\(UUID().uuidString)")
        )
    }

    private func waitUntilIdle(_ queue: BatchReviewQueue) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while queue.isProcessing && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test("The In progress panel lists every batch review that has no progress of its own")
    func rowsCoverUntrackedStates() {
        var waiting = queued("1"), preparing = queued("2"), running = queued("3")
        var skipped = queued("4"), failedEarly = queued("5"), failedInReview = queued("6"), done = queued("7")
        waiting.status = .pending
        preparing.status = .inProgress
        running.status = .inProgress
        skipped.status = .skipped("2400 changed lines, above the 2000-line limit.")
        failedEarly.status = .failed("Stopped by user")
        failedInReview.status = .failed("Provider error")
        done.status = .completed

        let rows = BatchProgressRow.rows(
            queue: [waiting, preparing, running, skipped, failedEarly, failedInReview, done],
            tracked: [running.id, failedInReview.id])

        #expect(rows.map(\.review.prNumber) == ["1", "2", "4", "5"])
        #expect(rows.map(\.state) == [.queued, .running, .skipped, .failed])
        #expect(rows[1].kind == .preparing)
        #expect(rows[2].reason == "2400 changed lines, above the 2000-line limit.")
        #expect(rows[3].reason == "Stopped by user")
    }

    @Test("A review stopped while it prepared reads as stopped, not as a system error")
    func cancellationStatus() {
        #expect(BatchReviewQueue.status(for: CancellationError()) == .failed("Stopped by user"))
    }

    @Test("A skipped PR stays in the queue with its reason, and asking again runs it again")
    func skippedPRCanBeQueuedAgain() async {
        let attempts = BatchRunLog()
        let runner: BatchReviewQueue.ReviewRunner = { review, _ in
            await attempts.begin(review.id, repo: review.repoPath)
            await attempts.end(repo: review.repoPath)
            let count = await attempts.snapshot().started.count
            return count == 1 ? .failure(ReviewGateError.oversized(lines: 2400, limit: 2000)) : .success(())
        }
        let queue = BatchReviewQueue(reviewRunner: runner, concurrencyLimit: 1, repositoryConcurrencyLimit: { _ in 1 })
        let reviews = store()

        queue.enqueue(reviews: [queued("1")], store: reviews)
        await waitUntilIdle(queue)
        #expect(queue.queue.first?.status.isSkipped == true, "the reason must outlive the run")

        queue.enqueue(reviews: [queued("1")], store: reviews)
        await waitUntilIdle(queue)
        #expect(queue.totalCount == 1)
        #expect(queue.completedCount == 1, "the second request used to be ignored for the rest of the session")
    }

    @Test("A waiting review can be taken out of the run, and it stays listed with the reason")
    func removeWaiting() async {
        let ran = BatchRunLog()
        let gate = AsyncStream<Void>.makeStream()
        let runner: BatchReviewQueue.ReviewRunner = { review, _ in
            await ran.begin(review.id, repo: review.repoPath)
            if review.prNumber == "1" { for await _ in gate.stream { break } }
            await ran.end(repo: review.repoPath)
            return .success(())
        }
        let queue = BatchReviewQueue(reviewRunner: runner, concurrencyLimit: 1, repositoryConcurrencyLimit: { _ in 1 })
        queue.enqueue(reviews: [queued("1"), queued("2"), queued("3")], store: store())
        let deadline = ContinuousClock.now + .seconds(5)
        while await ran.snapshot().started.isEmpty && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }

        queue.removeWaiting(reviewId: queued("2").id)
        #expect(queue.queue.first { $0.prNumber == "2" }?.status == .skipped("Removed from the queue"))
        #expect(queue.pendingCount == 1)
        queue.removeAllWaiting()
        #expect(queue.pendingCount == 0)

        gate.continuation.yield()
        await waitUntilIdle(queue)
        #expect(await ran.snapshot().started == [queued("1").id], "a removed review must not start")
    }

    @Test("A failure the review itself reported is not listed a second time by the queue")
    func failureShownByStoreIsNotRepeated() {
        var failed = queued("9")
        failed.status = .failed("Provider error")
        failed.failureShownByStore = true
        #expect(BatchProgressRow.rows(queue: [failed], tracked: []).isEmpty,
                "it came back under Not reviewed once the store's row was dismissed")
    }

    @Test("Dismiss removes only reviews that did not run")
    func dismiss() {
        let queue = BatchReviewQueue()
        queue.replaceForTesting([queued("1"), queued("2"), queued("3"), queued("4")])
        queue.setStatusForTesting(at: 0, .skipped("too large"))
        queue.setStatusForTesting(at: 1, .failed("Stopped by user"))
        queue.setStatusForTesting(at: 2, .completed)

        queue.dismiss(reviewId: queued("4").id)
        #expect(queue.totalCount == 4, "a waiting review is not dismissed")

        queue.dismiss(reviewId: queued("1").id)
        #expect(queue.queue.map(\.prNumber) == ["2", "3", "4"])

        queue.dismissNotReviewed()
        #expect(queue.queue.map(\.prNumber) == ["3", "4"])
    }
}

@Suite("Batch review slots")
@MainActor
struct BatchReviewSlotTests {
    private func queued(_ number: String) -> QueuedReview {
        QueuedReview(
            prNumber: number, prTitle: "PR #\(number)",
            prURL: URL(string: "https://github.com/fixture/batch/pull/\(number)")!,
            repoPath: "fixture/batch", author: "user")
    }

    @Test("A free slot starts the next review while a long review still runs")
    func slotIsRefilledBeforeTheWaveEnds() async {
        let log = BatchRunLog()
        let long = AsyncStream<Void>.makeStream()
        let runner: BatchReviewQueue.ReviewRunner = { review, _ in
            await log.begin(review.id, repo: review.repoPath)
            if review.prNumber == "1" { for await _ in long.stream { break } }
            await log.end(repo: review.repoPath)
            return .success(())
        }
        let queue = BatchReviewQueue(reviewRunner: runner, concurrencyLimit: 2, repositoryConcurrencyLimit: { _ in 2 })
        let store = ReviewedPRStore(
            storage: BatchReviewSchedulingTests.InMemoryStorage(),
            reviewsDirectory: FileManager.default.temporaryDirectory.appending(path: "batch-\(UUID().uuidString)"))

        queue.enqueue(reviews: [queued("1"), queued("2"), queued("3")], store: store)
        let deadline = ContinuousClock.now + .seconds(5)
        while await log.snapshot().started.count < 3 && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(await log.snapshot().started.count == 3, "the third review must not wait for the long first one")
        #expect(queue.queue.first?.status.isInProgress == true)
        long.continuation.yield()
        while queue.isProcessing && ContinuousClock.now < deadline + .seconds(5) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(queue.completedCount == 3)
        #expect(await log.snapshot().maxConcurrent <= 2)
    }
}

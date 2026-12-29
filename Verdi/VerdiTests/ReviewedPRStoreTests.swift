import AppKit
import Testing
import Observation
import os
import Foundation
@testable import Verdi

/// Unit tests for ReviewedPRStore in-progress review tracking
@Suite("Reviewed PR Store Tests")
@MainActor
struct ReviewedPRStoreTests {

    // MARK: - Test Helpers

    /// In-memory storage for testing (avoids file system)
    final class InMemoryStorage: StorageProvider, @unchecked Sendable {
        var storedData: Data?

        func load() throws -> Data? {
            storedData
        }

        func save(_ data: Data) throws {
            storedData = data
        }
    }

    /// Create a store with in-memory storage for testing
    private func makeTestStore() -> ReviewedPRStore {
        ReviewedPRStore(storage: InMemoryStorage(), reviewsDirectory: Self.disposableReviewsDirectory())
    }

    /// Disposable reviews directory so injected stores never touch Application Support
    static func disposableReviewsDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "ReviewedPRStoreTests-\(UUID().uuidString)")
    }

    // MARK: - Start Review Tests

    @Suite("Start Review")
    @MainActor
    struct StartReviewTests {

        @Test("Starting a review creates an in-progress entry")
        func startReviewCreatesEntry() {
            let store = ReviewedPRStore(storage: InMemoryStorage(), reviewsDirectory: ReviewedPRStoreTests.disposableReviewsDirectory())

            store.startReview(
                prNumber: "123",
                prTitle: "Test PR",
                prURL: URL(string: "https://github.com/owner/repo/pull/123")!,
                repoPath: "owner/repo",
                author: "testuser"
            )

            let progress = store.getReviewInProgress(prNumber: "123", repoPath: "owner/repo")
            #expect(progress != nil)
            #expect(progress?.prNumber == "123")
            #expect(progress?.prTitle == "Test PR")
            #expect(progress?.isComplete == false)
            #expect(progress?.error == nil)
        }

        @Test("New review starts with empty output")
        func newReviewHasEmptyOutput() {
            let store = ReviewedPRStore(storage: InMemoryStorage(), reviewsDirectory: ReviewedPRStoreTests.disposableReviewsDirectory())

            store.startReview(
                prNumber: "456",
                prTitle: "Another PR",
                prURL: URL(string: "https://github.com/test/test/pull/456")!,
                repoPath: "test/test",
                author: "user"
            )

            let progress = store.getReviewInProgress(prNumber: "456", repoPath: "test/test")
            #expect(progress?.output == "")
        }

        @Test("isReviewInProgress returns true after starting")
        func isReviewInProgressAfterStart() {
            let store = ReviewedPRStore(storage: InMemoryStorage(), reviewsDirectory: ReviewedPRStoreTests.disposableReviewsDirectory())

            store.startReview(
                prNumber: "789",
                prTitle: "PR",
                prURL: URL(string: "https://github.com/a/b/pull/789")!,
                repoPath: "a/b",
                author: "dev"
            )

            #expect(store.isReviewInProgress(prNumber: "789", repoPath: "a/b") == true)
        }

        @Test("isReviewInProgress returns false for non-existent review")
        func isReviewInProgressForNonExistent() {
            let store = ReviewedPRStore(storage: InMemoryStorage(), reviewsDirectory: ReviewedPRStoreTests.disposableReviewsDirectory())

            #expect(store.isReviewInProgress(prNumber: "999", repoPath: "no/repo") == false)
        }
    }

    // MARK: - Complete Review Tests

    @Suite("Complete Review")
    @MainActor
    struct CompleteReviewTests {

        @Test("Completing a review sets isComplete to true")
        func completeReviewSetsFlag() {
            let store = ReviewedPRStore(storage: InMemoryStorage(), reviewsDirectory: ReviewedPRStoreTests.disposableReviewsDirectory())

            store.startReview(
                prNumber: "100",
                prTitle: "PR to complete",
                prURL: URL(string: "https://github.com/x/y/pull/100")!,
                repoPath: "x/y",
                author: "author"
            )

            store.completeReview(prNumber: "100", repoPath: "x/y")

            let progress = store.getReviewInProgress(prNumber: "100", repoPath: "x/y")
            #expect(progress?.isComplete == true)
        }

        @Test("Completed review still exists in reviewsInProgress until dismissed")
        func completedReviewStillExists() {
            let store = ReviewedPRStore(storage: InMemoryStorage(), reviewsDirectory: ReviewedPRStoreTests.disposableReviewsDirectory())

            store.startReview(
                prNumber: "200",
                prTitle: "PR",
                prURL: URL(string: "https://github.com/m/n/pull/200")!,
                repoPath: "m/n",
                author: "dev"
            )

            store.completeReview(prNumber: "200", repoPath: "m/n")

            // Should still be retrievable
            #expect(store.getReviewInProgress(prNumber: "200", repoPath: "m/n") != nil)
            // But isReviewInProgress checks existence, not completion status
            #expect(store.isReviewInProgress(prNumber: "200", repoPath: "m/n") == true)
        }
    }

    // MARK: - Fail Review Tests

    @Suite("Fail Review")
    @MainActor
    struct FailReviewTests {

        @Test("Failing a review sets error and isComplete")
        func failReviewSetsErrorAndComplete() {
            let store = ReviewedPRStore(storage: InMemoryStorage(), reviewsDirectory: ReviewedPRStoreTests.disposableReviewsDirectory())

            store.startReview(
                prNumber: "300",
                prTitle: "PR that will fail",
                prURL: URL(string: "https://github.com/p/q/pull/300")!,
                repoPath: "p/q",
                author: "author"
            )

            store.failReview(prNumber: "300", repoPath: "p/q", error: "Process exited with code 1")

            let progress = store.getReviewInProgress(prNumber: "300", repoPath: "p/q")
            #expect(progress?.isComplete == true)
            #expect(progress?.error == "Process exited with code 1")
        }
    }

    // MARK: - Dismiss Review Tests

    @Suite("Dismiss Review")
    @MainActor
    struct DismissReviewTests {

        @Test("Dismissing a review removes it from tracking")
        func dismissReviewRemovesEntry() {
            let store = ReviewedPRStore(storage: InMemoryStorage(), reviewsDirectory: ReviewedPRStoreTests.disposableReviewsDirectory())

            store.startReview(
                prNumber: "400",
                prTitle: "PR to dismiss",
                prURL: URL(string: "https://github.com/r/s/pull/400")!,
                repoPath: "r/s",
                author: "user"
            )

            store.dismissReview(prNumber: "400", repoPath: "r/s")

            #expect(store.getReviewInProgress(prNumber: "400", repoPath: "r/s") == nil)
            #expect(store.isReviewInProgress(prNumber: "400", repoPath: "r/s") == false)
        }

        @Test("Dismissing non-existent review does not crash")
        func dismissNonExistentReview() {
            let store = ReviewedPRStore(storage: InMemoryStorage(), reviewsDirectory: ReviewedPRStoreTests.disposableReviewsDirectory())

            // Should not crash
            store.dismissReview(prNumber: "999", repoPath: "no/repo")

            #expect(store.isReviewInProgress(prNumber: "999", repoPath: "no/repo") == false)
        }
    }

    // MARK: - Update Output Tests

    @Suite("Progress Events")
    @MainActor
    struct ProgressEventTests {

        private func startedStore() -> ReviewedPRStore {
            let store = ReviewedPRStore(storage: InMemoryStorage(), reviewsDirectory: ReviewedPRStoreTests.disposableReviewsDirectory())
            store.startReview(prNumber: "42", prTitle: "T", prURL: URL(string: "https://github.com/o/r/pull/42")!, repoPath: "o/r", author: "a")
            return store
        }

        @Test("New review starts in the preparing phase with no agents")
        func initialState() {
            let store = startedStore()
            let progress = store.getReviewInProgress(prNumber: "42", repoPath: "o/r")!
            #expect(progress.phase == .preparing)
            #expect(progress.agentsTotal == 0)
            #expect(progress.fraction < 0.1)
        }

        @Test("Agent events track order, state, and completion fraction")
        func agentLifecycle() {
            let store = startedStore()
            let apply: (ReviewProgressEvent) -> Void = { store.applyProgress(prNumber: "42", repoPath: "o/r", event: $0) }

            apply(.phase(.runningAgents(total: 2)))
            apply(.agentStarted(.bugs))
            apply(.agentStarted(.security))

            var progress = store.getReviewInProgress(prNumber: "42", repoPath: "o/r")!
            #expect(progress.agentOrder == [.bugs, .security])
            #expect(progress.agentStates[.bugs] == .running)
            #expect(progress.agentsDone == 0)
            #expect(progress.statusLine == "Running 2 agents · 0 of 2 done")

            apply(.agentFinished(.bugs, recommendations: 3))
            progress = store.getReviewInProgress(prNumber: "42", repoPath: "o/r")!
            #expect(progress.agentStates[.bugs] == .finished(recommendations: 3))
            #expect(progress.agentsDone == 1)
            #expect(abs(progress.fraction - 0.5) < 0.001)

            apply(.agentFailed(.security, message: "exit 1"))
            progress = store.getReviewInProgress(prNumber: "42", repoPath: "o/r")!
            #expect(progress.agentStates[.security] == .failed("exit 1"))
            #expect(progress.agentsDone == 2)
            #expect(abs(progress.fraction - 0.9) < 0.001)

            apply(.phase(.merging))
            progress = store.getReviewInProgress(prNumber: "42", repoPath: "o/r")!
            #expect(progress.fraction > 0.9)
            #expect(progress.statusLine == "Merging results")
        }

        @Test("Events append to the log instead of replacing it")
        func logAccumulates() {
            let store = startedStore()
            store.applyProgress(prNumber: "42", repoPath: "o/r", event: .agentStarted(.bugs))
            store.applyProgress(prNumber: "42", repoPath: "o/r", event: .agentOutput(.bugs, "chunk one "))
            store.applyProgress(prNumber: "42", repoPath: "o/r", event: .agentOutput(.bugs, "chunk two"))

            let output = store.getReviewInProgress(prNumber: "42", repoPath: "o/r")!.output
            #expect(output.contains("[Bugs & Logic] Starting..."))
            #expect(output.contains("chunk one"))
            #expect(output.contains("chunk two"))
        }

        @Test("Progress events leave the review's lifecycle state, and its observers, alone")
        func progressDoesNotTouchActivity() {
            let store = startedStore()
            let key = "42-o/r"
            #expect(store.reviewActivity[key] == ReviewedPRStore.ReviewActivity())
            let notified = OSAllocatedUnfairLock(initialState: false)
            withObservationTracking { _ = store.reviewActivity } onChange: { notified.withLock { $0 = true } }
            store.applyProgress(prNumber: "42", repoPath: "o/r", event: .output("line"))
            store.applyProgress(prNumber: "42", repoPath: "o/r", event: .output("another"))
            #expect(!notified.withLock { $0 }, "A log line must not redraw views that only show whether a review runs")

            store.completeReview(prNumber: "42", repoPath: "o/r")
            #expect(notified.withLock { $0 })
            #expect(store.reviewActivity[key] == ReviewedPRStore.ReviewActivity(isComplete: true))
            #expect(store.reviewActivity[key]?.needsAttention == false)
            store.failReview(prNumber: "42", repoPath: "o/r", error: "boom")
            #expect(store.reviewActivity[key]?.needsAttention == true)
            store.dismissReview(prNumber: "42", repoPath: "o/r")
            #expect(store.reviewActivity[key] == nil)
            #expect(!store.isReviewInProgress(prNumber: "42", repoPath: "o/r"))
        }

        @Test("Log is trimmed from the front past the cap")
        func logIsCapped() {
            let store = startedStore()
            let chunk = String(repeating: "x", count: 10_000)
            for _ in 0..<5 {
                store.applyProgress(prNumber: "42", repoPath: "o/r", event: .output(chunk))
            }
            store.applyProgress(prNumber: "42", repoPath: "o/r", event: .output("END"))

            let output = store.getReviewInProgress(prNumber: "42", repoPath: "o/r")!.output
            #expect(output.count == ReviewInProgress.maxOutputLength)
            #expect(output.trimmingCharacters(in: .newlines).hasSuffix("END"))
        }

        @Test("Tool calls update counters, last activity, and the log")
        func toolCallsTracked() {
            let store = startedStore()
            let apply: (ReviewProgressEvent) -> Void = { store.applyProgress(prNumber: "42", repoPath: "o/r", event: $0) }

            apply(.toolCall(nil, ReviewToolCall(name: "Bash", summary: "gh pr diff 42")))
            apply(.toolCall(nil, ReviewToolCall(name: "Read", summary: "Read App/Main.swift")))
            apply(.toolCall(.bugs, ReviewToolCall(name: "Read", summary: "Read App/Other.swift")))

            let progress = store.getReviewInProgress(prNumber: "42", repoPath: "o/r")!
            #expect(progress.toolCallCount == 3)
            #expect(progress.filesReadCount == 2)
            #expect(progress.lastActivity == "Read App/Other.swift")
            #expect(progress.agentLastActivity[.bugs] == "Read App/Other.swift")
            #expect(progress.activityLine == "3 tool calls · 2 files read · Read App/Other.swift")
            #expect(progress.output.contains("▸ gh pr diff 42"))
            #expect(progress.output.contains("[Bugs & Logic] ▸ Read App/Other.swift"))
        }

        @Test("Structured entries mirror events with kind and agent")
        func structuredEntries() {
            let store = startedStore()
            let apply: (ReviewProgressEvent) -> Void = { store.applyProgress(prNumber: "42", repoPath: "o/r", event: $0) }

            apply(.phase(.runningAgents(total: 1)))
            apply(.agentStarted(.security))
            apply(.toolCall(.security, ReviewToolCall(name: "Read", summary: "Read App/Main.swift")))
            apply(.agentOutput(.security, "Looks fine.\n"))
            apply(.agentFinished(.security, recommendations: 2))
            apply(.output("\n"))   // whitespace-only output is dropped

            let entries = store.getReviewInProgress(prNumber: "42", repoPath: "o/r")!.entries
            #expect(entries.map(\.kind) == [.phase, .agentStarted, .toolCall("Read"), .narration, .agentFinished])
            #expect(entries.map(\.area) == [nil, .security, .security, .security, .security])
            #expect(entries[2].text == "Read App/Main.swift")
            #expect(entries[3].text == "Looks fine.")
            #expect(entries.map(\.id) == [0, 1, 2, 3, 4])
        }

        @Test("Entry list is capped, keeping the newest")
        func entriesAreCapped() {
            let store = startedStore()
            for i in 0..<(ReviewInProgress.maxLogEntries + 25) {
                store.applyProgress(prNumber: "42", repoPath: "o/r", event: .log("line \(i)"))
            }
            let entries = store.getReviewInProgress(prNumber: "42", repoPath: "o/r")!.entries
            #expect(entries.count == ReviewInProgress.maxLogEntries)
            #expect(entries.last?.text == "line \(ReviewInProgress.maxLogEntries + 24)")
        }

        @Test("Usage events accumulate across agents and record a log line")
        func usageAccumulates() {
            let store = startedStore()
            let apply: (ReviewProgressEvent) -> Void = { store.applyProgress(prNumber: "42", repoPath: "o/r", event: $0) }

            apply(.usage(.bugs, ReviewUsage(costUSD: 0.25, inputTokens: 1000, outputTokens: 100, durationMs: 5000, turns: 2)))
            apply(.usage(.security, ReviewUsage(costUSD: 0.15, inputTokens: 500, outputTokens: 50, durationMs: 8000, turns: 1)))

            let progress = store.getReviewInProgress(prNumber: "42", repoPath: "o/r")!
            #expect(abs((progress.totalUsage?.costUSD ?? 0) - 0.40) < 0.0001)
            #expect(progress.totalUsage?.inputTokens == 1500)
            #expect(progress.totalUsage?.durationMs == 8000)
            #expect(progress.agentUsage[.bugs]?.costUSD == 0.25)
            #expect(progress.entries.last?.kind == .status)
            #expect(progress.entries.last?.text.hasPrefix("Cost $0.15") == true)
        }

        @Test("Saved effort record retains resolved effort, activity, agent outcomes and log")
        func effortRecordPreservesLiveReviewEvidence() {
            let store = ReviewedPRStore(storage: InMemoryStorage(), reviewsDirectory: ReviewedPRStoreTests.disposableReviewsDirectory())
            store.startReview(
                prNumber: "42", prTitle: "T", prURL: URL(string: "https://github.com/o/r/pull/42")!,
                repoPath: "o/r", author: "a", configuredEffort: "CLI default"
            )
            let apply: (ReviewProgressEvent) -> Void = { store.applyProgress(prNumber: "42", repoPath: "o/r", event: $0) }
            apply(.effort("High"))
            apply(.agentStarted(.bugs))
            apply(.toolCall(.bugs, ReviewToolCall(name: "Read", summary: "Read App/Main.swift")))
            apply(.agentFinished(.bugs, recommendations: 2))

            let progress = store.getReviewInProgress(prNumber: "42", repoPath: "o/r")!
            let completedAt = progress.startedAt.addingTimeInterval(75)
            let effort = progress.effortRecord(completedAt: completedAt)

            #expect(effort.configuredEffort == "High")
            #expect(effort.duration == 75)
            #expect(effort.toolCallCount == 1)
            #expect(effort.filesReadCount == 1)
            #expect(effort.agents == [.init(area: .bugs, outcome: .completed, recommendationCount: 2, failureMessage: nil, usage: nil)])
            #expect(effort.logEntries.map(\.kind) == [.status, .agentStarted, .toolCall, .agentFinished])
        }

        @Test("Activity line is nil until a tool is called")
        func activityLineStartsEmpty() {
            let store = startedStore()
            #expect(store.getReviewInProgress(prNumber: "42", repoPath: "o/r")!.activityLine == nil)
        }

        @Test("Completing or failing moves the phase to finished with full fraction")
        func completionFinishesPhase() {
            let store = startedStore()
            store.applyProgress(prNumber: "42", repoPath: "o/r", event: .phase(.saving))
            store.completeReview(prNumber: "42", repoPath: "o/r")
            let progress = store.getReviewInProgress(prNumber: "42", repoPath: "o/r")!
            #expect(progress.phase == .finished)
            #expect(progress.fraction == 1)
            #expect(progress.statusLine == "Complete")
        }
    }

    @Suite("Update Output")
    @MainActor
    struct UpdateOutputTests {

        @Test("Updating output replaces existing output")
        func updateOutputReplacesContent() {
            let store = ReviewedPRStore(storage: InMemoryStorage(), reviewsDirectory: ReviewedPRStoreTests.disposableReviewsDirectory())

            store.startReview(
                prNumber: "500",
                prTitle: "PR",
                prURL: URL(string: "https://github.com/t/u/pull/500")!,
                repoPath: "t/u",
                author: "dev"
            )

            store.updateReviewOutput(prNumber: "500", repoPath: "t/u", output: "First output")
            store.updateReviewOutput(prNumber: "500", repoPath: "t/u", output: "Replaced output")

            let progress = store.getReviewInProgress(prNumber: "500", repoPath: "t/u")
            #expect(progress?.output == "Replaced output")
        }

        @Test("Appending output adds to existing content")
        func appendOutputAddsContent() {
            let store = ReviewedPRStore(storage: InMemoryStorage(), reviewsDirectory: ReviewedPRStoreTests.disposableReviewsDirectory())

            store.startReview(
                prNumber: "600",
                prTitle: "PR",
                prURL: URL(string: "https://github.com/v/w/pull/600")!,
                repoPath: "v/w",
                author: "dev"
            )

            store.appendReviewOutput(prNumber: "600", repoPath: "v/w", text: "Line 1\n")
            store.appendReviewOutput(prNumber: "600", repoPath: "v/w", text: "Line 2\n")

            let progress = store.getReviewInProgress(prNumber: "600", repoPath: "v/w")
            #expect(progress?.output == "Line 1\nLine 2\n")
        }
    }

    // MARK: - Key Generation Tests

    @Suite("Key Generation")
    @MainActor
    struct KeyGenerationTests {

        @Test("Same PR in different repos are tracked separately")
        func sameprDifferentRepos() {
            let store = ReviewedPRStore(storage: InMemoryStorage(), reviewsDirectory: ReviewedPRStoreTests.disposableReviewsDirectory())

            store.startReview(
                prNumber: "123",
                prTitle: "PR in repo A",
                prURL: URL(string: "https://github.com/owner/repo-a/pull/123")!,
                repoPath: "owner/repo-a",
                author: "dev"
            )

            store.startReview(
                prNumber: "123",
                prTitle: "PR in repo B",
                prURL: URL(string: "https://github.com/owner/repo-b/pull/123")!,
                repoPath: "owner/repo-b",
                author: "dev"
            )

            let progressA = store.getReviewInProgress(prNumber: "123", repoPath: "owner/repo-a")
            let progressB = store.getReviewInProgress(prNumber: "123", repoPath: "owner/repo-b")

            #expect(progressA?.prTitle == "PR in repo A")
            #expect(progressB?.prTitle == "PR in repo B")
        }

        @Test("Different PRs in same repo are tracked separately")
        func differentPRsSameRepo() {
            let store = ReviewedPRStore(storage: InMemoryStorage(), reviewsDirectory: ReviewedPRStoreTests.disposableReviewsDirectory())

            store.startReview(
                prNumber: "100",
                prTitle: "PR 100",
                prURL: URL(string: "https://github.com/owner/repo/pull/100")!,
                repoPath: "owner/repo",
                author: "dev"
            )

            store.startReview(
                prNumber: "200",
                prTitle: "PR 200",
                prURL: URL(string: "https://github.com/owner/repo/pull/200")!,
                repoPath: "owner/repo",
                author: "dev"
            )

            #expect(store.isReviewInProgress(prNumber: "100", repoPath: "owner/repo") == true)
            #expect(store.isReviewInProgress(prNumber: "200", repoPath: "owner/repo") == true)
        }
    }
}

@Suite("Reviewed PR index writes")
@MainActor
struct ReviewIndexWriteTests {
    /// Written from the store's background writer and read by the test after a flush
    final class CountingStorage: StorageProvider, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Data?
        private var saves = 0

        var data: Data? { lock.withLock { stored } }
        var saveCount: Int { lock.withLock { saves } }

        func load() throws -> Data? { data }
        func save(_ data: Data) throws {
            lock.withLock {
                stored = data
                saves += 1
            }
        }
    }

    private func review(_ number: Int) -> ReviewedPR {
        ReviewedPR(
            prNumber: "\(number)",
            prTitle: "PR \(number)",
            prURL: URL(string: "https://github.com/owner/repo/pull/\(number)")!,
            repoPath: "owner/repo",
            author: "octocat",
            reviewedAt: Date(timeIntervalSince1970: TimeInterval(number)),
            reviewFilePath: "pr-\(number)-repo.md"
        )
    }

    private func savedReviews(_ storage: CountingStorage) throws -> [ReviewedPR] {
        try StorageSchema.decode([ReviewedPR].self, from: #require(storage.data),
                                 version: ReviewedPRStore.schemaVersion)
    }

    @Test("A burst of changes becomes one write of the final state")
    func burstCoalesces() throws {
        let storage = CountingStorage()
        let store = ReviewedPRStore(storage: storage,
                                    reviewsDirectory: ReviewedPRStoreTests.disposableReviewsDirectory(),
                                    saveDelay: 60)
        let reviews = (1...20).map(review)
        reviews.forEach(store.add)
        store.markRecommendationsPosted(reviewId: reviews[0].id, recommendationIds: ["a", "b"])
        store.delete(reviews[1])

        #expect(storage.saveCount == 0, "nothing is written while the delay runs")
        store.flushPendingWrites()

        #expect(storage.saveCount == 1)
        let saved = try savedReviews(storage)
        #expect(saved.map(\.id) == store.reviewedPRs.map(\.id))
        #expect(saved.first { $0.id == reviews[0].id }?.postedRecommendationIds == ["a", "b"])
    }

    @Test("A change is written after the delay without a flush")
    func delayedWrite() async throws {
        let storage = CountingStorage()
        let store = ReviewedPRStore(storage: storage,
                                    reviewsDirectory: ReviewedPRStoreTests.disposableReviewsDirectory(),
                                    saveDelay: 0.05)
        store.add(review(1))
        #expect(store.hasUnsavedChanges)

        for _ in 0..<300 where storage.saveCount == 0 || store.hasUnsavedChanges {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(storage.saveCount == 1)
        #expect(try savedReviews(storage).count == 1)
        #expect(!store.hasUnsavedChanges)
    }

    @Test("Quitting the app writes the pending changes")
    func terminationFlushes() throws {
        let storage = CountingStorage()
        let store = ReviewedPRStore(storage: storage,
                                    reviewsDirectory: ReviewedPRStoreTests.disposableReviewsDirectory(),
                                    saveDelay: 60)
        store.add(review(1))

        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)

        #expect(storage.saveCount == 1)
        #expect(try savedReviews(storage).map(\.prNumber) == ["1"])
    }

    @Test("Deleting a review removes its markdown, context pack, investigations and verification runs")
    func deleteRemovesSidecars() throws {
        let directory = ReviewedPRStoreTests.disposableReviewsDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ReviewedPRStore(storage: CountingStorage(), reviewsDirectory: directory, saveDelay: 60)
        let deleted = review(1)
        let kept = review(2)
        store.add(deleted)
        store.add(kept)

        func files(of review: ReviewedPR) -> [URL] {
            let markdown = store.reviewFilePath(for: review)
            return [markdown, ReviewContextPack.url(forReviewFile: markdown),
                    FindingInvestigation.url(forReviewFile: markdown)]
        }
        for url in files(of: deleted) + files(of: kept) { try Data("x".utf8).write(to: url) }
        let runs = VerificationRunRecord.directory(forReviewFile: store.reviewFilePath(for: deleted))
        try FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: runs.appending(path: "run.json"))

        store.delete(deleted)

        for url in files(of: deleted) + [runs] {
            #expect(!FileManager.default.fileExists(atPath: url.path), "\(url.lastPathComponent) is left behind")
        }
        for url in files(of: kept) {
            #expect(FileManager.default.fileExists(atPath: url.path),
                    "another review's \(url.lastPathComponent) is kept")
        }
        #expect(store.reviewedPRs.map(\.id) == [kept.id])
    }
}

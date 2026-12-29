import Foundation
import Testing
@testable import Verdi

@Suite("Batch queue across a relaunch", .serialized)
@MainActor
struct BatchQueuePersistenceTests {
    /// Tests touch it only on the main actor, where the queue saves and loads
    final class MemoryStorage: StorageProvider, @unchecked Sendable {
        var data: Data?
        func load() throws -> Data? { data }
        func save(_ data: Data) throws { self.data = data }
    }

    private actor Started {
        var ids: [String] = []
        func add(_ id: String) { ids.append(id) }
    }

    private func store() -> ReviewedPRStore {
        ReviewedPRStore(storage: MemoryStorage(),
                        reviewsDirectory: FileManager.default.temporaryDirectory.appending(path: "batch-saved-\(UUID())"))
    }

    private func review(_ number: String, status: BatchReviewStatus = .pending) -> QueuedReview {
        var review = QueuedReview(prNumber: number, prTitle: "PR \(number)",
                                  prURL: URL(string: "https://github.com/o/r/pull/\(number)")!,
                                  repoPath: "o/r", author: "a", readinessPolicy: .allow)
        review.status = status
        return review
    }

    private func saved(_ storage: MemoryStorage) throws -> [SavedBatchReview] {
        let data = try #require(storage.data)
        return try StorageSchema.decode([SavedBatchReview].self, from: data, version: BatchReviewQueue.schemaVersion)
    }

    private func waitUntilIdle(_ queue: BatchReviewQueue) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while queue.isProcessing && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test("Only waiting reviews are saved, with their configuration and readiness choice")
    func savesWaitingOnly() throws {
        let storage = MemoryStorage()
        let queue = BatchReviewQueue(storage: storage)
        var chosen = review("3")
        chosen.presetId = BuiltInPresets.deepID
        queue.replaceForTesting([review("1", status: .inProgress), review("2", status: .completed), chosen])
        let waiting = try saved(storage)
        #expect(waiting.map(\.prNumber) == ["3"])
        #expect(waiting.first?.queued.presetId == BuiltInPresets.deepID)
        #expect(waiting.first?.queued.readinessPolicy == .allow)
    }

    @Test("A relaunch queues the waiting reviews again, once, and runs them")
    func restoresAndRuns() async throws {
        let storage = MemoryStorage()
        BatchReviewQueue(storage: storage).replaceForTesting([review("7"), review("8")])

        let started = Started()
        let relaunched = BatchReviewQueue(
            reviewRunner: { review, _ in await started.add(review.prNumber); return .success(()) },
            concurrencyLimit: 2, repositoryConcurrencyLimit: { _ in 2 }, storage: storage)
        let reviews = store()
        relaunched.restore(store: reviews)
        await waitUntilIdle(relaunched)
        #expect(await started.ids.sorted() == ["7", "8"])
        #expect(relaunched.completedCount == 2)
        #expect(try saved(storage).isEmpty, "finished reviews are not saved")

        relaunched.restore(store: reviews)
        #expect(!relaunched.isProcessing && relaunched.totalCount == 2, "a second restore does nothing")
    }

    @Test("Without storage nothing is saved or restored")
    func memoryOnly() {
        let queue = BatchReviewQueue()
        queue.replaceForTesting([review("1")])
        queue.restore(store: store())
        #expect(queue.totalCount == 1 && !queue.isProcessing)
    }
}

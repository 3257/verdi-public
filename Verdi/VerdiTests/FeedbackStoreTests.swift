import Foundation
import Testing
@testable import Verdi

@Suite("FeedbackStore Tests")
@MainActor
struct FeedbackStoreTests {

    // MARK: - Test Helpers

    /// In-memory storage for testing
    final class MockStorage: StorageProvider, @unchecked Sendable {
        var data: Data?

        func load() throws -> Data? {
            data
        }

        func save(_ data: Data) throws {
            self.data = data
        }
    }

    /// Create a test recommendation
    func makeRecommendation(title: String = "Test Title", comment: String = "Test comment") -> PRRecommendation {
        PRRecommendation(
            file: "test.swift",
            line: 42,
            type: .bug,
            severity: .warning,
            confidence: .high,
            title: title,
            comment: comment
        )
    }

    // MARK: - Tests

    @Test("addRejection stores recommendation")
    func addRejection() {
        let storage = MockStorage()
        let store = FeedbackStore(storage: storage)

        let rec = makeRecommendation()
        store.addRejection(rec, reason: "Not applicable")

        #expect(store.count == 1)
        #expect(store.rejectedRecommendations.first?.reason == "Not applicable")
        #expect(store.rejectedRecommendations.first?.originalRecommendation.title == "Test Title")
    }

    @Test("addRejection with prURL stores context")
    func addRejectionWithPRURL() {
        let storage = MockStorage()
        let store = FeedbackStore(storage: storage)

        let rec = makeRecommendation()
        store.addRejection(rec, reason: "Wrong", prURL: "https://github.com/org/repo/pull/123")

        #expect(store.rejectedRecommendations.first?.prURL == "https://github.com/org/repo/pull/123")
    }

    @Test("recentRejections returns limited results")
    func recentRejectionsLimit() {
        let storage = MockStorage()
        let store = FeedbackStore(storage: storage)

        // Add 15 rejections
        for i in 1...15 {
            let rec = makeRecommendation(title: "Rec \(i)")
            store.addRejection(rec)
        }

        let recent = store.recentRejections(limit: 5)
        #expect(recent.count == 5)
        // Should be the last 5 (most recent)
        #expect(recent.first?.originalRecommendation.title == "Rec 11")
        #expect(recent.last?.originalRecommendation.title == "Rec 15")
    }

    @Test("clearAll tombstones all rejections and keeps the live count at zero")
    func clearAll() {
        let storage = MockStorage()
        let store = FeedbackStore(storage: storage)

        store.addRejection(makeRecommendation(title: "One"))
        store.addRejection(makeRecommendation(title: "Two"))
        #expect(store.count == 2)

        store.clearAll()
        #expect(store.count == 0)
        #expect(store.rejectedRecommendations.count == 2)
        #expect(store.rejectedRecommendations.allSatisfy { $0.deletedAt != nil })
        let restored = FeedbackStore(storage: storage)
        #expect(restored.count == 0)
        #expect(restored.rejectedRecommendations.count == 2)
    }

    @Test("removeRejection tombstones only the selected record")
    func removeRejection() {
        let storage = MockStorage()
        let store = FeedbackStore(storage: storage)

        store.addRejection(makeRecommendation(title: "Keep"))
        store.addRejection(makeRecommendation(title: "Remove"))

        let idToRemove = store.rejectedRecommendations.last!.id
        store.removeRejection(id: idToRemove)

        #expect(store.count == 1)
        #expect(store.rejectedRecommendations.first?.originalRecommendation.title == "Keep")
        #expect(store.rejectedRecommendations.last?.deletedAt != nil)
    }

    @Test("feedbackPromptSection returns nil when empty")
    func feedbackPromptSectionEmpty() {
        let storage = MockStorage()
        let store = FeedbackStore(storage: storage)

        #expect(store.feedbackPromptSection() == nil)
    }

    @Test("feedbackPromptSection generates formatted section")
    func feedbackPromptSectionFormatted() {
        let storage = MockStorage()
        let store = FeedbackStore(storage: storage)

        store.addRejection(makeRecommendation(title: "Bad suggestion"), reason: "Not relevant")

        let section = store.feedbackPromptSection()
        #expect(section != nil)
        #expect(section!.contains("Previously Rejected Recommendations"))
        #expect(section!.contains("Bad suggestion"))
        #expect(section!.contains("Not relevant"))
    }

    @Test("Recent rejections in the prompt come only from the reviewed repository once it has history")
    func recentRejectionsStayInTheirRepository() throws {
        let store = FeedbackStore(storage: MockStorage())
        store.addRejection(makeRecommendation(title: "Here"), reason: "r", repoPath: "team/ios")
        store.addRejection(makeRecommendation(title: "Elsewhere"), reason: "r", repoPath: "other/app")

        let section = try #require(store.feedbackPromptSection(repoPath: "team/ios"))
        let recent = try #require(section.components(separatedBy: "## Previously Rejected Recommendations").last)
        #expect(recent.contains("Here"))
        #expect(!section.contains("Elsewhere"))
    }

    @Test("A repository with only posted findings still gets no other repository's rejections")
    func acceptedHistoryScopesRejections() {
        let store = FeedbackStore(storage: MockStorage())
        store.addAcceptance(makeRecommendation(title: "Posted here"), repoPath: "team/ios")
        store.addRejection(makeRecommendation(title: "Elsewhere"), repoPath: "other/app")
        #expect(store.feedbackPromptSection(repoPath: "team/ios")?.contains("Elsewhere") != true)
    }

    @Test("Feedback records keep their PR and review, and files saved before the review field still load")
    func recordsCarryReview() throws {
        let storage = MockStorage()
        let accepted = MockStorage()
        let reviewId = UUID()
        let store = FeedbackStore(storage: storage, acceptedStorage: accepted)
        let prURL = "https://github.com/o/r/pull/1"
        store.addRejection(makeRecommendation(title: "No"), prURL: prURL, repoPath: "o/r", reviewId: reviewId)
        store.addAcceptances([makeRecommendation(title: "Yes")], repoPath: "o/r", prURL: prURL, reviewId: reviewId)
        let reloaded = FeedbackStore(storage: storage, acceptedStorage: accepted)
        #expect(reloaded.rejectedRecommendations.first?.reviewId == reviewId)
        #expect(reloaded.acceptedRecommendations.first?.reviewId == reviewId)
        #expect(reloaded.acceptedRecommendations.first?.prURL == prURL)

        let legacy = MockStorage()
        let legacyAccepted = MockStorage()
        let old = FeedbackStore(storage: legacy, acceptedStorage: legacyAccepted)
        old.addRejection(makeRecommendation(title: "Old"))
        old.addAcceptance(makeRecommendation(title: "Old yes"), repoPath: nil)
        let stripped = { (data: Data?) throws -> Data in
            let text = try #require(data.flatMap { String(bytes: $0, encoding: .utf8) })
            #expect(!text.contains("reviewId"), "an unset review is not written")
            return Data(text.utf8)
        }
        legacy.data = try stripped(legacy.data)
        legacyAccepted.data = try stripped(legacyAccepted.data)
        let read = FeedbackStore(storage: legacy, acceptedStorage: legacyAccepted)
        #expect(!read.rejectedReadFailed && !read.acceptedReadFailed)
        #expect(read.count == 1 && read.acceptedRecommendations.count == 1)
    }

    @Test("persistence round-trip")
    func persistenceRoundTrip() {
        let storage = MockStorage()

        // Create store and add data
        let store1 = FeedbackStore(storage: storage)
        store1.addRejection(makeRecommendation(title: "Persisted"), reason: "Test reason")

        // Create new store with same storage (simulates app restart)
        let store2 = FeedbackStore(storage: storage)

        #expect(store2.count == 1)
        #expect(store2.rejectedRecommendations.first?.originalRecommendation.title == "Persisted")
        #expect(store2.rejectedRecommendations.first?.reason == "Test reason")
    }
}

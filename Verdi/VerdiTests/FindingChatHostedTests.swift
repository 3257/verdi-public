import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Verdi

/// The finding chat sheet with a saved conversation, loaded before hosting as the other hosted
/// screens are, so the render is the sheet's layout and nothing else
@Suite("Finding chat, hosted", .serialized)
@MainActor
struct FindingChatHostedTests {
    private final class MemoryStorage: StorageProvider, @unchecked Sendable {
        // Accessed only from the MainActor test that owns it
        var data: Data?
        func load() throws -> Data? { data }
        func save(_ data: Data) throws { self.data = data }
    }

    @Test("A chat shows each question, its answer and its cost, and the chat's total")
    func savedChat() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appending(path: "hosted-chat-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ReviewedPRStore(storage: MemoryStorage(), reviewsDirectory: directory)
        let review = ReviewedPR(prNumber: "7", prTitle: "Fixture", prURL: URL(string: "https://github.com/o/r/pull/7")!,
                                repoPath: "o/r", author: "author",
                                reviewedAt: Date(timeIntervalSince1970: 1_790_000_000),
                                reviewFilePath: "pr-7.md", commitSha: "abc1234")
        let finding = PRRecommendation(file: "A.swift", line: 12, type: .bug, severity: .warning,
                                       title: "Force unwrap of the cache", comment: "The cache may be nil.")
        var chat = FindingChat(recommendationId: finding.id, sessionId: "chat-session", providerType: .claudeCode,
                               startedFromReviewer: true, updatedAt: Date(timeIntervalSince1970: 1_790_000_000))
        for (question, answer, cost) in [
            ("Is this reachable on cold start?", "Yes. `load()` runs before `prepare()` sets the cache.", 0.08),
            ("Would `guard let` be enough?", "It avoids the crash, but the caller then shows an empty list.", 0.04)
        ] {
            var turn = FindingChatTurn(question: question, askedAt: Date(timeIntervalSince1970: 1_790_000_000))
            turn.answer = answer
            turn.usage = ReviewUsage(costUSD: cost, turns: 1)
            turn.answeredAt = Date(timeIntervalSince1970: 1_790_000_060)
            chat.turns.append(turn)
        }
        try await store.saveFindingChat(chat, for: review)
        await FindingChatCenter.shared.load(for: review, store: store)

        let host = NSHostingView(rootView: FindingChatSheet(finding: finding, review: review, store: store)
            .hostedForSnapshot(.light))
        let window = HostedWindow(host, size: CGSize(width: 720, height: 560), scheme: .light)
        try ViewSnapshot.expectMatch("finding-chat-light", window.render())
    }
}

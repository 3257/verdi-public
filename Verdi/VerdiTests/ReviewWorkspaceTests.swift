import Foundation
import Testing
@testable import Verdi

/// The review screen and its diff window share one workspace per review, so a selection or a
/// posted mark made in one is what the other shows, and a finding cannot be posted twice.
@Suite("Review workspace")
@MainActor
struct ReviewWorkspaceTests {
    @Test("Both surfaces get the same workspace for a review, and a new one after eviction")
    func registrySharesAndEvicts() {
        let registry = ReviewWorkspaceRegistry(capacity: 2)
        let first = UUID(), second = UUID(), third = UUID()
        let workspace = registry.workspace(for: first)
        #expect(registry.workspace(for: first) === workspace)

        _ = registry.workspace(for: second)
        _ = registry.workspace(for: first)
        _ = registry.workspace(for: third)
        // The least recently used review goes; the one just used stays
        #expect(registry.workspace(for: first) === workspace)
        let reloadedSecond = registry.workspace(for: second)
        #expect(registry.workspace(for: second) === reloadedSecond)
    }

    @Test("A later load keeps selections and edits but takes posted marks from the store")
    func reloadKeepsSelectionsAndMarksPosted() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "workspace-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.reviewMarkdown.write(to: directory.appending(path: "pr-7.md"), atomically: true, encoding: .utf8)

        let store = ReviewedPRStore(storage: WorkspaceMemoryStorage(), reviewsDirectory: directory)
        let review = ReviewedPR(prNumber: "7", prTitle: "Fixture", prURL: URL(string: "https://github.com/o/r/pull/7")!,
                                repoPath: "o/r", author: "author", reviewedAt: Date(), reviewFilePath: "pr-7.md",
                                commitSha: "abc1234")
        store.add(review)

        let workspace = ReviewWorkspace(reviewId: review.id)
        await workspace.load(review, store: store)
        #expect(workspace.isLoaded)
        #expect(workspace.findingState.recommendations.map(\.title) == ["First finding", "Second finding"])

        let first = try #require(workspace.findingState.recommendations.first)
        let second = try #require(workspace.findingState.recommendations.last)
        workspace.findingState.toggleApproval(id: first.id)
        workspace.findingState.toggleApproval(id: second.id)
        workspace.findingState.recommendations[1].comment = "Edited before posting"

        store.markRecommendationsPosted(reviewId: review.id, recommendationIds: [first.id.uuidString])
        await workspace.load(review, store: store)

        let reloaded = workspace.findingState.recommendations
        #expect(reloaded[0].isApplied)
        #expect(!reloaded[0].isApproved, "A posted finding is no longer selected")
        #expect(reloaded[1].isApproved, "Another surface's selection survives a reload")
        #expect(reloaded[1].comment == "Edited before posting")
    }

    @Test("The posted filter splits findings by whether they were posted")
    func postedFilter() {
        var posted = PRRecommendation(file: "a.swift", line: 1, title: "Posted", comment: "")
        posted.isApplied = true
        let open = PRRecommendation(file: "a.swift", line: 2, title: "Open", comment: "")
        #expect(PostedFindingFilter.posted.includes(posted))
        #expect(!PostedFindingFilter.posted.includes(open))
        #expect(PostedFindingFilter.notPosted.includes(open))
        #expect(!PostedFindingFilter.notPosted.includes(posted))
    }

    private static let reviewMarkdown = """
    # Review: PR #7

    ## Summary
    Fixture review.

    <recommendations>
    [
      {"file": "a.swift", "line": 3, "type": "bug", "severity": "critical", "confidence": "high", "title": "First finding", "comment": "One."},
      {"file": "b.swift", "line": 9, "type": "bug", "severity": "warning", "confidence": "medium", "title": "Second finding", "comment": "Two."}
    ]
    </recommendations>
    """
}

/// Accessed only by its MainActor-owned store.
private final class WorkspaceMemoryStorage: StorageProvider, @unchecked Sendable {
    private var data: Data?
    func load() throws -> Data? { data }
    func save(_ data: Data) throws { self.data = data }
}

// MARK: - Workspace Lifetime and Cached Checks

@Suite("Review workspace lifetime")
@MainActor
struct ReviewWorkspaceLifetimeTests {
    @Test("A pinned workspace outlives the registry's capacity")
    func pinnedWorkspaceIsNotEvicted() {
        let registry = ReviewWorkspaceRegistry(capacity: 2)
        let shown = UUID()
        let workspace = registry.workspace(for: shown)
        registry.pin(shown)
        for _ in 0..<5 { _ = registry.workspace(for: UUID()) }
        #expect(registry.workspace(for: shown) === workspace)

        registry.unpin(shown)
        for _ in 0..<5 { _ = registry.workspace(for: UUID()) }
        #expect(registry.workspace(for: shown) !== workspace)
    }

    @Test("The external-comment check is kept per discussion snapshot and finding set")
    func externalCommentMatchesAreCached() {
        let workspace = ReviewWorkspace(reviewId: UUID())
        let first = PRRecommendation(file: "a.swift", line: 1, title: "First", comment: "")
        let second = PRRecommendation(file: "a.swift", line: 9, title: "Second", comment: "")
        let snapshot = ReviewConversationSnapshot(capturedAt: Date(timeIntervalSince1970: 100), threads: [])
        let comment = ReviewConversationComment(id: "c1", author: "someone", authorKind: .person, body: "Same",
                                                createdAt: Date(timeIntervalSince1970: 50), url: nil)
        let match = ExternalCommentDuplicate(comment: comment, filePath: "a.swift", line: 1)
        let key = ExternalCommentCheckKey(conversation: snapshot, recommendations: [first, second])
        workspace.rememberExternalCommentMatches([first.id: [match]], for: key)

        var edited = second
        edited.comment = "Edited after the check"
        let afterEdit = ExternalCommentCheckKey(conversation: snapshot, recommendations: [first, edited])
        #expect(workspace.externalCommentMatches(for: afterEdit) == [first.id: [match]])
        let afterDrop = ExternalCommentCheckKey(conversation: snapshot, recommendations: [second])
        #expect(workspace.externalCommentMatches(for: afterDrop) == [:], "Dropping a finding keeps the others' answer")
        let added = PRRecommendation(file: "b.swift", line: 2, title: "New", comment: "")
        let withAdded = ExternalCommentCheckKey(conversation: snapshot, recommendations: [first, added])
        #expect(workspace.externalCommentMatches(for: withAdded) == nil)
        let newer = ReviewConversationSnapshot(capturedAt: Date(timeIntervalSince1970: 200), threads: [])
        let newerKey = ExternalCommentCheckKey(conversation: newer, recommendations: [first, second])
        #expect(workspace.externalCommentMatches(for: newerKey) == nil)
    }
}

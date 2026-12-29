import Foundation
import Testing
@testable import Verdi

/// Posting saves each inline finding's GitHub comment id, so its thread can be read back exactly
@Suite("Posted comment ids")
@MainActor
struct PostedCommentIdTests {
    @Test("Each inline finding keeps the id of the comment GitHub created for it")
    func savesCommentIds() async {
        let one = inlineFinding(line: 2, title: "One"), two = inlineFinding(line: 3, title: "Two")
        let grouped = await makePostingCoordinator(log: TransportLog())
            .post([one, two], verdict: .comment, summary: nil)
        #expect(grouped.commentIds == [one.id: 500, two.id: 501], "matched by file and body, whatever GitHub's order")

        let fallback = await makePostingCoordinator(log: TransportLog(), failReview: true)
            .post([one, generalFinding()], verdict: .comment, summary: nil)
        #expect(fallback.commentIds == [one.id: 1002], "a general comment has no thread to follow")
    }

    @Test("A comment pairs with one finding only, and the gh response yields the created id")
    func commentMatchingAndParsing() {
        let first = UUID(), second = UUID()
        let comments = [GitHubService.PostedReviewComment(id: 7, path: "a.swift", body: "Same")]
        let ids = ReviewPostingCoordinator.matchComments(
            [.init(findingId: first, file: "a.swift", body: "Same"),
             .init(findingId: second, file: "a.swift", body: "Same")], to: comments)
        #expect(ids == [first: 7])
        #expect(GitHubService.createdId(from: Data(#"{"id": 42, "body": "x"}"#.utf8)) == 42)
        #expect(GitHubService.createdId(from: Data("not json".utf8)) == nil)
        let lines = Data((#"{"id":1,"path":"a.swift","body":"Line one\nline two"}"#
                          + "\n" + #"{"id":2,"path":null,"body":"B"}"#).utf8)
        #expect(GitHubService.parsePostedReviewComments(lines) == [
            .init(id: 1, path: "a.swift", body: "Line one\nline two"), .init(id: 2, path: nil, body: "B")
        ])
    }
}

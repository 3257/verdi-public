import Testing
import Foundation
@testable import Verdi

/// Covers the pieces behind posting selected findings as one GitHub review: the payload
/// `postReview` sends, which findings can be anchored to the diff, and the self-approval rule.
@Suite("Review Posting Tests")
struct ReviewPostingTests {

    // MARK: - reviewBody payload shape

    @Suite("reviewBody")
    struct ReviewBodyTests {
        private func decode(_ json: String) throws -> [String: Any] {
            let data = Data(json.utf8)
            let object = try JSONSerialization.jsonObject(with: data)
            return try #require(object as? [String: Any])
        }

        @Test("Body-only review carries an empty comments array")
        func bodyOnlyReview() throws {
            let json = try GitHubService.reviewBody(commitSha: "abc123", body: "Looks fine overall.",
                                                    event: .comment, comments: [])
            let object = try decode(json)
            #expect(object["commit_id"] as? String == "abc123")
            #expect(object["body"] as? String == "Looks fine overall.")
            #expect(object["event"] as? String == "COMMENT")
            let comments = try #require(object["comments"] as? [[String: Any]])
            #expect(comments.isEmpty)
        }

        @Test("Single-line comment carries no start_line")
        func singleLineComment() throws {
            let comment = GitHubService.ReviewInlineComment(body: "Fix this", file: "a.swift", line: 12)
            let json = try GitHubService.reviewBody(commitSha: "abc123", body: "",
                                                    event: .requestChanges, comments: [comment])
            let object = try decode(json)
            #expect(object["event"] as? String == "REQUEST_CHANGES")
            let comments = try #require(object["comments"] as? [[String: Any]])
            let posted = try #require(comments.first)
            #expect(posted["path"] as? String == "a.swift")
            #expect(posted["line"] as? Int == 12)
            #expect(posted["side"] as? String == "RIGHT")
            #expect(posted["start_line"] == nil)
            #expect(posted["start_side"] == nil)
        }

        @Test("Multi-line comment carries start_line and start_side")
        func multiLineComment() throws {
            let comment = GitHubService.ReviewInlineComment(body: "Suggestion", file: "b.swift", line: 20, endLine: 23)
            let json = try GitHubService.reviewBody(commitSha: "abc123", body: "", event: .approve, comments: [comment])
            let object = try decode(json)
            let comments = try #require(object["comments"] as? [[String: Any]])
            let posted = try #require(comments.first)
            #expect(posted["start_line"] as? Int == 20)
            #expect(posted["start_side"] as? String == "RIGHT")
            #expect(posted["line"] as? Int == 23)
            #expect(posted["side"] as? String == "RIGHT")
        }

        @Test("Several comments each keep their own path and line")
        func multipleComments() throws {
            let comments = [
                GitHubService.ReviewInlineComment(body: "First", file: "a.swift", line: 5),
                GitHubService.ReviewInlineComment(body: "Second", file: "b.swift", line: 9)
            ]
            let json = try GitHubService.reviewBody(commitSha: "sha", body: "", event: .comment, comments: comments)
            let object = try decode(json)
            let posted = try #require(object["comments"] as? [[String: Any]])
            #expect(posted.count == 2)
            #expect(posted[0]["path"] as? String == "a.swift")
            #expect(posted[0]["line"] as? Int == 5)
            #expect(posted[1]["path"] as? String == "b.swift")
            #expect(posted[1]["line"] as? Int == 9)
        }

        @Test("Body text with quotes and newlines still yields valid JSON")
        func escapesBody() throws {
            let comment = GitHubService.ReviewInlineComment(body: "Say \"hi\"\nnext line", file: "a.swift", line: 1)
            let json = try GitHubService.reviewBody(commitSha: "sha", body: "Review says \"ok\"",
                                                    event: .comment, comments: [comment])
            let object = try decode(json)
            #expect(object["body"] as? String == "Review says \"ok\"")
            let comments = try #require(object["comments"] as? [[String: Any]])
            #expect(comments.first?["body"] as? String == "Say \"hi\"\nnext line")
        }

        @Test("A quote in a path and control characters in a comment round-trip unchanged")
        func escapesPathAndControlCharacters() throws {
            let path = "dir/we\"ird\\name.swift"
            let text = "colour \u{1b}[31mred\u{1b}[0m, bell \u{07}, nul-ish \u{01}"
            let comment = GitHubService.ReviewInlineComment(body: text, file: path, line: 3, endLine: 4)
            let review = try decode(
                GitHubService.reviewBody(commitSha: "sha", body: text, event: .comment, comments: [comment])
            )
            #expect(review["body"] as? String == text)
            #expect(review.keys.sorted() == ["body", "comments", "commit_id", "event"], "no injected keys")
            let posted = try #require((review["comments"] as? [[String: Any]])?.first)
            #expect(posted["path"] as? String == path)
            #expect(posted["body"] as? String == text)

            let inline = try decode(
                GitHubService.inlineCommentBody(body: text, commitSha: "sha", file: path, line: 3, endLine: nil)
            )
            #expect(inline["path"] as? String == path)
            #expect(inline["body"] as? String == text)
            #expect(inline.keys.sorted() == ["body", "commit_id", "line", "path", "side"])
        }

        @Test("Token-shaped strings are masked in the review body and every comment")
        func masksTokenShapedText() throws {
            let comment = GitHubService.ReviewInlineComment(
                body: "The token ghp_abcdefghijklmnopqrstuvwxyz0123 leaked here",
                file: "a.swift", line: 1
            )
            let json = try GitHubService.reviewBody(
                commitSha: "sha",
                body: "Agent printed github_pat_ABCDEFGHIJKLMNOPQRSTUVWXYZ012345 in its output",
                event: .comment,
                comments: [comment]
            )
            let object = try decode(json)
            #expect(object["body"] as? String == "Agent printed <token> in its output")
            let comments = try #require(object["comments"] as? [[String: Any]])
            #expect(comments.first?["body"] as? String == "The token <token> leaked here")
            #expect(!json.contains("ghp_abcdefghijklmnopqrstuvwxyz0123"), "The raw token must not appear in the payload")
            #expect(!json.contains("github_pat_ABCDEFGHIJKLMNOPQRSTUVWXYZ012345"), "The raw token must not appear in the payload")
        }

        @Test("Bearer headers in review text are masked")
        func masksBearerHeaders() throws {
            let json = try GitHubService.reviewBody(
                commitSha: "sha",
                body: "Authorization: Bearer abc.def.ghi is a secret",
                event: .comment,
                comments: []
            )
            let object = try decode(json)
            #expect(object["body"] as? String == "Authorization: Bearer <token> is a secret")
        }
    }

    // MARK: - partitionForReview

    @Suite("partitionForReview")
    struct PartitionForReviewTests {
        /// One file, one hunk: an unchanged line 1, added lines 2, then an unchanged closing
        /// line 3 -- new-side line numbers 1, 2, 3 exist in the diff.
        private func diffWithAddition(file: String = "a.swift") -> PRDiff {
            let lines = [
                DiffLine(type: .context, content: "func foo() {", oldLineNumber: 1, newLineNumber: 1),
                DiffLine(type: .addition, content: "    added()", newLineNumber: 2),
                DiffLine(type: .context, content: "}", oldLineNumber: 2, newLineNumber: 3)
            ]
            let hunk = DiffHunk(header: "@@ -1,2 +1,3 @@", oldStart: 1, oldCount: 2, newStart: 1, newCount: 3, lines: lines)
            return PRDiff(files: [FileDiff(oldPath: file, newPath: file, hunks: [hunk])])
        }

        /// One file, one hunk that only removes lines: new-side line 10 exists, but the removed
        /// lines' own numbers (11-13) never appear on the new side.
        private func diffWithRemoval(file: String = "a.swift") -> PRDiff {
            let lines = [
                DiffLine(type: .context, content: "func foo() {", oldLineNumber: 10, newLineNumber: 10),
                DiffLine(type: .deletion, content: "    removed1()", oldLineNumber: 11),
                DiffLine(type: .deletion, content: "    removed2()", oldLineNumber: 12),
                DiffLine(type: .deletion, content: "    removed3()", oldLineNumber: 13)
            ]
            let hunk = DiffHunk(header: "@@ -10,4 +10,1 @@", oldStart: 10, oldCount: 4, newStart: 10, newCount: 1, lines: lines)
            return PRDiff(files: [FileDiff(oldPath: file, newPath: file, hunks: [hunk])])
        }

        @Test("A finding on an added line stays inline")
        func addedLineStaysInline() {
            let finding = PRRecommendation(file: "a.swift", line: 2, title: "Check this", comment: "Looks off")
            let result = GitHubService.partitionForReview(findings: [finding], diff: diffWithAddition())
            #expect(result.inline == [finding])
            #expect(result.unanchored.isEmpty)
        }

        @Test("A finding on a removed line moves to the body")
        func removedLineMoves() {
            let finding = PRRecommendation(file: "a.swift", line: 11, title: "Check this", comment: "Looks off")
            let result = GitHubService.partitionForReview(findings: [finding], diff: diffWithRemoval())
            #expect(result.inline.isEmpty)
            #expect(result.unanchored == [finding])
        }

        @Test("A suggestion whose end line falls past the hunk moves to the body")
        func endLinePastHunkMoves() {
            var finding = PRRecommendation(file: "a.swift", line: 2, title: "Check this", comment: "Looks off")
            finding.applySuggestion(DiffSuggestion(path: "a.swift", startLine: 2, lineCount: 3, replacement: "one\ntwo\nthree"))
            // The suggestion covers new lines 2-4, but the diff only reaches line 3.
            let result = GitHubService.partitionForReview(findings: [finding], diff: diffWithAddition())
            #expect(result.inline.isEmpty)
            #expect(result.unanchored == [finding])
        }

        @Test("A suggestion whose whole range sits in the diff stays inline")
        func suggestionFullyOnDiffStaysInline() {
            var finding = PRRecommendation(file: "a.swift", line: 2, title: "Check this", comment: "Looks off")
            finding.applySuggestion(DiffSuggestion(path: "a.swift", startLine: 2, lineCount: 2, replacement: "one\ntwo"))
            // The suggestion covers new lines 2-3, both present in the diff.
            let result = GitHubService.partitionForReview(findings: [finding], diff: diffWithAddition())
            #expect(result.inline == [finding])
            #expect(result.unanchored.isEmpty)
        }

        @Test("A finding with no file is unanchored")
        func noFileIsUnanchored() {
            let finding = PRRecommendation(title: "General note", comment: "Something worth saying")
            let result = GitHubService.partitionForReview(findings: [finding], diff: diffWithAddition())
            #expect(result.inline.isEmpty)
            #expect(result.unanchored == [finding])
        }

        @Test("Mixed findings keep their relative order in each group")
        func mixedFindingsPreserveOrder() {
            let inlineOne = PRRecommendation(file: "a.swift", line: 1, title: "First", comment: "a")
            let general = PRRecommendation(title: "Second", comment: "b")
            let inlineTwo = PRRecommendation(file: "a.swift", line: 3, title: "Third", comment: "c")
            let removed = PRRecommendation(file: "a.swift", line: 11, title: "Fourth", comment: "d")

            let result = GitHubService.partitionForReview(
                findings: [inlineOne, general, inlineTwo, removed],
                diff: diffWithAddition()
            )
            #expect(result.inline == [inlineOne, inlineTwo])
            #expect(result.unanchored == [general, removed])
        }
    }

    // MARK: - canApprove

    @Suite("canApprove")
    struct CanApproveTests {
        @Test("Approve is offered when the poster is not the author")
        func offeredForSomeoneElse() {
            #expect(GitHubService.canApprove(author: "octocat", posterLogin: "reviewer") == true)
        }

        @Test("Approve is hidden when the poster is the author")
        func hiddenForSelf() {
            #expect(GitHubService.canApprove(author: "octocat", posterLogin: "octocat") == false)
        }

        @Test("Login comparison ignores case")
        func caseInsensitive() {
            #expect(GitHubService.canApprove(author: "Octocat", posterLogin: "octoCat") == false)
        }

        @Test("An unknown poster identity does not hide Approve")
        func unknownIdentityLeavesApproveOffered() {
            #expect(GitHubService.canApprove(author: "octocat", posterLogin: nil) == true)
        }
    }

    // MARK: - posted verdict persistence

    @Suite("posted verdict persistence")
    @MainActor
    struct PostedVerdictPersistenceTests {
        final class InMemoryStorage: StorageProvider, @unchecked Sendable {
            var storedData: Data?
            func load() throws -> Data? { storedData }
            func save(_ data: Data) throws { storedData = data }
        }

        @Test("Marking findings posted records the ids and verdict, and survives reload")
        func markPostedPersistsVerdict() {
            let storage = InMemoryStorage()
            let store = ReviewedPRStore(storage: storage, reviewsDirectory: ReviewedPRStoreTests.disposableReviewsDirectory())
            let review = ReviewedPR(
                prNumber: "9",
                prTitle: "Fix it",
                prURL: URL(string: "https://github.com/owner/repo/pull/9")!,
                repoPath: "owner/repo",
                author: "octocat",
                reviewedAt: Date(),
                reviewFilePath: "pr-9-owner.md"
            )
            store.add(review)

            store.markRecommendationsPosted(
                reviewId: review.id,
                recommendationIds: ["a", "b"],
                verdict: GitHubService.ReviewVerdict.requestChanges.rawValue
            )

            #expect(store.postedRecommendationIds(for: review.id) == ["a", "b"])
            #expect(store.review(withId: review.id)?.postedVerdict == "REQUEST_CHANGES")
            #expect(store.review(withId: review.id)?.hasPostedReview == true)

            // Posting more findings adds only the new ids and keeps the verdict.
            store.markRecommendationsPosted(
                reviewId: review.id,
                recommendationIds: ["b", "c"],
                verdict: GitHubService.ReviewVerdict.requestChanges.rawValue
            )
            #expect(store.postedRecommendationIds(for: review.id) == ["a", "b", "c"])

            // Reload from the same backing storage, as if the app relaunched.
            store.flushPendingWrites()
            let reloaded = ReviewedPRStore(storage: storage, reviewsDirectory: ReviewedPRStoreTests.disposableReviewsDirectory())
            #expect(reloaded.review(withId: review.id)?.postedVerdict == "REQUEST_CHANGES")
            #expect(reloaded.postedRecommendationIds(for: review.id) == ["a", "b", "c"])
        }
    }

    // MARK: - posting selection

    @Suite("posting selection")
    struct PostingSelectionTests {
        private func finding(_ approved: Bool, _ applied: Bool, title: String) -> PRRecommendation {
            var item = PRRecommendation(title: title, comment: "c")
            item.isApproved = approved
            item.isApplied = applied
            return item
        }

        @Test("Only chosen, not-yet-posted findings are sent, in order")
        func eligible() {
            let a = finding(true, false, title: "A")
            let b = finding(false, false, title: "B")
            let c = finding(true, true, title: "C")   // already posted
            let d = finding(true, false, title: "D")
            #expect(ReviewPostingSelection.eligible([a, b, c, d]).map(\.id) == [a.id, d.id])
        }

        @Test("Only the ids reported posted become applied; the rest keep their selection")
        func applyingOnlyPosted() {
            let one = finding(true, false, title: "One")
            let two = finding(true, false, title: "Two")
            let after = ReviewPostingSelection.applying(postedIds: [one.id], to: [one, two])
            #expect(after[0].isApplied && !after[0].isApproved)
            #expect(!after[1].isApplied && after[1].isApproved,
                    "a finding that was not posted keeps its selection for retry")
        }

        @Test("A failed post (no posted ids) leaves every finding unchanged and retryable")
        func failureKeepsSelection() {
            let one = finding(true, false, title: "One")
            let two = finding(true, false, title: "Two")
            let after = ReviewPostingSelection.applying(postedIds: [], to: [one, two])
            #expect(after == [one, two])
            #expect(ReviewPostingSelection.eligible(after).count == 2, "the same set can be retried")
        }
    }
}

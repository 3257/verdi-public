import Testing
import Foundation
@testable import Verdi

/// Records what a post actually sent, from inside the injected transport's `@Sendable` closures.
actor TransportLog {
    struct ReviewCall: Sendable {
        var commitSha: String
        var body: String
        var event: GitHubService.ReviewVerdict
        var comments: [GitHubService.ReviewInlineComment]
    }

    struct InlineCall: Sendable {
        var commitSha: String?
        var body: String
        var file: String
        var line: Int
        var endLine: Int?
    }

    private(set) var reviewCalls: [ReviewCall] = []
    private(set) var inlineCalls: [InlineCall] = []
    private(set) var commentCalls: [String] = []
    private(set) var headFetches = 0
    private(set) var replyCalls: [(rootId: Int, body: String)] = []

    func recordReview(_ call: ReviewCall) { reviewCalls.append(call) }
    func recordInline(_ call: InlineCall) { inlineCalls.append(call) }
    func recordComment(_ body: String) { commentCalls.append(body) }
    func recordHeadFetch() { headFetches += 1 }
    func recordReply(rootId: Int, body: String) { replyCalls.append((rootId, body)) }
}

/// One file, one hunk: new-side lines 1 (context), 2 (added) and 3 (context) exist in the diff.
func postingDiff() -> PRDiff {
    let lines = [
        DiffLine(type: .context, content: "func foo() {", oldLineNumber: 1, newLineNumber: 1),
        DiffLine(type: .addition, content: "    added()", newLineNumber: 2),
        DiffLine(type: .context, content: "}", oldLineNumber: 2, newLineNumber: 3)
    ]
    let hunk = DiffHunk(header: "@@ -1,2 +1,3 @@", oldStart: 1, oldCount: 2, newStart: 1, newCount: 3, lines: lines)
    return PRDiff(files: [FileDiff(oldPath: "a.swift", newPath: "a.swift", hunks: [hunk])])
}

@MainActor
func makePostingCoordinator(
    log: TransportLog,
    failReview: Bool = false,
    reviewFailure: String = "gh: Validation Failed (HTTP 422)",
    failVerdictReview: Bool = false,
    failInlineFiles: Set<String> = [],
    failGeneralComments: Bool = false,
    failReplies: Bool = false,
    knownCommitSha: String? = "known-sha",
    severityScheme: SeverityScheme = .standard,
    diff: @escaping @Sendable () throws -> PRDiff = { postingDiff() }
) -> ReviewPostingCoordinator {
    let transport = ReviewPostingCoordinator.Transport(
        postReview: { commitSha, body, event, comments in
            await log.recordReview(.init(commitSha: commitSha, body: body, event: event, comments: comments))
            // The first call is the grouped review; a later one is the fallback's verdict
            let isGrouped = await log.reviewCalls.count == 1
            if isGrouped ? failReview : failVerdictReview {
                throw GitHubService.GitHubError.cliError(isGrouped ? reviewFailure : "gh: Validation Failed (HTTP 422)")
            }
            return isGrouped ? 900 : nil
        },
        postInlineComment: { commitSha, body, file, line, endLine in
            await log.recordInline(.init(commitSha: commitSha, body: body, file: file, line: line, endLine: endLine))
            if failInlineFiles.contains(file) { throw GitHubService.GitHubError.cliError("gh: Validation Failed (HTTP 422)") }
            return 1000 + line
        },
        postPRComment: { body in
            await log.recordComment(body)
            if failGeneralComments { throw GitHubService.GitHubError.cliError("gh: server error") }
        },
        fetchDiff: { try diff() },
        fetchHeadCommit: {
            await log.recordHeadFetch()
            return "fetched-sha"
        },
        fetchReviewComments: { reviewId in
            // GitHub returns the comments of review 900 in its own order, with CRLF line endings
            guard reviewId == 900 else { return [] }
            return await log.reviewCalls.first?.comments.enumerated().reversed().map { index, comment in
                GitHubService.PostedReviewComment(id: 500 + index, path: comment.file,
                                                  body: comment.body.replacing("\n", with: "\r\n"))
            } ?? []
        },
        replyToThread: { rootId, body in
            await log.recordReply(rootId: rootId, body: body)
            if failReplies { throw ReviewConversationService.ActionError.requestFailed }
        }
    )
    return ReviewPostingCoordinator(
        transport: transport,
        severityScheme: severityScheme,
        knownCommitSha: knownCommitSha,
        prNumber: "1",
        repoPath: "owner/repo"
    )
}

func inlineFinding(line: Int = 2, title: String = "Check this") -> PRRecommendation {
    PRRecommendation(file: "a.swift", line: line, title: title, comment: "Looks off")
}

func generalFinding(title: String = "General note") -> PRRecommendation {
    PRRecommendation(title: title, comment: "Something worth saying")
}

/// Covers the two posting paths and the fallback between them: one grouped review, one call per
/// finding when GitHub refuses it, and the off-line re-post when an inline comment is refused.
@Suite("Review Posting Coordinator")
@MainActor
struct ReviewPostingCoordinatorTests {

    @Test("A finding with a thread target posts as a reply there and stays out of the review")
    func threadReplyPostsInTheExistingThread() async {
        let log = TransportLog()
        let coordinator = makePostingCoordinator(log: log)
        let own = inlineFinding(line: 2, title: "Own")
        let repeated = inlineFinding(line: 3, title: "Repeated")

        let outcome = await coordinator.post([own, repeated], verdict: .comment, summary: nil,
                                             threadReplies: [repeated.id: ThreadReply(rootCommentId: 4001, body: "Also affects the news list.")])

        #expect(Set(outcome.postedIds) == [own.id, repeated.id])
        #expect(outcome.postingError == nil)
        #expect(outcome.successMessage
                == "Posted as one review: 1 inline, 0 in the body. Added 1 finding to an existing thread.")
        let reviewCalls = await log.reviewCalls
        #expect(reviewCalls.count == 1)
        #expect(reviewCalls.first?.comments.map(\.line) == [2])
        let replies = await log.replyCalls
        #expect(replies.map(\.rootId) == [4001])
        #expect(replies.first?.body == "Also affects the news list.")
    }

    @Test("Replies alone make no review call")
    func threadRepliesAloneSkipTheReview() async {
        let log = TransportLog()
        let coordinator = makePostingCoordinator(log: log)
        let repeated = inlineFinding()

        let outcome = await coordinator.post([repeated], verdict: .comment, summary: nil,
                                             threadReplies: [repeated.id: ThreadReply(rootCommentId: 4001, body: "Also affects the news list.")])

        #expect(outcome.postedIds == [repeated.id])
        #expect(outcome.postedVerdict == .comment)
        #expect(outcome.successMessage == "Added 1 finding to an existing thread.")
        #expect(await log.reviewCalls.isEmpty)
        #expect(await log.replyCalls.count == 1)
    }

    @Test("Without a draft the reply is the finding's comment alone")
    func threadReplyWithoutDraftPostsTheComment() async {
        let log = TransportLog()
        let coordinator = makePostingCoordinator(log: log)
        let repeated = inlineFinding()

        _ = await coordinator.post([repeated], verdict: .comment, summary: nil,
                                   threadReplies: [repeated.id: ThreadReply(rootCommentId: 4001, body: nil)])

        #expect(await log.replyCalls.first?.body == "Looks off")
    }

    @Test("A draft answer becomes a reply, nothing to add, or no draft")
    func threadReplyDraftParsing() {
        #expect(ThreadReplyDrafter.parse("  Also affects the news list.\n") == .ready("Also affects the news list."))
        #expect(ThreadReplyDrafter.parse("NOTHING_TO_ADD") == .nothingToAdd)
        #expect(ThreadReplyDrafter.parse(" \n") == .unavailable)
        let finding = inlineFinding(title: "Theme ships without a flag")
        let comment = ReviewConversationComment(id: "c1", author: "sam", authorKind: .person,
                                                body: "Needs a flag", createdAt: Date())
        let prompt = ThreadReplyDrafter.buildPrompt(
            finding: finding, comments: [ExternalCommentDuplicate(comment: comment, filePath: "a.swift", line: 2)]
        )
        #expect(prompt.contains("FINDING: Theme ships without a flag") && prompt.contains("@sam: Needs a flag"))
    }

    @Test("A refused reply leaves its finding unposted and names it")
    func failedThreadReplyIsNotPosted() async {
        let log = TransportLog()
        let coordinator = makePostingCoordinator(log: log, failReplies: true)
        let own = inlineFinding(line: 2, title: "Own")
        let repeated = inlineFinding(line: 3, title: "Repeated")

        let outcome = await coordinator.post([own, repeated], verdict: .comment, summary: nil,
                                             threadReplies: [repeated.id: ThreadReply(rootCommentId: 4001, body: "Also affects the news list.")])

        #expect(outcome.postedIds == [own.id])
        #expect(outcome.postingError?.contains("Repeated") == true)
        #expect(outcome.errors.count == 1)
    }

    @Test("A grouped review posts every finding inline in one call")
    func groupedSucceeds() async {
        let log = TransportLog()
        let coordinator = makePostingCoordinator(log: log)
        let findings = [inlineFinding(line: 2, title: "One"), inlineFinding(line: 3, title: "Two")]

        let outcome = await coordinator.post(findings, verdict: .comment, summary: "Overall fine")

        #expect(outcome.usedFallback == false)
        #expect(outcome.postingError == nil)
        #expect(outcome.movedOffLineNotice == nil)
        #expect(Set(outcome.postedIds) == Set(findings.map(\.id)))
        #expect(outcome.successMessage == "Posted as one review: 2 inline, 0 in the body.")

        let reviewCalls = await log.reviewCalls
        #expect(reviewCalls.count == 1)
        #expect(reviewCalls.first?.comments.count == 2)
        #expect(reviewCalls.first?.body == "Overall fine")
        #expect(reviewCalls.first?.commitSha == "known-sha")
        #expect(await log.inlineCalls.isEmpty, "the grouped path must not also post individually")
    }

    @Test("The chosen verdict reaches the posted review")
    func carriesVerdict() async {
        let approveLog = TransportLog()
        _ = await makePostingCoordinator(log: approveLog).post([inlineFinding()], verdict: .approve, summary: nil)
        #expect(await approveLog.reviewCalls.first?.event == .approve)

        let changesLog = TransportLog()
        _ = await makePostingCoordinator(log: changesLog).post([inlineFinding()], verdict: .requestChanges, summary: nil)
        #expect(await changesLog.reviewCalls.first?.event == .requestChanges)
    }

    @Test("A refused grouped review falls back to one call per finding")
    func fallsBackOneByOne() async {
        let log = TransportLog()
        let coordinator = makePostingCoordinator(log: log, failReview: true)
        let findings = [inlineFinding(line: 2, title: "One"), generalFinding(title: "Two")]

        let outcome = await coordinator.post(findings, verdict: .comment, summary: nil)

        #expect(outcome.usedFallback)
        #expect(outcome.postingError == nil)
        #expect(Set(outcome.postedIds) == Set(findings.map(\.id)))
        #expect(outcome.successMessage == "Posted one by one: the grouped review could not be posted, so 2 finding(s) went up individually.")

        #expect(await log.reviewCalls.count == 1, "the grouped attempt is still recorded")
        #expect(await log.inlineCalls.count == 1, "the inline finding goes up on its line")
        #expect(await log.commentCalls.count == 1, "the non-inline finding goes up as a general comment")
    }

    @Test("A review call that fails without a 422 is reported, never re-posted one by one")
    func transportFailureDoesNotDuplicate() async {
        let log = TransportLog()
        let coordinator = makePostingCoordinator(
            log: log, failReview: true, reviewFailure: "gh: Bad Gateway (HTTP 502)"
        )
        let findings = [inlineFinding(line: 2, title: "One"), generalFinding(title: "Two")]

        let outcome = await coordinator.post(findings, verdict: .comment, summary: nil)

        #expect(outcome.usedFallback == false)
        #expect(outcome.postedIds.isEmpty)
        #expect(outcome.successMessage == nil)
        #expect(outcome.postingError?.contains("HTTP 502") == true)
        #expect(outcome.postingError?.contains("check the pull request") == true)
        #expect(await log.inlineCalls.isEmpty, "GitHub may have created the review, so nothing is re-posted")
        #expect(await log.commentCalls.isEmpty)
    }

    @Test("Only a refused batch or a failure before the review call allows the one-by-one fallback")
    func fallbackClassification() {
        struct Offline: Error {}
        let refused = GitHubService.GitHubError.cliError("gh: Validation Failed (HTTP 422)")
        let badGateway = GitHubService.GitHubError.cliError("gh: Bad Gateway (HTTP 502)")
        #expect(GitHubService.isValidationFailure(refused))
        #expect(!GitHubService.isValidationFailure(badGateway))
        #expect(!GitHubService.isValidationFailure(Offline()))
        #expect(ReviewPostingCoordinator.shouldFallBack(after: Offline()), "nothing was sent yet")
    }

    @Test("An inline comment refused on its line is re-posted as a general comment")
    func inlineRejectionMovesToGeneral() async {
        let log = TransportLog()
        let coordinator = makePostingCoordinator(log: log, failReview: true, failInlineFiles: ["a.swift"])
        let finding = inlineFinding(line: 2, title: "Moved finding")

        let outcome = await coordinator.post([finding], verdict: .comment, summary: nil)

        #expect(outcome.usedFallback)
        #expect(outcome.postingError == nil, "the moved-off-line re-post succeeded, so nothing failed")
        #expect(outcome.postedIds == [finding.id])
        #expect(outcome.movedOffLineNotice?.contains("Moved finding") == true)
        #expect(outcome.successMessage?.contains("1 finding(s) went up individually") == true)

        let commentCalls = await log.commentCalls
        #expect(commentCalls.count == 1)
        #expect(commentCalls.first?.contains("Moved finding") == true)
        #expect(commentCalls.first?.contains("a.swift") == true, "the general comment names the file")
    }

    @Test("An approval is held back when the fallback could not post every finding")
    func verdictHeldWhenFindingsFail() async {
        let log = TransportLog()
        let coordinator = makePostingCoordinator(
            log: log, failReview: true, failInlineFiles: ["a.swift"], failGeneralComments: true
        )

        let outcome = await coordinator.post([inlineFinding(line: 2, title: "Unposted")], verdict: .approve, summary: nil)

        #expect(outcome.postedIds.isEmpty)
        #expect(outcome.postedVerdict == nil, "an approval must not stand for findings GitHub never received")
        #expect(outcome.postingError?.contains("The approval was not posted") == true)
        #expect(await log.reviewCalls.count == 1, "only the refused grouped attempt; no approval of its own")
    }

    @Test("A finding that cannot be posted at all is reported, not silently dropped")
    func allPostAttemptsFail() async {
        let log = TransportLog()
        let coordinator = makePostingCoordinator(
            log: log, failReview: true, failInlineFiles: ["a.swift"], failGeneralComments: true
        )
        let finding = inlineFinding(line: 2, title: "Hopeless")

        let outcome = await coordinator.post([finding], verdict: .comment, summary: nil)

        #expect(outcome.usedFallback)
        #expect(outcome.postedIds.isEmpty)
        #expect(outcome.movedOffLineNotice == nil)
        #expect(outcome.errors.count == 1)
        #expect(outcome.errors.first?.contains("Hopeless") == false, "logged errors carry no finding text")
        #expect(outcome.postingError?.contains("Hopeless") == true)
        #expect(outcome.postingError?.contains("Failed to post 1 comment(s)") == true)
        #expect(outcome.successMessage == nil)
    }

    @Test("A finding not on the diff goes into the review body")
    func unanchoredGoesToBody() async {
        let log = TransportLog()
        let coordinator = makePostingCoordinator(log: log)
        let inline = inlineFinding(line: 2, title: "Inline one")
        let general = generalFinding(title: "Off diff")

        let outcome = await coordinator.post([inline, general], verdict: .comment, summary: "Summary")

        #expect(outcome.usedFallback == false)
        #expect(outcome.successMessage == "Posted as one review: 1 inline, 1 in the body.")
        #expect(outcome.movedOffLineNotice?.contains("Off diff") == true)

        let reviewCall = await log.reviewCalls.first
        #expect(reviewCall?.comments.count == 1)
        #expect(reviewCall?.body.contains("Findings not on this diff") == true)
        #expect(reviewCall?.body.contains("Summary") == true)
    }

    @Test("A known commit avoids fetching the head")
    func knownCommitSkipsHeadFetch() async {
        let log = TransportLog()
        let coordinator = makePostingCoordinator(log: log, knownCommitSha: "abc123")

        _ = await coordinator.post([inlineFinding(line: 2)], verdict: .comment, summary: nil)

        #expect(await log.headFetches == 0)
        #expect(await log.reviewCalls.first?.commitSha == "abc123")
    }

    @Test("Without a known commit the head is fetched")
    func missingCommitFetchesHead() async {
        let log = TransportLog()
        let coordinator = makePostingCoordinator(log: log, knownCommitSha: nil)

        _ = await coordinator.post([inlineFinding(line: 2)], verdict: .comment, summary: nil)

        #expect(await log.headFetches == 1)
        #expect(await log.reviewCalls.first?.commitSha == "fetched-sha")
    }

    @Test("A diff fetch failure falls back rather than losing the findings")
    func diffFailureFallsBack() async {
        struct NoDiff: Error {}
        let log = TransportLog()
        let coordinator = makePostingCoordinator(
            log: log, failReview: false, diff: { throw NoDiff() }
        )

        let outcome = await coordinator.post([inlineFinding(line: 2)], verdict: .comment, summary: nil)

        #expect(outcome.usedFallback, "the grouped path could not even read the diff")
        #expect(outcome.postingError == nil)
        #expect(outcome.successMessage?.contains("went up individually") == true)
        #expect(await log.reviewCalls.isEmpty, "no review call was attempted")
        #expect(await log.inlineCalls.count == 1)
    }

    @Test("The fallback anchors each finding to the reviewed commit, not a newer head")
    func fallbackUsesReviewedCommit() async {
        let log = TransportLog()
        let coordinator = makePostingCoordinator(log: log, failReview: true, knownCommitSha: "known-sha")

        _ = await coordinator.post([inlineFinding()], verdict: .comment, summary: nil)

        #expect(await log.inlineCalls.map(\.commitSha) == ["known-sha"])
        #expect(await log.headFetches == 0)
    }

    @Test("A review with no recorded commit falls back to the head for its lines")
    func fallbackWithoutKnownCommit() async {
        let log = TransportLog()
        let coordinator = makePostingCoordinator(log: log, failReview: true, knownCommitSha: nil)

        _ = await coordinator.post([inlineFinding()], verdict: .comment, summary: nil)

        #expect(await log.inlineCalls.map(\.commitSha) == ["fetched-sha"])
    }

    @Test("The grouped review records the verdict it posted")
    func groupedRecordsVerdict() async {
        let outcome = await makePostingCoordinator(log: TransportLog())
            .post([inlineFinding()], verdict: .approve, summary: nil)
        #expect(outcome.postedVerdict == .approve)
    }

    @Test("The fallback still posts the verdict and summary, as a review with no inline comments")
    func fallbackPostsVerdict() async {
        let log = TransportLog()
        let coordinator = makePostingCoordinator(log: log, failReview: true)

        let outcome = await coordinator.post([inlineFinding()], verdict: .approve, summary: "Ship it")

        #expect(outcome.postedVerdict == .approve)
        #expect(outcome.postingError == nil)
        let verdictCall = await log.reviewCalls.last
        #expect(await log.reviewCalls.count == 2)
        #expect(verdictCall?.event == .approve)
        #expect(verdictCall?.body == "Ship it")
        #expect(verdictCall?.comments.isEmpty == true)
        #expect(verdictCall?.commitSha == "fetched-sha", "with no line anchors the head is the right commit")
    }

    @Test("An approval the fallback cannot post is reported and never recorded as approved")
    func fallbackVerdictRefused() async {
        let log = TransportLog()
        let coordinator = makePostingCoordinator(log: log, failReview: true, failVerdictReview: true)
        let finding = inlineFinding()

        let outcome = await coordinator.post([finding], verdict: .approve, summary: "Ship it")

        #expect(outcome.postedVerdict == nil)
        #expect(outcome.postedIds == [finding.id], "the finding itself still went up")
        #expect(outcome.postingError?.contains("The approval could not be posted") == true)
        #expect(outcome.successMessage == nil)
    }

    @Test("A plain comment with no summary needs no verdict review in the fallback")
    func fallbackCommentNeedsNoVerdict() async {
        let log = TransportLog()
        let outcome = await makePostingCoordinator(log: log, failReview: true)
            .post([inlineFinding()], verdict: .comment, summary: nil)
        #expect(await log.reviewCalls.count == 1)
        #expect(outcome.postedVerdict == .comment)
    }

    @Test("A grouped review posts the repository's severity words, not the canonical ones")
    func groupedReviewUsesSeverityScheme() async {
        let log = TransportLog()
        let scheme = SeverityScheme.custom([
            "critical": "Blocker", "warning": "Should fix", "suggestion": "Consider", "nitpick": "Nit"
        ])
        let coordinator = makePostingCoordinator(log: log, severityScheme: scheme)
        let finding = PRRecommendation(
            file: "a.swift", line: 2, type: .bug, severity: .critical,
            title: "Danger", comment: "This must not ship"
        )

        _ = await coordinator.post([finding], verdict: .comment, summary: nil)

        let body = await log.reviewCalls.first?.comments.first?.body ?? ""
        #expect(body.contains("Blocker"))
        #expect(!body.contains("critical"), "the canonical word must not leak into the posted comment")
    }

    @Test("An off-line re-post names the severity in the repository's words")
    func movedOffLineUsesSeverityScheme() async {
        let log = TransportLog()
        let scheme = SeverityScheme.custom([
            "critical": "Blocker", "warning": "Should fix", "suggestion": "Consider", "nitpick": "Nit"
        ])
        let coordinator = makePostingCoordinator(
            log: log, failReview: true, failInlineFiles: ["a.swift"], severityScheme: scheme
        )
        let finding = PRRecommendation(
            file: "a.swift", line: 2, type: .bug, severity: .warning,
            title: "Risky", comment: "Check this path"
        )

        _ = await coordinator.post([finding], verdict: .comment, summary: nil)

        let general = await log.commentCalls.first ?? ""
        #expect(general.contains("Should fix"))
        #expect(general.contains("a.swift"), "the general comment still names the file")
        #expect(!general.contains("warning"))
    }
}

import Foundation

/// Posts selected review findings: one grouped review first, and — only when GitHub refuses it —
/// one call per finding, so a refused review never costs the findings themselves. An inline
/// comment GitHub rejects on its line (HTTP 422) is re-posted as a general comment rather than
/// lost. The GitHub calls and the diff/head lookups are injected, so the grouped attempt, the
/// fallback between them, and the off-line re-post can all be exercised without touching GitHub.
@MainActor
struct ReviewPostingCoordinator {
    typealias ReviewCommentsFetch = @Sendable (_ reviewId: Int) async throws -> [GitHubService.PostedReviewComment]

    /// The GitHub and repository calls a post needs.
    struct Transport {
        /// Returns the created review's id when GitHub reports one
        var postReview: @Sendable (
            _ commitSha: String, _ body: String, _ event: GitHubService.ReviewVerdict,
            _ comments: [GitHubService.ReviewInlineComment]
        ) async throws -> Int?
        /// `commitSha` is the commit the line numbers refer to; nil posts against the PR's head.
        /// Returns the created comment's id when GitHub reports one.
        var postInlineComment: @Sendable (
            _ commitSha: String?, _ body: String, _ file: String, _ line: Int, _ endLine: Int?
        ) async throws -> Int?
        var postPRComment: @Sendable (_ body: String) async throws -> Void
        var fetchDiff: @Sendable () async throws -> PRDiff
        var fetchHeadCommit: @Sendable () async throws -> String
        /// The inline comments of a posted review, so each finding's comment id can be saved
        var fetchReviewComments: ReviewCommentsFetch = { _ in [] }
        /// Adds a reply under the thread whose first comment has this REST id
        var replyToThread: @Sendable (_ rootCommentId: Int, _ body: String) async throws -> Void = { _, _ in
            throw ReviewConversationService.ActionError.unsupportedThread
        }
    }

    /// What the post did, so the view can update its findings, stores and banners.
    struct Outcome: Equatable {
        /// Findings the app confirmed posted: inline, in the review body, or individually.
        var postedIds: [UUID] = []
        var successMessage: String?
        var postingError: String?
        /// Findings GitHub would not take on their line, posted where the reviewer can read them.
        var movedOffLineNotice: String?
        /// One entry per failed finding, for logging. Entries carry no finding text, because the
        /// log reaches telemetry.
        var errors: [String] = []
        /// True when the grouped review was refused and the one-by-one path ran instead.
        var usedFallback = false
        /// The verdict GitHub accepted, recorded as the review's posted verdict; nil when it took
        /// none, so an approval the fallback could not post never counts as approved.
        var postedVerdict: GitHubService.ReviewVerdict?
        /// GitHub comment id per inline finding, so what the author did with it can be read back
        /// exactly. Findings posted in a review body or as general comments have none.
        var commentIds: [UUID: Int] = [:]
    }

    let transport: Transport
    /// The repository's words for the chips and posted comments.
    let severityScheme: SeverityScheme
    /// The commit this review ran against, when known; otherwise the head is fetched.
    let knownCommitSha: String?
    let prNumber: String
    let repoPath: String

    /// The review call itself failed, as opposed to a lookup before it.
    private struct ReviewCallFailure: Error {
        let underlying: Error
    }

    /// Posts the findings. One named in `threadReplies` goes up as a reply under the existing
    /// thread whose first comment has that id, so a concern someone already raised gains detail
    /// instead of a second thread; the rest go up as a review.
    func post(_ toPost: [PRRecommendation], verdict: GitHubService.ReviewVerdict, summary: String?,
              threadReplies: [UUID: ThreadReply] = [:]) async -> Outcome {
        let replies = toPost.filter { threadReplies[$0.id] != nil }
        guard !replies.isEmpty else { return await postReview(toPost, verdict: verdict, summary: summary) }

        let rest = toPost.filter { threadReplies[$0.id] == nil }
        var outcome = Outcome()
        // Replies alone need no review call: a plain comment with no summary has nothing to say
        if !rest.isEmpty || verdict != .comment || !(summary ?? "").isEmpty {
            outcome = await postReview(rest, verdict: verdict, summary: summary)
        }

        var added = 0
        var failedTitles: [String] = []
        var firstFailure: String?
        for finding in replies {
            guard let reply = threadReplies[finding.id] else { continue }
            do {
                // Without a draft the finding's comment goes up bare: the thread already names
                // the concern, and a suggestion block would apply to the thread's lines
                try await transport.replyToThread(reply.rootCommentId, reply.body ?? finding.comment)
                outcome.postedIds.append(finding.id)
                added += 1
            } catch {
                outcome.errors.append(error.localizedDescription)
                failedTitles.append(finding.title)
                firstFailure = firstFailure ?? error.localizedDescription
            }
        }

        if added > 0 {
            let message = added == 1 ? "Added 1 finding to an existing thread."
                : "Added \(added) findings to existing threads."
            outcome.successMessage = [outcome.successMessage, message].compactMap { $0 }.joined(separator: " ")
            outcome.postedVerdict = outcome.postedVerdict ?? .comment
        }
        if let first = failedTitles.first, let firstFailure {
            let failed = "Failed to reply in \(failedTitles.count) existing thread(s): \(first): \(firstFailure)"
            outcome.postingError = [outcome.postingError, failed].compactMap { $0 }.joined(separator: " ")
        }
        return outcome
    }

    /// Try the grouped review; if GitHub refuses it, fall back to one call per finding.
    private func postReview(_ toPost: [PRRecommendation], verdict: GitHubService.ReviewVerdict, summary: String?) async -> Outcome {
        do {
            return try await postAsReview(toPost, verdict: verdict, summary: summary)
        } catch {
            guard Self.shouldFallBack(after: error) else {
                let underlying = (error as? ReviewCallFailure)?.underlying ?? error
                var outcome = Outcome()
                outcome.errors = [underlying.localizedDescription]
                outcome.postingError = "The review could not be posted: \(underlying.localizedDescription) "
                    + "GitHub may still have created it, so check the pull request before you post again."
                return outcome
            }
            Logger.warning(
                "PostComment",
                "Review post refused on #\(prNumber) in \(repoPath), falling back to one by one",
                context: ["detail": ((error as? ReviewCallFailure)?.underlying ?? error).localizedDescription]
            )
            var outcome = await postOneByOne(toPost)
            outcome.usedFallback = true
            // An approval or a request for changes speaks for every selected finding. With
            // some of them not posted, it would say more than GitHub received.
            if verdict != .comment && outcome.postedIds.count < toPost.count {
                let what = verdict == .approve ? "The approval" : "The request for changes"
                let held = "\(what) was not posted, because not every finding could be posted. "
                    + "Post the remaining findings, then post the verdict."
                outcome.postingError = [outcome.postingError, held].compactMap { $0 }.joined(separator: " ")
                outcome.successMessage = nil
                return outcome
            }
            await postVerdictAlone(verdict, summary: summary, into: &outcome)
            return outcome
        }
    }

    /// One call per finding is safe only when GitHub cannot have created the review: the failure
    /// came before the review call, or GitHub refused the batch (HTTP 422). A transport error or a
    /// 5xx can arrive after GitHub created the review, and re-posting would duplicate every finding.
    nonisolated static func shouldFallBack(after error: Error) -> Bool {
        guard let failure = error as? ReviewCallFailure else { return true }
        return GitHubService.isValidationFailure(failure.underlying)
    }

    /// The primary path: one `POST pulls/{n}/reviews` call carrying every finding, inline findings
    /// on their own path and line and the rest as body paragraphs. Throws on any failure so the
    /// caller can fall back rather than leave some findings posted and others not.
    private func postAsReview(_ toPost: [PRRecommendation], verdict: GitHubService.ReviewVerdict, summary: String?) async throws -> Outcome {
        let diff = try await transport.fetchDiff()
        let (inline, unanchored) = GitHubService.partitionForReview(findings: toPost, diff: diff)

        let comments = inline.map { recommendation -> GitHubService.ReviewInlineComment in
            // A suggestion covering several lines needs a line range so GitHub can apply it
            let block = recommendation.postableSuggestion
            let startLine = block?.startLine ?? recommendation.line ?? 0
            return GitHubService.ReviewInlineComment(
                body: recommendation.formattedCommentWithSuggestion(scheme: severityScheme),
                file: recommendation.file ?? "",
                line: startLine,
                endLine: block.map { startLine + $0.lineCount - 1 }
            )
        }

        var bodyParts: [String] = []
        if let summary, !summary.isEmpty {
            bodyParts.append(summary)
        }
        if !unanchored.isEmpty {
            let paragraphs = unanchored.map { $0.formattedCommentUnanchored(scheme: severityScheme) }
            bodyParts.append("## Findings not on this diff\n\n" + paragraphs.joined(separator: "\n\n---\n\n"))
        }

        let commitSha: String
        if let knownCommitSha {
            commitSha = knownCommitSha
        } else {
            commitSha = try await transport.fetchHeadCommit()
        }

        let reviewId: Int?
        do {
            reviewId = try await transport.postReview(commitSha, bodyParts.joined(separator: "\n\n"), verdict, comments)
        } catch {
            throw ReviewCallFailure(underlying: error)
        }

        var outcome = Outcome()
        if let reviewId {
            let sent = zip(inline, comments).map { SentComment(findingId: $0.id, file: $1.file, body: $1.body) }
            outcome.commentIds = await commentIds(for: sent, reviewId: reviewId)
        }
        outcome.postedIds = toPost.map(\.id)
        outcome.postedVerdict = verdict
        outcome.successMessage = "Posted as one review: \(inline.count) inline, \(unanchored.count) in the body."

        if !unanchored.isEmpty {
            Logger.warning(
                "PostComment",
                "Posted \(unanchored.count) finding(s) in the review body, their lines are not in the diff"
            )
            outcome.movedOffLineNotice = unanchored.count == 1
                ? "\"\(unanchored[0].title)\" was posted in the review body: GitHub would not take its line, so the reviewer's line number is wrong or the code has moved."
                : "\(unanchored.count) findings were posted in the review body: GitHub would not take their lines, so those line numbers are wrong or the code has moved."
        }

        return outcome
    }

    /// The fallback used when the review call is refused: one call per finding, so a refused review
    /// never costs the findings themselves. An inline comment refused on its line is re-posted as a
    /// general comment naming the file and line.
    private func postOneByOne(_ toPost: [PRRecommendation]) async -> Outcome {
        var outcome = Outcome()
        // The lines were read from the reviewed commit. Against a newer head they can name other
        // code, so a comment GitHub will not place there goes up as a general comment instead.
        let commitSha = await reviewedCommit()
        var posted: [PRRecommendation] = []
        /// Findings GitHub would not take inline, posted as general comments instead
        var movedOffLine: [String] = []
        var failedTitles: [String] = []

        for recommendation in toPost {
            do {
                if recommendation.isInline, let file = recommendation.file, let line = recommendation.line {
                    // A suggestion covering several lines needs a line range so GitHub can apply it
                    let block = recommendation.postableSuggestion
                    let startLine = block?.startLine ?? line
                    let commentId = try await transport.postInlineComment(
                        commitSha,
                        recommendation.formattedCommentWithSuggestion(scheme: severityScheme),
                        file,
                        startLine,
                        block.map { startLine + $0.lineCount - 1 }
                    )
                    if let commentId { outcome.commentIds[recommendation.id] = commentId }
                } else {
                    try await transport.postPRComment(recommendation.formattedComment(scheme: severityScheme))
                }

                posted.append(recommendation)
            } catch {
                // GitHub refuses an inline comment whose line is not in the current diff. Losing
                // the finding over that would be worse than posting it where it can be read, so it
                // goes up as a general comment naming the file and line.
                if recommendation.isInline, GitHubService.isLineRejected(error) {
                    do {
                        try await transport.postPRComment(
                            recommendation.formattedCommentUnanchored(scheme: severityScheme)
                        )
                        posted.append(recommendation)
                        movedOffLine.append(recommendation.title)
                        continue
                    } catch {
                        failedTitles.append(recommendation.title)
                        outcome.errors.append(error.localizedDescription)
                        continue
                    }
                }
                failedTitles.append(recommendation.title)
                outcome.errors.append(error.localizedDescription)
            }
        }

        outcome.postedIds = posted.map(\.id)

        if !movedOffLine.isEmpty {
            Logger.warning(
                "PostComment",
                "Posted \(movedOffLine.count) finding(s) as general comments, their lines are not in the diff"
            )
            outcome.movedOffLineNotice = movedOffLine.count == 1
                ? "\"\(movedOffLine[0])\" was posted as a general comment: GitHub would not take its line, so the reviewer's line number is wrong or the code has moved."
                : "\(movedOffLine.count) findings were posted as general comments: GitHub would not take their lines, so those line numbers are wrong or the code has moved."
        }

        if !outcome.errors.isEmpty {
            outcome.postingError = "Failed to post \(outcome.errors.count) comment(s): "
                + "\(failedTitles.first ?? ""): \(outcome.errors.first ?? "")"
        } else if !posted.isEmpty {
            outcome.successMessage = "Posted one by one: the grouped review could not be posted, so \(posted.count) finding(s) went up individually."
        }

        return outcome
    }

    /// Reads the posted review's comments back and pairs each with the finding whose file and body
    /// it carries. The review is already posted, so a failed read only costs the exact match.
    private func commentIds(for sent: [SentComment], reviewId: Int) async -> [UUID: Int] {
        do {
            return Self.matchComments(sent, to: try await transport.fetchReviewComments(reviewId))
        } catch {
            Logger.warning("PostComment",
                           "Could not read back the comments of a posted review on #\(prNumber) in \(repoPath)",
                           context: ["detail": error.localizedDescription])
            return [:]
        }
    }

    /// An inline comment as it was sent, for pairing with the comment GitHub stored
    struct SentComment {
        let findingId: UUID
        let file: String
        let body: String
    }

    /// Each comment pairs with at most one finding: same file, same body once line endings and
    /// outer whitespace are set aside, since GitHub may store the text with CRLF.
    nonisolated static func matchComments(
        _ sent: [SentComment], to comments: [GitHubService.PostedReviewComment]
    ) -> [UUID: Int] {
        func normalized(_ text: String) -> String {
            text.replacing("\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var unused = comments
        var ids: [UUID: Int] = [:]
        for finding in sent {
            let body = normalized(finding.body)
            guard let index = unused.firstIndex(where: { $0.path == finding.file && normalized($0.body) == body })
            else { continue }
            ids[finding.findingId] = unused.remove(at: index).id
        }
        return ids
    }

    /// The commit the findings' lines refer to; the head when the review did not record one
    private func reviewedCommit() async -> String? {
        if let knownCommitSha { return knownCommitSha }
        return try? await transport.fetchHeadCommit()
    }

    /// The fallback's findings carry no verdict or summary, so they go up as a review of their
    /// own with no inline comments: GitHub refused the batch over its comments, not its body.
    /// A plain comment with no summary has nothing to add.
    private func postVerdictAlone(_ verdict: GitHubService.ReviewVerdict, summary: String?,
                                  into outcome: inout Outcome) async {
        let body = summary ?? ""
        guard verdict != .comment || !body.isEmpty else {
            outcome.postedVerdict = verdict
            return
        }
        do {
            // No line anchors, so the head is right even when the reviewed commit is gone
            let commitSha = try await transport.fetchHeadCommit()
            _ = try await transport.postReview(commitSha, body, verdict, [])
            outcome.postedVerdict = verdict
        } catch {
            outcome.errors.append(error.localizedDescription)
            let what = switch verdict {
            case .comment: "The summary"
            case .approve: "The approval"
            case .requestChanges: "The request for changes"
            }
            let notPosted = "\(what) could not be posted: \(error.localizedDescription)"
            outcome.postingError = [outcome.postingError, notPosted].compactMap { $0 }.joined(separator: " ")
            outcome.successMessage = nil
        }
    }
}

extension ReviewPostingCoordinator {
    /// The production transport: the real GitHub calls plus the cached diff and head lookups.
    static func live(
        prNumber: String,
        repoPath: String,
        severityScheme: SeverityScheme,
        knownCommitSha: String?
    ) -> ReviewPostingCoordinator {
        ReviewPostingCoordinator(
            transport: Transport(
                postReview: { commitSha, body, event, comments in
                    try await GitHubService.postReview(
                        prNumber: prNumber,
                        repoPath: repoPath,
                        commitSha: commitSha,
                        body: body,
                        event: event,
                        comments: comments
                    )
                },
                postInlineComment: { commitSha, body, file, line, endLine in
                    try await GitHubService.postInlineComment(
                        prNumber: prNumber,
                        body: body,
                        file: file,
                        line: line,
                        endLine: endLine,
                        repoPath: repoPath,
                        commitSha: commitSha
                    )
                },
                postPRComment: { body in
                    try await GitHubService.postPRComment(prNumber: prNumber, body: body, repoPath: repoPath)
                },
                fetchDiff: {
                    try await DiffFetcher.fetchCachedParsedDiff(
                        prNumber: prNumber,
                        repoPath: repoPath,
                        commitSha: knownCommitSha
                    )
                },
                fetchHeadCommit: {
                    try await GitHubService.fetchPRHeadCommit(prNumber: prNumber, repoPath: repoPath)
                },
                fetchReviewComments: { reviewId in
                    try await GitHubService.fetchReviewComments(
                        prNumber: prNumber, repoPath: repoPath, reviewId: reviewId
                    )
                },
                replyToThread: { rootCommentId, body in
                    try await ReviewConversationService.reply(
                        repoPath: repoPath, prNumber: prNumber, commentDatabaseID: rootCommentId, body: body
                    )
                }
            ),
            severityScheme: severityScheme,
            knownCommitSha: knownCommitSha,
            prNumber: prNumber,
            repoPath: repoPath
        )
    }
}

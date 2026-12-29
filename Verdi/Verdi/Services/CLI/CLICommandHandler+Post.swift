import Foundation

/// The settings switch that lets the command line tool write to GitHub
enum CLIPostingSettings {
    static let allowPostingKey = "cli.allowPosting"

    static func allowsPosting(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: allowPostingKey)
    }
}

extension CLICommandHandler.Dependencies {
    /// What `post`, `approve` and `comment` read and send. The defaults refuse to post, so a test
    /// or an app that does not wire them can never reach GitHub.
    struct Posting {
        var allowsPosting: () -> Bool = { false }
        /// The account the app posts as for this repository, as the review screen resolves it
        var posterLogin: @Sendable (_ repoPath: String) async -> String? = { _ in nil }
        var headCommit: @Sendable (_ prNumber: String, _ repoPath: String) async throws -> String = { _, _ in
            throw CLIResponseError("No GitHub access")
        }
        /// Ids of the findings GitHub can take on their line; nil when the diff could not be read
        var inlineIds: (_ review: ReviewedPR, _ findings: [PRRecommendation]) async -> Set<UUID>? = { _, _ in nil }
        /// Posts the findings as the review screen does and records what was posted
        var postFindings: (_ review: ReviewedPR, _ findings: [PRRecommendation],
                           _ verdict: GitHubService.ReviewVerdict, _ summary: String?)
            async -> ReviewPostingCoordinator.Outcome = { _, _, _, _ in
                ReviewPostingCoordinator.Outcome(postingError: "Posting is not available")
            }
        var approve: (_ review: ReviewedPR, _ comment: String?) async throws -> Void = { _, _ in
            throw CLIResponseError("Posting is not available")
        }
        var postComment: (_ prNumber: String, _ repoPath: String, _ body: String) async throws -> Void = { _, _, _ in
            throw CLIResponseError("Posting is not available")
        }
        /// `skip`: records a finding as skipped, as the review screen does. The default records
        /// nothing, so a test or an app that does not wire it changes no store.
        var skipFinding: (_ review: ReviewedPR, _ finding: PRRecommendation, _ reason: String) -> Void = { _, _, _ in }
    }
}

/// `post`, `approve` and `comment`: the only commands that write to GitHub. Each needs the
/// Settings switch, and sends nothing without `confirm`. Nobody watches an agent post, so the
/// checks are stricter than the review screen's: a moved head, a self-approval, a finding
/// already posted or one beside someone else's comment stop the post instead of being shown.
extension CLICommandHandler {
    func write(_ request: CLIRequest) async -> CLIResponse {
        guard dependencies.posting.allowsPosting() else {
            return .failure("Posting from the command line is off. "
                            + "Turn it on in Settings → Review → Posting Findings.")
        }
        guard case .success(let names) = links(request), names.count == 1, let link = names.first else {
            if case .failure(let error) = links(request) { return .failure(error.message) }
            return .failure("Name one pull request")
        }
        if request.command == .comment { return await comment(request, link: link) }
        guard let review = reviews(of: link).first else {
            return .failure("\(Self.name(link)) has no review in Verdi")
        }
        guard !dependencies.isRunning(link.number, link.repoPath) else {
            return .failure("A review of \(Self.name(link)) is running. Post when it has finished.")
        }
        guard !postingReviewIds.contains(review.id) else {
            return .failure("This review of \(Self.name(link)) is being posted already")
        }
        // Claimed before the first await, so a second post cannot pass the check meanwhile
        postingReviewIds.insert(review.id)
        defer { postingReviewIds.remove(review.id) }
        if let problem = await headProblem(review, link: link, request: request) { return .failure(problem) }
        let verdict = request.command == .approve ? .approve : request.verdict ?? .comment
        if verdict != .comment, let problem = await approvalProblem(review, verdict: verdict) {
            return .failure(problem)
        }
        if request.command == .approve { return await approve(request, review: review, link: link) }
        return await post(request, review: review, link: link, verdict: verdict)
    }

    /// Why the post must not go ahead because of the head commit, or nil
    private func headProblem(_ review: ReviewedPR, link: PullRequestLink, request: CLIRequest) async -> String? {
        guard request.allowNewCommits != true else { return nil }
        guard let reviewed = review.commitSha, !reviewed.isEmpty else {
            return "The review has no recorded commit, so its lines may not match. Add --allow-new-commits to post."
        }
        do {
            let head = try await dependencies.posting.headCommit(link.number, link.repoPath)
            guard head.caseInsensitiveCompare(reviewed) == .orderedSame else {
                return "Commits were pushed after this review "
                    + "(reviewed \(reviewed.prefix(7)), head \(head.prefix(7))). "
                    + "Review again, or add --allow-new-commits to post against the reviewed commit."
            }
            return nil
        } catch {
            return "Could not read the pull request's head commit: \(error.localizedDescription)"
        }
    }

    private func approvalProblem(_ review: ReviewedPR, verdict: CLIRequest.Verdict) async -> String? {
        let login = await dependencies.posting.posterLogin(review.repoPath)
        guard GitHubService.canApprove(author: review.author, posterLogin: login) else {
            return "\(login ?? "This account") wrote this pull request; GitHub does not let an author "
                + (verdict == .approve ? "approve it." : "request changes on it.")
        }
        return nil
    }

    // MARK: - post

    private func post(_ request: CLIRequest, review: ReviewedPR, link: PullRequestLink,
                      verdict: CLIRequest.Verdict) async -> CLIResponse {
        let all = await dependencies.findings(review)
        var findings: [PRRecommendation]
        switch selectFindings(request, from: all, review: review) {
        case .success(let value): findings = value
        case .failure(let error): return .failure(error.message)
        }
        if let bodies = request.findingBodies {
            for (index, finding) in findings.enumerated() {
                if let body = bodies.first(where: { Self.matches(finding, id: $0.key) })?.value {
                    findings[index].comment = body
                }
            }
        }
        if let problem = nearbyCommentProblem(findings, review: review, postAnyway: request.postAnyway ?? []) {
            return .failure(problem)
        }
        let inline = await dependencies.posting.inlineIds(review, findings)
        let account = await dependencies.posting.posterLogin(review.repoPath)
        var result = CLIPostResult(
            pullRequest: Self.name(link), dryRun: request.confirm != true, verdict: verdict,
            commit: review.commitSha, account: account, body: request.body,
            findings: findings.map { Self.postItem($0, inline: inline, posted: false) }, errors: [],
            notice: nil
        )
        guard request.confirm == true else {
            result.warning = dependencies.contextPack(review)?.instructionWarningNotice
            result.notice = "Nothing was posted. Add --confirm to post this."
            return CLIResponse(succeeded: true, post: result)
        }

        let outcome = await dependencies.posting.postFindings(review, findings, Self.gitHubVerdict(verdict),
                                                              request.body)
        let posted = Set(outcome.postedIds)
        result.findings = findings.map { Self.postItem($0, inline: inline, posted: posted.contains($0.id)) }
        result.errors = outcome.errors
        result.notice = [outcome.successMessage, outcome.movedOffLineNotice, outcome.postingError]
            .compactMap { $0 }.joined(separator: " ")
        if outcome.postedVerdict == nil, verdict != .comment, outcome.postingError == nil {
            result.notice? += " The \(verdict.rawValue) verdict was held back because a finding failed."
        }
        let succeeded = outcome.postingError == nil || !posted.isEmpty
        return CLIResponse(succeeded: succeeded, error: succeeded ? nil : outcome.postingError, post: result)
    }

    /// The named findings, or the ones selected in the app; never one already posted
    private func selectFindings(_ request: CLIRequest, from all: [PRRecommendation],
                                review: ReviewedPR) -> Result<[PRRecommendation], CLIResponseError> {
        let posted = Set(review.postedRecommendationIds)
        let isPosted: (PRRecommendation) -> Bool = { $0.isApplied || posted.contains($0.id.uuidString) }
        let ids = (request.findingIds ?? []) + (request.findingBodies.map { Array($0.keys) } ?? [])
        guard !ids.isEmpty else {
            let selected = all.filter { $0.isApproved && !isPosted($0) }
            let none = "No findings are selected in the app. Name them with --finding ID (see `verdi results`)."
            return selected.isEmpty ? .failure(.init(none)) : .success(selected)
        }
        var chosen: [PRRecommendation] = []
        for id in ids {
            let found = all.filter { Self.matches($0, id: id) }
            guard found.count == 1, let finding = found.first else {
                return .failure(.init(found.isEmpty ? "No finding '\(id)' in the latest review. See `verdi results`."
                                                    : "'\(id)' names more than one finding; give more characters."))
            }
            guard !isPosted(finding) else {
                return .failure(.init("Finding \(Self.shortId(finding.id)) was posted already"))
            }
            if !chosen.contains(where: { $0.id == finding.id }) { chosen.append(finding) }
        }
        // In the review's own order, as the review screen posts them
        return .success(all.filter { finding in chosen.contains { $0.id == finding.id } }
            .map { finding in chosen.first { $0.id == finding.id } ?? finding })
    }

    /// An id prefix of at least four characters, as `verdi results` prints them, in any case
    static func matches(_ finding: PRRecommendation, id: String) -> Bool {
        let wanted = id.trimmingCharacters(in: .whitespaces).lowercased()
        return wanted.count >= 4 && finding.id.uuidString.lowercased().hasPrefix(wanted)
    }

    /// The review screen asks a provider whether a nearby comment says the same thing; the tool
    /// does not run a provider, so any comment within the window stops the finding unless named
    private func nearbyCommentProblem(_ findings: [PRRecommendation], review: ReviewedPR,
                                      postAnyway: [String]) -> String? {
        guard let conversation = review.conversation else { return nil }
        let comments = ExternalCommentDeduplicator.inlineComments(in: conversation)
        let nearby = ExternalCommentDeduplicator.locationMatches(recommendations: findings, comments: comments)
        let blocked = findings.filter { finding in
            nearby[finding.id] != nil && !postAnyway.contains { Self.matches(finding, id: $0) }
        }
        guard !blocked.isEmpty else { return nil }
        let lines = blocked.map { finding in
            let authors = Set((nearby[finding.id] ?? []).map(\.comment.author)).sorted().joined(separator: ", ")
            return "\(Self.shortId(finding.id)) \(finding.file ?? ""):\(finding.line ?? 0) (comments by \(authors))"
        }
        return "Someone already commented near these findings: \(lines.joined(separator: "; ")). "
            + "Check the thread on GitHub, then add --post-anyway ID to post one."
    }

    private static func postItem(_ finding: PRRecommendation, inline: Set<UUID>?, posted: Bool) -> CLIPostItem {
        let placement: CLIPostItem.Placement = inline.map { $0.contains(finding.id) ? .inline : .body } ?? .unknown
        let location = finding.file.map { file in finding.line.map { "\(file):\($0)" } ?? file }
        return CLIPostItem(id: shortId(finding.id), title: finding.title, location: location, placement: placement,
                           body: finding.comment, posted: posted)
    }

    private static func gitHubVerdict(_ verdict: CLIRequest.Verdict) -> GitHubService.ReviewVerdict {
        switch verdict {
        case .comment: .comment
        case .approve: .approve
        case .requestChanges: .requestChanges
        }
    }

    // MARK: - approve, comment

    private func approve(_ request: CLIRequest, review: ReviewedPR, link: PullRequestLink) async -> CLIResponse {
        var result = CLIPostResult(pullRequest: Self.name(link), dryRun: request.confirm != true, verdict: .approve,
                                   commit: review.commitSha,
                                   account: await dependencies.posting.posterLogin(review.repoPath),
                                   body: request.body, findings: [], errors: [], notice: nil)
        guard request.confirm == true else {
            result.warning = dependencies.contextPack(review)?.instructionWarningNotice
            result.notice = "Nothing was posted. Add --confirm to approve."
            return CLIResponse(succeeded: true, post: result)
        }
        do {
            try await dependencies.posting.approve(review, request.body)
        } catch {
            return .failure("GitHub did not take the approval: \(error.localizedDescription)")
        }
        result.notice = "Approved \(Self.name(link))."
        return CLIResponse(succeeded: true, post: result)
    }

    private func comment(_ request: CLIRequest, link: PullRequestLink) async -> CLIResponse {
        let body = request.body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !body.isEmpty else { return .failure("comment needs --body TEXT, or - to read standard input") }
        var result = CLIPostResult(pullRequest: Self.name(link), dryRun: request.confirm != true, verdict: nil,
                                   commit: nil, account: await dependencies.posting.posterLogin(link.repoPath),
                                   body: body, findings: [], errors: [], notice: nil)
        guard request.confirm == true else {
            result.notice = "Nothing was posted. Add --confirm to post this comment."
            return CLIResponse(succeeded: true, post: result)
        }
        do {
            try await dependencies.posting.postComment(link.number, link.repoPath, body)
        } catch {
            return .failure("GitHub did not take the comment: \(error.localizedDescription)")
        }
        result.notice = "Commented on \(Self.name(link))."
        return CLIResponse(succeeded: true, post: result)
    }
}

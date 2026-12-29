import Foundation

/// Approves a pull request with no inline comments: for a review with no findings, or when the
/// reviewer chose to post none. The approval names the commit Verdi reviewed, so GitHub records
/// it against the code that was read; with no recorded commit it falls back to the PR's head.
enum ReviewApproval {
    struct Transport: Sendable {
        var postReview: @Sendable (_ commitSha: String, _ body: String, _ event: GitHubService.ReviewVerdict,
                                   _ comments: [GitHubService.ReviewInlineComment]) async throws -> Void
        var headCommit: @Sendable () async throws -> String
        /// The account's approval standing on GitHub, however it was given; nil skips the lookup
        var standingApproval: (@Sendable (_ login: String) async throws -> GitHubApproval?)?

        static func live(prNumber: String, repoPath: String) -> Transport {
            Transport(
                postReview: { commitSha, body, event, comments in
                    try await GitHubService.postReview(prNumber: prNumber, repoPath: repoPath, commitSha: commitSha,
                                                       body: body, event: event, comments: comments)
                },
                headCommit: { try await GitHubService.fetchPRHeadCommit(prNumber: prNumber, repoPath: repoPath) },
                standingApproval: { login in
                    let reviews = try await GitHubService.fetchPRReviewStates(prNumber: prNumber, repoPath: repoPath)
                    return ReviewApproval.standingApproval(in: reviews, login: login)
                }
            )
        }
    }

    /// An approval GitHub holds for one account, given in Verdi or on github.com
    struct GitHubApproval: Equatable, Sendable {
        /// The commit the approval was given on; nil when GitHub did not say
        let commitSha: String?
    }

    /// One submitted review as `GET pulls/{n}/reviews` lists it, oldest first
    struct ReviewState: Equatable, Sendable {
        let login: String
        let state: String
        let commitSha: String?
    }

    /// Posts the approval. `comment` is the optional review body; GitHub accepts an approval without one.
    static func approve(reviewedCommit: String?, comment: String?, transport: Transport) async throws {
        let commit: String
        if let reviewedCommit, !reviewedCommit.isEmpty {
            commit = reviewedCommit
        } else {
            commit = try await transport.headCommit()
        }
        let body = comment?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        try await transport.postReview(commit, body, .approve, [])
    }

    /// Whether this review already approved the PR from Verdi
    static func approvedFromVerdi(_ review: ReviewedPR) -> Bool {
        review.postedVerdict == GitHubService.ReviewVerdict.approve.rawValue
    }

    /// The account's approval when it still stands, by GitHub's rule: the latest review that
    /// approves or requests changes decides, a comment-only review leaves it as it was, and a
    /// dismissed review no longer approves. `reviews` is in GitHub's order, oldest first.
    static func standingApproval(in reviews: [ReviewState], login: String) -> GitHubApproval? {
        let decisive = reviews.last {
            $0.login.caseInsensitiveCompare(login) == .orderedSame
                && ["APPROVED", "CHANGES_REQUESTED", "DISMISSED"].contains($0.state)
        }
        guard let decisive, decisive.state == "APPROVED" else { return nil }
        return GitHubApproval(commitSha: decisive.commitSha.flatMap { $0.isEmpty ? nil : $0 })
    }

    /// Parse `gh api --paginate pulls/{n}/reviews --jq '.[] | [.user.login, .state, .commit_id] | @tsv'`
    static func parseReviewStates(_ data: Data) -> [ReviewState] {
        (String(bytes: data, encoding: .utf8) ?? "").split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 2, !fields[0].isEmpty else { return nil }
            return ReviewState(login: fields[0], state: fields[1], commitSha: fields.count > 2 ? fields[2] : nil)
        }
    }
}

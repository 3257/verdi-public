import Foundation

extension ReviewPostingCoordinator {
    /// The live coordinator for a saved review, in its repository's severity words
    static func live(for review: ReviewedPR) -> ReviewPostingCoordinator {
        let scheme = ConfigurationStore.shared.repository(forPath: review.repoPath)?.severityScheme
            ?? SeveritySchemeSettings.appDefault
        return .live(prNumber: review.prNumber, repoPath: review.repoPath, severityScheme: scheme,
                     knownCommitSha: review.commitSha)
    }

    /// Posts and keeps the same records as a post from the review screen: the posted ids, verdict
    /// and comment ids, and the acceptances. For posts nobody watches: the watcher's automatic
    /// post and the command line tool.
    func postAndRecord(_ findings: [PRRecommendation], verdict: GitHubService.ReviewVerdict, summary: String?,
                       review: ReviewedPR, store: ReviewedPRStore) async -> Outcome {
        let outcome = await post(findings, verdict: verdict, summary: summary)
        let postedIds = Set(outcome.postedIds)
        let posted = findings.filter { postedIds.contains($0.id) }
        FeedbackStore.shared.addAcceptances(posted, repoPath: review.repoPath, prURL: review.prURL.absoluteString,
                                            reviewId: review.id)
        if !posted.isEmpty || outcome.postedVerdict != nil {
            store.markRecommendationsPosted(reviewId: review.id, recommendationIds: posted.map { $0.id.uuidString },
                                            verdict: outcome.postedVerdict?.rawValue, commentIds: outcome.commentIds)
        }
        for message in outcome.errors {
            Logger.error("PostComment", "Unattended post failed on #\(review.prNumber) in \(review.repoPath)",
                         context: ["detail": message])
        }
        return outcome
    }
}

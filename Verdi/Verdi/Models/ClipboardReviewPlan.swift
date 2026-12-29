import Foundation

/// One pull request found on the clipboard, as the batch sheet lists it
struct ClipboardReviewCandidate: Identifiable, Equatable {
    enum Status: Equatable {
        /// Never reviewed: ticked
        case new
        /// Has a review already: listed unticked, so a second review is a deliberate choice
        case reviewed(Date)
        /// Its latest review is of the PR's current commit: nothing new to review. Listed
        /// unticked, and ticking it runs a full review again.
        case upToDate(Date)
        /// A review of it is running, or it is already in the batch queue: not offered
        case running
        case queued
        /// GitHub did not return its title and author, so it cannot be queued
        case unavailable(String)
    }

    let link: PullRequestLink
    /// The repository as Verdi already spells it, when a configured repository or a review matches
    let repoPath: String
    var title: String?
    var author: String?
    var status: Status
    var isIncluded: Bool
    /// Whether the repository is one of the configured ones; the review still runs if not
    let isConfigured: Bool
    /// The commit the latest review covered, to tell whether the PR has moved since
    var reviewedSha: String?

    var id: String { link.identity }
    var name: String { "\(repoPath)#\(link.number)" }

    /// Running, queued or unreadable PRs cannot be ticked
    var canInclude: Bool {
        switch status {
        case .new, .reviewed, .upToDate: title != nil && author != nil
        case .running, .queued, .unavailable: false
        }
    }

    var queuedReview: QueuedReview? {
        guard isIncluded, canInclude, let title, let author else { return nil }
        // Ticked by hand in the sheet: reviewed even when GitHub says the PR is not ready yet
        return QueuedReview(prNumber: link.number, prTitle: title, prURL: link.url, repoPath: repoPath, author: author,
                            readinessPolicy: .allow)
    }
}

enum ClipboardReviewPlan {
    /// The sheet's rows before titles arrive. `reviews` are newest first, as the store keeps them.
    static func candidates(
        links: [PullRequestLink],
        configured: [String],
        reviews: [ReviewedPR],
        isRunning: (_ prNumber: String, _ repoPath: String) -> Bool,
        queuedIds: Set<String>
    ) -> [ClipboardReviewCandidate] {
        links.map { link in
            let repoPath = PastedPullRequest.repoPath(for: link, configured: configured, reviews: reviews)
            let status: ClipboardReviewCandidate.Status
            var reviewedSha: String?
            if isRunning(link.number, repoPath) {
                status = .running
            } else if queuedIds.contains("\(link.number)-\(repoPath)") {
                status = .queued
            } else if let review = reviews.first(where: { $0.prNumber == link.number && $0.repoPath == repoPath }) {
                status = .reviewed(review.reviewedAt)
                reviewedSha = review.commitSha
            } else {
                status = .new
            }
            return ClipboardReviewCandidate(
                link: link, repoPath: repoPath, title: nil, author: nil, status: status,
                isIncluded: status == .new,
                isConfigured: configured.contains { $0.caseInsensitiveCompare(repoPath) == .orderedSame },
                reviewedSha: reviewedSha
            )
        }
    }

    /// A row once GitHub answered for its PR
    static func resolved(_ candidate: ClipboardReviewCandidate,
                         with result: Result<GitHubService.PRSummary, Error>) -> ClipboardReviewCandidate {
        var updated = candidate
        switch result {
        case .success(let summary):
            updated.title = summary.title
            updated.author = summary.author
            if case .reviewed(let date) = candidate.status, let head = summary.headSha, !head.isEmpty,
               head.caseInsensitiveCompare(candidate.reviewedSha ?? "") == .orderedSame {
                updated.status = .upToDate(date)
            }
        case .failure(let error):
            updated.status = .unavailable(error.localizedDescription)
            updated.isIncluded = false
        }
        return updated
    }
}

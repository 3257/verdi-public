import Foundation

/// What ⌘K offers for a pasted PR link: start a review, show the one running, or ask before
/// reviewing a PR that already has a review
enum PastedPullRequest {
    enum State: Equatable {
        case new
        case running
        case reviewed(ReviewedPR)
    }

    /// GitHub ignores case in owner and repository names; a pasted link may not match the
    /// spelling stored with the configured repository or an earlier review
    static func repoPath(for link: PullRequestLink, configured: [String], reviews: [ReviewedPR]) -> String {
        let candidates = configured + reviews.map(\.repoPath)
        return candidates.first { $0.caseInsensitiveCompare(link.repoPath) == .orderedSame } ?? link.repoPath
    }

    /// `reviews` are newest first, as the store keeps them
    static func state(number: String, repoPath: String, reviews: [ReviewedPR], isRunning: Bool) -> State {
        if isRunning { return .running }
        if let latest = reviews.first(where: { $0.prNumber == number && $0.repoPath == repoPath }) {
            return .reviewed(latest)
        }
        return .new
    }

    static func item(number: String, repoPath: String, state: State, providerName: String,
                     perform: @escaping @MainActor () -> Void) -> CommandPaletteItem {
        let name = "\(repoPath)#\(number)"
        let title: String
        let subtitle: String
        switch state {
        case .new:
            title = "Review \(name)"
            subtitle = "With \(providerName)"
        case .running:
            title = "Show the review of \(name)"
            subtitle = "Already running"
        case .reviewed(let review):
            title = "Review \(name)…"
            subtitle = "Already reviewed: \(review.prTitle)"
        }
        return CommandPaletteItem(id: "pull-request.\(name)", title: title, subtitle: subtitle,
                                  systemImage: ReviewActionSymbols.fullReview, section: .pullRequest, perform: perform)
    }
}

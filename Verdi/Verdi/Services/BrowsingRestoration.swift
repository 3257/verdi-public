import Foundation

/// Resolves the persisted browsing destination against the data that exists now.
///
/// Restoring must never leave the window on a list that was deleted, hidden or disabled, and must
/// never create or edit a saved query while deciding. This type is the decision only: the caller
/// maps `.allPRs` onto the built-in All PRs query (creating it when needed) and turns a resolution
/// into a `SidebarSelection`.
enum BrowsingRestoration {
    enum Resolution: Equatable {
        case savedQuery(UUID)
        case reviewedPRs
        case reviewedPR(UUID)
        case reviewsInProgress
        case watcherActivity
        /// The built-in All PRs browser; the caller resolves it to the built-in saved query.
        case allPRs
        /// Nothing to restore; the caller keeps its own new-user default.
        case none
    }

    struct Snapshot {
        var githubEnabled: Bool
        var reviewedSectionEnabled: Bool
        var watcherEnabled: Bool
        var enabledRepositoryPaths: Set<String>
        /// Saved query id -> its concrete repository path. Queries whose repository is empty are
        /// omitted, because an empty repository resolves to the first enabled one at use time.
        var savedQueryRepoPaths: [UUID: String]
        var reviewedPRIDs: Set<UUID>
        var hasActiveReviewsInProgress: Bool
    }

    static func resolve(destination: BrowsingState.Destination?, _ snapshot: Snapshot) -> Resolution {
        guard let destination else { return .none }
        switch destination {
        case .savedQuery(let id):
            // A query is only restorable when GitHub is on, it still exists, and it points at a
            // repository that is still enabled.
            guard snapshot.githubEnabled,
                  let repoPath = snapshot.savedQueryRepoPaths[id],
                  snapshot.enabledRepositoryPaths.contains(repoPath) else {
                return safeFallback(snapshot)
            }
            return .savedQuery(id)
        case .reviewedPRs:
            return reviewedListAvailable(snapshot) ? .reviewedPRs : safeFallback(snapshot)
        case .reviewedPR(let id):
            if snapshot.reviewedPRIDs.contains(id) { return .reviewedPR(id) }
            // The review was removed. Land on the Reviewed PRs list when there is one to show,
            // rather than jumping all the way out to All PRs.
            return reviewedListAvailable(snapshot) ? .reviewedPRs : safeFallback(snapshot)
        case .reviewsInProgress:
            return snapshot.hasActiveReviewsInProgress ? .reviewsInProgress : safeFallback(snapshot)
        case .watcherActivity:
            return (snapshot.watcherEnabled && snapshot.reviewedSectionEnabled)
                ? .watcherActivity : safeFallback(snapshot)
        }
    }

    /// What to show when the exact destination cannot be restored.
    private static func safeFallback(_ snapshot: Snapshot) -> Resolution {
        if snapshot.githubEnabled && !snapshot.enabledRepositoryPaths.isEmpty { return .allPRs }
        return reviewedListAvailable(snapshot) ? .reviewedPRs : .none
    }

    private static func reviewedListAvailable(_ snapshot: Snapshot) -> Bool {
        snapshot.reviewedSectionEnabled && !snapshot.reviewedPRIDs.isEmpty
    }
}

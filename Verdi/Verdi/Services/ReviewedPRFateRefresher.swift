import Foundation

/// Keeps `ReviewedPR.fate` current without re-asking GitHub about PRs whose answer cannot change.
/// Merged and closed are terminal, so once settled a PR is never checked again; an open PR is
/// checked at most once an hour, unless the caller forces it (the reviewed panel's Refresh button).
@MainActor
enum ReviewedPRFateRefresher {
    /// gh processes run concurrently, capped so a long reviewed list does not spawn dozens at once
    nonisolated static let concurrencyLimit = 4
    /// How long a fetched fate is trusted before it is worth asking again
    nonisolated static let refreshInterval: TimeInterval = 3600

    /// Whether a PR's fate is worth (re)fetching right now. Pure so the throttle is testable
    /// without a process or a clock dependency baked into the caller; `nonisolated` so tests can
    /// call it synchronously without awaiting the main actor for logic that never touches it.
    nonisolated static func needsRefresh(fate: PRFate?, now: Date, force: Bool) -> Bool {
        guard let fate else { return true }
        if fate.isSettled { return false }
        if force { return true }
        return now.timeIntervalSince(fate.checkedAt) >= refreshInterval
    }

    /// Refresh the fate of every reviewed PR that needs it.
    /// - Parameters:
    ///   - force: bypasses the hourly throttle (the explicit Refresh button); settled
    ///     fates are still never re-fetched, since that is the whole point of settling.
    ///   - fetcher: how a PR's fate is looked up. Injected so the orchestration (which PRs are
    ///     asked about, how duplicates share a fetch, and what is written back) is testable
    ///     without running gh. Production passes `GitHubService.fetchPRFate`.
    static func refresh(
        store: ReviewedPRStore,
        force: Bool = false,
        now: Date = Date(),
        fetcher: @escaping @Sendable (String, String) async -> PRFate? = { await GitHubService.fetchPRFate(prNumber: $0, repoPath: $1) }
    ) async {
        // One fetch per PR-repo pair, not per saved review: several reviews of the same PR share
        // one fate, and asking gh the same question twice in one pass wastes a process for nothing.
        var seen = Set<String>()
        var candidates: [(prNumber: String, repoPath: String)] = []
        for review in store.reviewedPRs where needsRefresh(fate: review.fate, now: now, force: force) {
            let key = "\(review.prNumber)-\(review.repoPath)"
            guard seen.insert(key).inserted else { continue }
            candidates.append((review.prNumber, review.repoPath))
        }
        guard !candidates.isEmpty else { return }

        var updates: [(reviewId: UUID, fate: PRFate)] = []
        await withTaskGroup(of: (prNumber: String, repoPath: String, fate: PRFate?).self) { group in
            var iterator = candidates.makeIterator()

            func startNext() {
                guard let next = iterator.next() else { return }
                group.addTask {
                    let fate = await fetcher(next.prNumber, next.repoPath)
                    return (next.prNumber, next.repoPath, fate)
                }
            }

            for _ in 0..<concurrencyLimit { startNext() }

            while let result = await group.next() {
                if let fate = result.fate {
                    for review in store.allReviews(prNumber: result.prNumber, repoPath: result.repoPath) {
                        updates.append((review.id, fate))
                    }
                }
                startNext()
            }
        }
        store.updateFates(updates)
    }
}

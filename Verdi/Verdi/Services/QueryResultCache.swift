import Foundation

/// Cached query results with timestamp
struct CachedQueryResult: Sendable {
    let results: [WorkItem]
    let fetchedAt: Date
    /// The page token reported with `results`, so reopening a cached listing can still offer the
    /// next page. Nil means the listing was complete when cached.
    let nextPageToken: String?

    /// How long ago the results were fetched
    var timeAgo: String {
        TimeFormatting.relativeTimeAgo(from: fetchedAt) ?? "unknown"
    }

    /// Whether the cache is stale (older than specified interval)
    func isStale(maxAge: TimeInterval = Constants.defaultCacheMaxAge) -> Bool {
        Date().timeIntervalSince(fetchedAt) > maxAge
    }

    init(results: [WorkItem], fetchedAt: Date, nextPageToken: String? = nil) {
        self.results = results
        self.fetchedAt = fetchedAt
        self.nextPageToken = nextPageToken
    }
}

/// Thread-safe cache for query results, keyed by query identifier
actor QueryResultCache {
    static let shared = QueryResultCache()

    private var gitHubCache: [String: CachedQueryResult] = [:]

    init() {}

    // MARK: - GitHub Cache

    /// Get cached GitHub query results
    func getGitHubResults(for queryId: String) -> CachedQueryResult? {
        gitHubCache[queryId]
    }

    /// Store GitHub query results
    func setGitHubResults(_ results: [WorkItem], nextPageToken: String? = nil, for queryId: String) {
        gitHubCache[queryId] = CachedQueryResult(
            results: results,
            fetchedAt: Date(),
            nextPageToken: nextPageToken
        )
    }

    /// Clear GitHub cache for a specific query
    func clearGitHubCache(for queryId: String) {
        gitHubCache.removeValue(forKey: queryId)
    }

    /// Clear all GitHub cache
    func clearAllGitHubCache() {
        gitHubCache.removeAll()
    }

    // MARK: - General

    /// Clear all caches
    func clearAll() {
        gitHubCache.removeAll()
    }
}

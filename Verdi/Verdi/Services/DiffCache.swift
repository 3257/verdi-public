import Foundation

/// Cache key for PR diff lookup
struct DiffCacheKey: Hashable {
    let repoPath: String
    let prNumber: String
    let commitSha: String

    /// String representation for debugging
    var description: String {
        "\(repoPath):\(prNumber):\(commitSha)"
    }
}

/// Memory-based LRU cache for PR diffs
///
/// Caches parsed diff data to avoid repeated network fetches when switching
/// between reviewed PRs or re-visiting the Diff tab. Uses commit SHA in the
/// cache key for automatic invalidation when PRs are updated.
actor DiffCache {
    static let shared = DiffCache()

    private let maxEntries: Int = 15
    private var cache: [DiffCacheKey: PRDiff] = [:]
    private var accessOrder: [DiffCacheKey] = []

    /// Internal so tests can use a cache of their own; the app uses `shared`
    init() {}

    /// Retrieve a cached diff if available
    /// - Parameter key: The cache key (repoPath, prNumber, commitSha)
    /// - Returns: The cached PRDiff or nil if not found
    func get(key: DiffCacheKey) -> PRDiff? {
        guard let diff = cache[key] else {
            return nil
        }

        // Move to end of access order (most recently used)
        if let index = accessOrder.firstIndex(of: key) {
            accessOrder.remove(at: index)
            accessOrder.append(key)
        }

        return diff
    }

    /// Store a diff in the cache
    /// - Parameters:
    ///   - key: The cache key
    ///   - diff: The parsed PRDiff to cache
    func set(key: DiffCacheKey, diff: PRDiff) {
        // If key already exists, just update and move to end
        if cache[key] != nil {
            cache[key] = diff
            if let index = accessOrder.firstIndex(of: key) {
                accessOrder.remove(at: index)
                accessOrder.append(key)
            }
            return
        }

        // Evict LRU entries if at capacity
        while cache.count >= maxEntries, let oldest = accessOrder.first {
            accessOrder.removeFirst()
            cache.removeValue(forKey: oldest)
        }

        // Insert new entry
        cache[key] = diff
        accessOrder.append(key)
    }

    /// Clear cache entries for a specific PR
    /// - Parameters:
    ///   - repoPath: Repository path
    ///   - prNumber: PR number
    func clear(repoPath: String, prNumber: String) {
        let keysToRemove = cache.keys.filter {
            $0.repoPath == repoPath && $0.prNumber == prNumber
        }

        for key in keysToRemove {
            cache.removeValue(forKey: key)
            if let index = accessOrder.firstIndex(of: key) {
                accessOrder.remove(at: index)
            }
        }
    }

    /// Clear all cached diffs
    func clearAll() {
        cache.removeAll()
        accessOrder.removeAll()
    }

    /// Current number of cached entries (for debugging/testing)
    var count: Int {
        cache.count
    }
}

import Testing
import Foundation
@testable import Verdi

// MARK: - Query Result Cache Tests

/// Tests for the QueryResultCache actor that provides thread-safe caching of query results.
@Suite("Query Result Cache Tests", .serialized)
struct QueryResultCacheTests {

    // MARK: - Test Helpers

    private func createTestWorkItem(id: String = "TEST-123", title: String = "Test Item") -> WorkItem {
        WorkItem(
            id: id,
            title: title,
            source: .github,
            author: "Test Author",
            createdAt: Date(),
            url: URL(string: "https://github.com/example/repo/pull/\(id)")!,
            status: "Open",
            description: "Test description"
        )
    }

    // MARK: - GitHub Cache Tests

    @Test("GitHub cache returns nil when empty")
    func gitHubCacheReturnsNilWhenEmpty() async {
        let cache = QueryResultCache.shared
        await cache.clearAllGitHubCache()

        let result = await cache.getGitHubResults(for: "test-query-id")

        #expect(result == nil)
    }

    @Test("GitHub cache stores and retrieves results")
    func gitHubCacheStoresAndRetrievesResults() async {
        let cache = QueryResultCache.shared
        await cache.clearAllGitHubCache()

        let queryId = "github-query-\(UUID().uuidString)"
        let items = [createTestWorkItem(id: "#123"), createTestWorkItem(id: "#456")]

        await cache.setGitHubResults(items, for: queryId)
        let result = await cache.getGitHubResults(for: queryId)

        #expect(result != nil)
        #expect(result?.results.count == 2)
    }

    @Test("GitHub cache clears specific query")
    func gitHubCacheClearsSpecificQuery() async {
        let cache = QueryResultCache.shared
        await cache.clearAllGitHubCache()

        let queryId1 = "github-query-1-\(UUID().uuidString)"
        let queryId2 = "github-query-2-\(UUID().uuidString)"

        await cache.setGitHubResults([createTestWorkItem()], for: queryId1)
        await cache.setGitHubResults([createTestWorkItem()], for: queryId2)

        await cache.clearGitHubCache(for: queryId1)

        let result1 = await cache.getGitHubResults(for: queryId1)
        let result2 = await cache.getGitHubResults(for: queryId2)

        #expect(result1 == nil)
        #expect(result2 != nil)
    }

    @Test("GitHub cache clears all entries")
    func gitHubCacheClearsAllEntries() async {
        let cache = QueryResultCache.shared

        let queryId1 = "github-query-1-\(UUID().uuidString)"
        let queryId2 = "github-query-2-\(UUID().uuidString)"

        await cache.setGitHubResults([createTestWorkItem()], for: queryId1)
        await cache.setGitHubResults([createTestWorkItem()], for: queryId2)

        await cache.clearAllGitHubCache()

        let result1 = await cache.getGitHubResults(for: queryId1)
        let result2 = await cache.getGitHubResults(for: queryId2)

        #expect(result1 == nil)
        #expect(result2 == nil)
    }

    // MARK: - Clear All Tests

    @Test("Clear all clears GitHub cache")
    func clearAllClearsGitHubCache() async {
        let cache = QueryResultCache.shared

        let gitHubQueryId = "github-\(UUID().uuidString)"

        await cache.setGitHubResults([createTestWorkItem()], for: gitHubQueryId)

        await cache.clearAll()

        let gitHubResult = await cache.getGitHubResults(for: gitHubQueryId)

        #expect(gitHubResult == nil)
    }

    // MARK: - Overwrite Tests

    @Test("Setting cache overwrites previous entry")
    func settingCacheOverwritesPreviousEntry() async {
        let cache = QueryResultCache.shared
        await cache.clearAllGitHubCache()

        let queryId = "overwrite-test-\(UUID().uuidString)"

        await cache.setGitHubResults([createTestWorkItem()], for: queryId)
        await cache.setGitHubResults([createTestWorkItem(), createTestWorkItem()], for: queryId)

        let result = await cache.getGitHubResults(for: queryId)

        #expect(result?.results.count == 2)
    }
}

// MARK: - CachedQueryResult Tests

@Suite("Cached Query Result Tests")
struct CachedQueryResultTests {

    private func createTestWorkItem() -> WorkItem {
        WorkItem(
            id: "TEST-123",
            title: "Test Item",
            source: .github,
            author: "Test Author",
            createdAt: Date(),
            url: URL(string: "https://github.com/example/repo/pull/123")!,
            status: "Open",
            description: "Test description"
        )
    }

    @Test("timeAgo returns 'just now' for recent fetch")
    func timeAgoReturnsJustNowForRecentFetch() {
        let cached = CachedQueryResult(
            results: [createTestWorkItem()],
            fetchedAt: Date()
        )

        #expect(cached.timeAgo == "just now")
    }

    @Test("timeAgo returns minutes ago for older fetch")
    func timeAgoReturnsMinutesAgoForOlderFetch() {
        let fiveMinutesAgo = Date().addingTimeInterval(-5 * 60)
        let cached = CachedQueryResult(
            results: [createTestWorkItem()],
            fetchedAt: fiveMinutesAgo
        )

        #expect(cached.timeAgo == "5 min ago")
    }

    @Test("timeAgo returns hours ago for much older fetch")
    func timeAgoReturnsHoursAgoForMuchOlderFetch() {
        let twoHoursAgo = Date().addingTimeInterval(-2 * 3600)
        let cached = CachedQueryResult(
            results: [createTestWorkItem()],
            fetchedAt: twoHoursAgo
        )

        #expect(cached.timeAgo == "2 hours ago")
    }

    @Test("timeAgo returns hour singular for 1 hour")
    func timeAgoReturnsHourSingularForOneHour() {
        let oneHourAgo = Date().addingTimeInterval(-1 * 3600)
        let cached = CachedQueryResult(
            results: [createTestWorkItem()],
            fetchedAt: oneHourAgo
        )

        #expect(cached.timeAgo == "1 hour ago")
    }

    @Test("timeAgo returns days ago for very old fetch")
    func timeAgoReturnsDaysAgoForVeryOldFetch() {
        let twoDaysAgo = Date().addingTimeInterval(-2 * 86400)
        let cached = CachedQueryResult(
            results: [createTestWorkItem()],
            fetchedAt: twoDaysAgo
        )

        #expect(cached.timeAgo == "2 days ago")
    }

    @Test("isStale returns false for recent fetch")
    func isStaleReturnsFalseForRecentFetch() {
        let cached = CachedQueryResult(
            results: [createTestWorkItem()],
            fetchedAt: Date()
        )

        #expect(cached.isStale() == false)
    }

    @Test("isStale returns true for old fetch with default max age")
    func isStaleReturnsTrueForOldFetch() {
        let tenMinutesAgo = Date().addingTimeInterval(-10 * 60)
        let cached = CachedQueryResult(
            results: [createTestWorkItem()],
            fetchedAt: tenMinutesAgo
        )

        // Default max age is 5 minutes (300 seconds)
        #expect(cached.isStale() == true)
    }

    @Test("isStale respects custom max age")
    func isStaleRespectsCustomMaxAge() {
        let tenMinutesAgo = Date().addingTimeInterval(-10 * 60)
        let cached = CachedQueryResult(
            results: [createTestWorkItem()],
            fetchedAt: tenMinutesAgo
        )

        // With 15 minute max age, should not be stale
        #expect(cached.isStale(maxAge: 15 * 60) == false)

        // With 5 minute max age, should be stale
        #expect(cached.isStale(maxAge: 5 * 60) == true)
    }
}

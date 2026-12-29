import Testing
import Foundation
@testable import Verdi

/// A review's findings and its posted comments refer to the reviewed commit, so the diff they are
/// checked against must be the diff at that commit, not whatever the PR shows after a push.
@Suite("Diff at the reviewed commit")
struct DiffAtCommitTests {
    private actor Calls {
        var made: [String] = []
        func record(_ call: String) { made.append(call) }
    }

    private static let reviewed = "aaaa1111"
    private static let current = "bbbb2222"
    private static let base = "cccc3333"

    private static func diff(_ marker: String) -> String {
        """
        diff --git a/\(marker).swift b/\(marker).swift
        --- a/\(marker).swift
        +++ b/\(marker).swift
        @@ -0,0 +1 @@
        +let x = 1
        """
    }

    private func sources(head: String?, calls: Calls) -> DiffFetcher.CommitDiffSources {
        DiffFetcher.CommitDiffSources(
            commitRange: {
                await calls.record("range")
                guard let head else { throw CancellationError() }
                return (Self.base, head)
            },
            currentDiff: {
                await calls.record("current")
                return Self.diff("Current")
            },
            diffAtCommit: { base, head in
                await calls.record("compare \(base)...\(head)")
                return Self.diff("Reviewed")
            },
            cacheKey: { DiffCacheKey(repoPath: "o/r", prNumber: "1", commitSha: $0) }
        )
    }

    @Test("While the head is still the reviewed commit, the PR diff is used and cached")
    func headUnchanged() async throws {
        let calls = Calls()
        let cache = DiffCache()
        let diff = try await DiffFetcher.fetchCachedParsedDiff(
            commitSha: Self.reviewed, cache: cache, sources: sources(head: Self.reviewed, calls: calls))
        #expect(diff.files.map(\.displayPath) == ["Current.swift"])
        #expect(await calls.made == ["range", "current"])
        #expect(await cache.get(key: DiffCacheKey(repoPath: "o/r", prNumber: "1", commitSha: Self.reviewed)) != nil)
    }

    @Test("After a push, the diff comes from the comparison at the reviewed commit")
    func headMoved() async throws {
        let calls = Calls()
        let cache = DiffCache()
        let diff = try await DiffFetcher.fetchCachedParsedDiff(
            commitSha: Self.reviewed, cache: cache, sources: sources(head: Self.current, calls: calls))
        #expect(diff.files.map(\.displayPath) == ["Reviewed.swift"])
        #expect(await calls.made == ["range", "compare \(Self.base)...\(Self.reviewed)"])
    }

    @Test("When the head is unknown, the current diff is shown but not cached as the reviewed one")
    func headUnknown() async throws {
        let calls = Calls()
        let cache = DiffCache()
        let diff = try await DiffFetcher.fetchCachedParsedDiff(
            commitSha: Self.reviewed, cache: cache, sources: sources(head: nil, calls: calls))
        #expect(diff.files.map(\.displayPath) == ["Current.swift"])
        #expect(await cache.get(key: DiffCacheKey(repoPath: "o/r", prNumber: "1", commitSha: Self.reviewed)) == nil)
    }

    @Test("A cached diff answers without asking GitHub")
    func cacheHit() async throws {
        let calls = Calls()
        let cache = DiffCache()
        let source = sources(head: Self.current, calls: calls)
        _ = try await DiffFetcher.fetchCachedParsedDiff(commitSha: Self.reviewed, cache: cache, sources: source)
        _ = try await DiffFetcher.fetchCachedParsedDiff(commitSha: Self.reviewed, cache: cache, sources: source)
        #expect(await calls.made.count == 2)
    }
}

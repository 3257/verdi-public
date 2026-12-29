import Foundation
import Testing
@testable import Verdi

@Suite("Architecture boundaries")
struct ArchitectureBoundaryTests {
    @Test("Preparation fetches and stages the diff once through injected dependencies")
    func preparation() async throws {
        let probe = PreparationProbe()
        let diff = "diff --git a/A.swift b/A.swift\n+++ b/A.swift\n@@ -1 +1 @@\n-old\n+new\n"
        let dependencies = ReviewPreparationDependencies(fetchDiff: { _, _ in
            await probe.record()
            return diff
        }, fetchDelta: { _, _, _ in nil })
        let result = await ReviewContextPreparation.prepare(prNumber: "1", repoPath: "fixture/repo",
            prURL: URL(string: "https://example.com/pr/1")!, prTitle: "Test", head: nil, localClone: nil,
            settings: .init(useWorktrees: false, inlineChangedFiles: false, searchRoots: []),
            dependencies: dependencies, onEvent: { _ in })
        defer { if let folder = result.tempDirectory { try? FileManager.default.removeItem(at: folder) } }
        #expect(await probe.count == 1)
        #expect(result.context?.diff == diff && result.context?.changedFiles == ["A.swift"])
        #expect(result.lease == nil && result.tempDirectory != nil)
    }

    @Test("Preparation without a checkout records GitHub's merge base for Investigate")
    func preparationRecordsMergeBaseWithoutCheckout() async throws {
        let diff = "diff --git a/A.swift b/A.swift\n+++ b/A.swift\n@@ -1 +1 @@\n-old\n+new\n"
        let dependencies = ReviewPreparationDependencies(
            fetchDiff: { _, _ in diff }, fetchDelta: { _, _, _ in nil },
            fetchMergeBase: { repo, base, head in
                repo == "fixture/repo" && base == "main" && head == "head123" ? "base456" : nil
            })
        let head = HeadlessPRReview.PRHead(headRefOid: "head123", headRefName: "feature", baseRefName: "main",
                                           title: "Test", url: nil, additions: 1, deletions: 1)
        let result = await ReviewContextPreparation.prepare(prNumber: "1", repoPath: "fixture/repo",
            prURL: URL(string: "https://example.com/pr/1")!, prTitle: "Test", head: head, localClone: nil,
            settings: .init(useWorktrees: false, inlineChangedFiles: false, searchRoots: []),
            dependencies: dependencies, onEvent: { _ in })
        defer { if let folder = result.tempDirectory { try? FileManager.default.removeItem(at: folder) } }
        #expect(result.context?.mergeBaseSha == "base456")
        #expect(result.context?.headSha == "head123")
    }

    @Test("Staged pr.json carries the PR's CI checks, since agents run no gh")
    func stagedMetadataCarriesChecks() async throws {
        let diff = "diff --git a/A.swift b/A.swift\n+++ b/A.swift\n@@ -1 +1 @@\n-old\n+new\n"
        let dependencies = ReviewPreparationDependencies(fetchDiff: { _, _ in diff }, fetchDelta: { _, _, _ in nil })
        typealias Check = PRReadinessChecker.ViewPayload.Check
        let head = HeadlessPRReview.PRHead(
            headRefOid: "head123", headRefName: "feature", baseRefName: "main", title: "Test", url: nil,
            additions: 1, deletions: 1,
            statusCheckRollup: [
                Check(__typename: "CheckRun", name: "unit", status: "COMPLETED", conclusion: "FAILURE",
                      workflowName: "CI", detailsUrl: "https://example.com/run/1"),
                Check(__typename: "StatusContext", context: "lint", state: "PENDING")
            ])
        let result = await ReviewContextPreparation.prepare(prNumber: "1", repoPath: "fixture/repo",
            prURL: URL(string: "https://example.com/pr/1")!, prTitle: "Test", head: head, localClone: nil,
            settings: .init(useWorktrees: false, inlineChangedFiles: false, searchRoots: []),
            dependencies: dependencies, onEvent: { _ in })
        defer { if let folder = result.tempDirectory { try? FileManager.default.removeItem(at: folder) } }
        let folder = try #require(result.context?.contextDirectory)
        let metadata = try #require(JSONSerialization.jsonObject(
            with: Data(contentsOf: folder.appending(path: "pr.json"))) as? [String: Any])
        let checks = try #require(metadata["checks"] as? [[String: String]])
        #expect(checks == [
            ["name": "unit", "workflow": "CI", "status": "COMPLETED", "result": "FAILURE",
             "url": "https://example.com/run/1"],
            ["name": "lint", "result": "PENDING"]
        ])
    }

    @Test("Cancelled preparation performs no network work")
    func cancelledPreparation() async {
        let probe = PreparationProbe()
        let dependencies = ReviewPreparationDependencies(fetchDiff: { _, _ in
            await probe.record(); return ""
        }, fetchDelta: { _, _, _ in nil })
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await ReviewContextPreparation.prepare(prNumber: "1", repoPath: "fixture/repo",
                prURL: URL(string: "https://example.com/pr/1")!, prTitle: "Test", head: nil, localClone: nil,
                settings: .init(useWorktrees: false, inlineChangedFiles: false, searchRoots: []),
                dependencies: dependencies, onEvent: { _ in })
        }
        let result = await task.value
        #expect(result.context == nil && result.lease == nil && result.tempDirectory == nil)
        #expect(await probe.count == 0)
    }

    @Test("Concurrent export configurations cannot inherit each other's folder or encryption")
    func settingsIsolation() async throws {
        try await withThrowingTaskGroup(of: String.self) { group in
            for index in 0..<20 {
                group.addTask {
                    let value = ReviewExportConfiguration(dedicatedPath: "fixture-\(index)", encryptExports: index.isMultiple(of: 2))
                    return await ReviewExportContext.$configuration.withValue(value) {
                        await Task.yield()
                        #expect(ReviewNotesSyncSettings.encryptExports == index.isMultiple(of: 2))
                        return ReviewNotesSyncSettings.dedicatedPath
                    }
                }
            }
            var values: Set<String> = []
            for try await result in group { values.insert(result) }
            #expect(values == Set((0..<20).map { "fixture-\($0)" }))
        }
        #expect(ReviewExportContext.configuration == nil)
    }

    @Test("Custom review storage uses only the supplied folder")
    @MainActor func customStorage() {
        let directory = FileManager.default.temporaryDirectory.appending(path: "review-store-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ReviewedPRStore(storage: BoundaryMemoryStorage(), reviewsDirectory: directory)
        #expect(store.reviewsDirectory == directory)
    }

    @Test("Injected feedback stores never enqueue production exports")
    @MainActor func injectedStoreDoesNotMirror() {
        let before = AutomaticReviewExports.shared.revision
        let store = FeedbackStore(storage: BoundaryMemoryStorage())
        let finding = PRRecommendation(file: "Fixture.swift", line: 1, type: .bug,
            severity: .warning, confidence: .high, title: "Fixture", comment: "Synthetic finding")
        let configuration = ReviewExportConfiguration(enabled: true, feedbackEnabled: true, exportOnChange: true)
        ReviewExportContext.$configuration.withValue(configuration) {
            store.addRejection(finding)
        }
        #expect(store.count == 1)
        #expect(AutomaticReviewExports.shared.revision == before)
    }
}

@Suite("Reviews without a local clone")
struct NoLocalCloneReviewTests {
    private static let prDiff = """
    diff --git a/pr.txt b/pr.txt
    --- a/pr.txt
    +++ b/pr.txt
    @@ -1 +1,2 @@
     one
    +two

    """
    /// GitHub's `reviewed...head` diff after "Update branch": the base commit's file is in it
    private static let delta = """
    diff --git a/other.txt b/other.txt
    new file mode 100644
    --- /dev/null
    +++ b/other.txt
    @@ -0,0 +1 @@
    +someone else
    diff --git a/pr.txt b/pr.txt
    --- a/pr.txt
    +++ b/pr.txt
    @@ -1 +1,2 @@
     one
    +two

    """

    @Test("Comparison metadata parses the merge base and both commit counts")
    func parseComparison() {
        #expect(DeltaDiff.parseComparison("abc123\t3\t1\n")
            == DeltaDiff.GitHubComparison(mergeBase: "abc123", aheadBy: 3, behindBy: 1))
        #expect(DeltaDiff.parseComparison("abc123\t3") == nil)
        #expect(DeltaDiff.parseComparison("not metadata") == nil)
    }

    @Test("Diff paths include deleted and binary files")
    func diffPaths() {
        let diff = """
        diff --git a/Gone.swift b/Gone.swift
        deleted file mode 100644
        --- a/Gone.swift
        +++ /dev/null
        @@ -1 +0,0 @@
        -gone
        diff --git a/icon.png b/icon.png
        Binary files a/icon.png and b/icon.png differ

        """
        #expect(DeltaDiff.paths(in: diff) == ["Gone.swift", "icon.png"])
    }

    @Test("A GitHub delta after merging the base branch keeps only the PR's files and commits")
    func scopeAfterBaseMerge() throws {
        let scoped = try #require(DeltaDiff.scopeGitHubDelta(
            Self.delta, previousSha: "reviewed", prDiff: Self.prDiff,
            sinceReview: .init(mergeBase: "reviewed", aheadBy: 3, behindBy: 0),
            baseSinceReview: .init(mergeBase: "old", aheadBy: 1, behindBy: 1)))
        #expect(DeltaDiff.changedFiles(in: scoped.diff) == ["pr.txt"])
        #expect(scoped.diff.contains("+two"))
        #expect(scoped.commitCount == 2)
    }

    @Test("A GitHub delta without a base merge stays whole, with GitHub's commit count")
    func scopeWithoutBaseMerge() throws {
        let scoped = try #require(DeltaDiff.scopeGitHubDelta(
            Self.delta, previousSha: "REVIEWED", prDiff: Self.prDiff,
            sinceReview: .init(mergeBase: "reviewed", aheadBy: 2, behindBy: 0),
            baseSinceReview: .init(mergeBase: "base", aheadBy: 4, behindBy: 0)))
        #expect(scoped.diff == Self.delta)
        #expect(scoped.commitCount == 2)
    }

    @Test("A rebased PR, or one whose ancestry is unknown, has no GitHub delta")
    func scopeRebasedOrUnknown() throws {
        #expect(DeltaDiff.scopeGitHubDelta(
            Self.delta, previousSha: "reviewed", prDiff: Self.prDiff,
            sinceReview: .init(mergeBase: "elsewhere", aheadBy: 5, behindBy: 2),
            baseSinceReview: nil) == nil)
        // A failed ancestry check must not pass a force-pushed range off as new commits
        #expect(DeltaDiff.scopeGitHubDelta(
            Self.delta, previousSha: "reviewed", prDiff: Self.prDiff, sinceReview: nil, baseSinceReview: nil) == nil)
        // An unknown base comparison keeps only the PR's own files, since base merges may be in the delta
        let unknownBase = try #require(DeltaDiff.scopeGitHubDelta(
            Self.delta, previousSha: "reviewed", prDiff: Self.prDiff,
            sinceReview: .init(mergeBase: "reviewed", aheadBy: 3, behindBy: 0), baseSinceReview: nil))
        #expect(DeltaDiff.changedFiles(in: unknownBase.diff) == ["pr.txt"])
        #expect(unknownBase.commitCount == 3)
    }

    @Test("Re-review preparation without a clone scopes the delta and flags the missing clone")
    func preparationWithoutClone() async throws {
        let dependencies = ReviewPreparationDependencies(
            fetchDiff: { _, _ in Self.prDiff },
            fetchDelta: { _, previous, head in previous == "reviewed" && head == "head123" ? Self.delta : nil },
            fetchMergeBase: { _, _, _ in "base456" },
            fetchComparison: { _, base, head in
                switch (base, head) {
                case ("reviewed", "head123"): .init(mergeBase: "reviewed", aheadBy: 3, behindBy: 0)
                case ("base456", "reviewed"): .init(mergeBase: "old", aheadBy: 1, behindBy: 1)
                default: nil
                }
            })
        let head = HeadlessPRReview.PRHead(headRefOid: "head123", headRefName: "feature", baseRefName: "main",
                                           title: "Test", url: nil, additions: 1, deletions: 0)
        let seed = IncrementalSeed(previousSha: "reviewed", priorFindings: [], postedIds: [], previousSummary: "")
        let events = EventLog()
        let result = await ReviewContextPreparation.prepare(prNumber: "1", repoPath: "fixture/repo",
            prURL: URL(string: "https://example.com/pr/1")!, prTitle: "Test", head: head, localClone: nil,
            incremental: seed,
            settings: .init(useWorktrees: true, inlineChangedFiles: false, searchRoots: []),
            dependencies: dependencies, onEvent: { events.append($0) })
        defer { if let folder = result.tempDirectory { try? FileManager.default.removeItem(at: folder) } }
        let context = try #require(result.context)
        #expect(context.reviewedWithoutLocalClone)
        #expect(context.changedFiles == ["pr.txt"])
        #expect(context.incremental?.commitCount == 2)
        #expect(context.mergeBaseSha == "base456")
        #expect(events.contains(.withoutLocalClone))
    }

    @Test("Progress and the saved pack record a review without a local clone")
    func progressAndPack() throws {
        var progress = ReviewInProgress(id: "fixture", prNumber: "1", prTitle: "Fixture",
            prURL: URL(string: "https://example.com/1")!, repoPath: "fixture/repo", author: "fixture",
            startedAt: Date(), configuredEffort: "Medium")
        progress.apply(.withoutLocalClone)
        #expect(progress.reviewedWithoutLocalClone)
        #expect(progress.entries.last?.text == ReviewCodeContext.withoutLocalCloneNotice)

        var pack = ReviewContextPack(prNumber: "1", repoPath: "fixture/repo",
            prURL: URL(string: "https://example.com/1")!, prTitle: "Fixture", changedFiles: [],
            agents: [], createdAt: Date(timeIntervalSince1970: 0))
        let olderPack = try ReviewContextPack.load(from: try pack.encoded())
        #expect(olderPack.reviewedWithoutLocalClone == nil)
        pack.reviewedWithoutLocalClone = true
        #expect(try ReviewContextPack.load(from: try pack.encoded()).reviewedWithoutLocalClone == true)
    }
}

/// Every access to `events` holds `lock`.
private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [ReviewProgressEvent] = []
    func append(_ event: ReviewProgressEvent) { lock.withLock { events.append(event) } }
    func contains(_ event: ReviewProgressEvent) -> Bool { lock.withLock { events.contains(event) } }
}

private actor PreparationProbe {
    private(set) var count = 0
    func record() { count += 1 }
}

/// Accessed only by its MainActor-owned store.
private final class BoundaryMemoryStorage: StorageProvider, @unchecked Sendable {
    private var data: Data?
    func load() throws -> Data? { data }
    func save(_ data: Data) throws { self.data = data }
}

@Suite("Resume reviewer slot")
struct ResumeReviewerSlotTests {
    @Test("Preparation asks the pool for the slot the saved session ran in")
    func preparationPassesPreferredPath() async throws {
        let clone = FileManager.default.temporaryDirectory.appending(path: "resume-slot-\(UUID().uuidString)")
        let saved = URL(fileURLWithPath: "/fixture/worktrees/owner__repo/slot-3")
        let requested = PreferredPathProbe()
        let diff = "diff --git a/A.swift b/A.swift\n+++ b/A.swift\n@@ -1 +1 @@\n-old\n+new\n"
        var dependencies = ReviewPreparationDependencies(fetchDiff: { _, _ in diff }, fetchDelta: { _, _, _ in nil })
        dependencies.acquireWorktree = { _, _, _, preferred in
            await requested.record(preferred)
            return nil
        }
        let head = HeadlessPRReview.PRHead(headRefOid: "head123", headRefName: "reviewed-head123", baseRefName: "main",
                                           title: "Test", url: nil, additions: 1, deletions: 1)
        let result = await ReviewContextPreparation.prepare(prNumber: "1", repoPath: "fixture/repo",
            prURL: URL(string: "https://example.com/pr/1")!, prTitle: "Test", head: head,
            localClone: ResolvedClone(path: clone, source: .configured), preferredPath: saved,
            settings: .init(useWorktrees: true, inlineChangedFiles: false, searchRoots: []),
            dependencies: dependencies, onEvent: { _ in })
        defer { if let folder = result.tempDirectory { try? FileManager.default.removeItem(at: folder) } }
        #expect(await requested.paths == [saved])
    }

    @Test("A saved directory path matches its lease URL despite the trailing slash")
    func resumesInPlaceComparesPaths() throws {
        let slot = FileManager.default.temporaryDirectory.appending(path: "resume-slot-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: slot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: slot) }
        let saved = URL(fileURLWithPath: slot.path)
        #expect(saved != slot)
        #expect(HeadlessPRReview.resumesInPlace(savedDirectory: saved, workingDirectory: slot))
        let parent = slot.deletingLastPathComponent()
        #expect(!HeadlessPRReview.resumesInPlace(savedDirectory: saved, workingDirectory: parent))
        #expect(!HeadlessPRReview.resumesInPlace(savedDirectory: nil, workingDirectory: slot))
    }
}

private actor PreferredPathProbe {
    private(set) var paths: [URL?] = []
    func record(_ path: URL?) { paths.append(path) }
}

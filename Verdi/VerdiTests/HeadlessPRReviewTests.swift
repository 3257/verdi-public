import Foundation
import Testing
@testable import Verdi

@Suite("Headless PR review gates")
@MainActor
struct HeadlessPRReviewTests {
    private let url = URL(string: "https://github.com/example/fixture/pull/123")!

    private func head(sha: String = "fixture-sha", lines: Int = 10) -> HeadlessPRReview.PRHead {
        .init(headRefOid: sha, headRefName: "fixture", baseRefName: "main",
              title: "Synthetic review", url: url.absoluteString, additions: lines, deletions: 0)
    }

    private func store(at directory: URL) -> ReviewedPRStore {
        ReviewedPRStore(storage: SavedQueryStoreTests.InMemoryStorage(), reviewsDirectory: directory)
    }

    private func previous() -> ReviewedPR {
        ReviewedPR(prNumber: "123", prTitle: "Synthetic review", prURL: url,
                   repoPath: "example/fixture", author: "fixture", reviewedAt: Date(),
                   reviewFilePath: "fixture.md", commitSha: "fixture-sha", usage: nil,
                   findingOutcomes: nil, carriedRecommendationIds: nil, conversation: nil)
    }

    @Test("Unchanged head exits before provider, notifications or writes")
    func unchangedHead() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = store(at: directory)
        let fixtureHead = head()
        let result = await withCheckedContinuation { continuation in
            HeadlessPRReview.reviewPR(prURL: url, prNumber: UUID().uuidString, prTitle: "Synthetic review",
                author: "fixture", repoPath: "example/fixture", store: store,
                incrementalFrom: previous(), oversizedPolicy: .skip, readinessPolicy: .allow,
                metadata: .init(head: { _, _ in fixtureHead }, readiness: { _, _, _ in
                    Issue.record("Readiness was disabled"); return nil
                }), onComplete: { continuation.resume(returning: $0) })
        }
        guard case .failure(let error) = result,
              case .noNewCommits(let sha) = error as? ReviewGateError else {
            Issue.record("Expected noNewCommits, got \(result)"); return
        }
        #expect(sha == "fixture-sha")
        #expect(store.reviewedPRs.isEmpty)
        #expect(store.reviewsInProgress.isEmpty)
        #expect((try FileManager.default.contentsOfDirectory(atPath: directory.path)).isEmpty)
    }

    @Test("Oversized skip refuses the fetched head without running a provider")
    func oversizedSkip() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = store(at: directory)
        let fixtureHead = head(lines: 100_000)
        let result = await withCheckedContinuation { continuation in
            HeadlessPRReview.reviewPR(prURL: url, prNumber: UUID().uuidString, prTitle: "Synthetic review",
                author: "fixture", repoPath: "example/fixture", store: store,
                oversizedPolicy: .skip, readinessPolicy: .allow,
                metadata: .init(head: { _, _ in fixtureHead }, readiness: { _, _, _ in nil }),
                onComplete: { continuation.resume(returning: $0) })
        }
        guard case .failure(let error) = result,
              case .oversized(let lines, let limit) = error as? ReviewGateError else {
            Issue.record("Expected oversized, got \(result)"); return
        }
        #expect(lines == 100_000)
        #expect(limit < lines)
        #expect(store.reviewsInProgress.isEmpty)
        #expect(store.reviewedPRs.isEmpty)
    }

    @Test("Readiness skip reports actual supplied issues before starting a review")
    func readinessSkip() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = store(at: directory)
        let fixtureHead = head()
        let result = await withCheckedContinuation { continuation in
            HeadlessPRReview.reviewPR(prURL: url, prNumber: UUID().uuidString, prTitle: "Synthetic review",
                author: "fixture", repoPath: "example/fixture", store: store,
                readinessPolicy: .skip,
                metadata: .init(head: { _, _ in fixtureHead }, readiness: { _, _, _ in
                    .init(issues: [.init(kind: .failingChecks, detail: "Fixture build failed")])
                }), onComplete: { continuation.resume(returning: $0) })
        }
        guard case .failure(let error) = result,
              case .notReady(let issues) = error as? ReviewGateError else {
            Issue.record("Expected notReady, got \(result)"); return
        }
        #expect(issues == ["Fixture build failed"])
        #expect(store.reviewsInProgress.isEmpty)
    }

    @Test("Immediate Stop prevents even metadata access")
    func cancellationBeforeMetadata() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = store(at: directory)
        let number = UUID().uuidString
        let result = await withCheckedContinuation { continuation in
            HeadlessPRReview.reviewPR(prURL: url, prNumber: number, prTitle: "Synthetic review",
                author: "fixture", repoPath: "example/fixture", store: store,
                readinessPolicy: .allow,
                metadata: .init(head: { _, _ in
                    Issue.record("Cancelled preparation fetched metadata"); return nil
                }, readiness: { _, _, _ in nil }),
                onComplete: { continuation.resume(returning: $0) })
            let key = ReviewProcessRegistry.key(prNumber: number, repoPath: "example/fixture")
            ReviewSessionTasks.shared.cancel(key: "prepare-\(key)")
        }
        guard case .failure(let error) = result else { Issue.record("Expected cancellation"); return }
        #expect(error is CancellationError)
        #expect(store.reviewsInProgress.isEmpty)
    }

    /// Starts a review whose head lookup waits until Stop, so the PR stays in preparation
    private func startPreparingReview(number: String, store: ReviewedPRStore) async -> Result<ReviewedPR, Error> {
        await withCheckedContinuation { continuation in
            HeadlessPRReview.reviewPR(prURL: url, prNumber: number, prTitle: "Synthetic review",
                author: "fixture", repoPath: "example/fixture", store: store, readinessPolicy: .allow,
                metadata: .init(head: { _, _ in
                    try? await Task.sleep(for: .seconds(30)); return nil
                }, readiness: { _, _, _ in nil }),
                onComplete: { continuation.resume(returning: $0) })
            let refused = ReviewProcessRegistry.shared.isRunning(prNumber: number, repoPath: "example/fixture")
            #expect(refused, "preparation counts as a running review")
            ReviewProcessRegistry.shared.cancel(prNumber: number, repoPath: "example/fixture")
        }
    }

    @Test("A second review of a PR in preparation is refused and still completes")
    func duplicateReviewRefused() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = store(at: directory)
        let number = UUID().uuidString
        let key = ReviewProcessRegistry.key(prNumber: number, repoPath: "example/fixture")
        defer { ReviewProcessRegistry.shared.finish(key) }
        var second: Result<ReviewedPR, Error>?
        let first = await withCheckedContinuation { continuation in
            HeadlessPRReview.reviewPR(prURL: url, prNumber: number, prTitle: "Synthetic review",
                author: "fixture", repoPath: "example/fixture", store: store, readinessPolicy: .allow,
                metadata: .init(head: { _, _ in
                    try? await Task.sleep(for: .seconds(30)); return nil
                }, readiness: { _, _, _ in nil }),
                onComplete: { continuation.resume(returning: $0) })
            HeadlessPRReview.reviewPR(prURL: url, prNumber: number, prTitle: "Synthetic review",
                author: "fixture", repoPath: "example/fixture", store: store, readinessPolicy: .allow,
                metadata: .init(head: { _, _ in
                    Issue.record("The refused review fetched metadata"); return nil
                }, readiness: { _, _, _ in nil }),
                onComplete: { second = $0 })
            ReviewSessionTasks.shared.cancel(key: "prepare-\(key)")
        }
        guard case .failure(let refusal) = second, case .alreadyRunning = refusal as? ReviewGateError else {
            Issue.record("Expected alreadyRunning, got \(String(describing: second))"); return
        }
        guard case .failure(let error) = first else { Issue.record("Expected cancellation"); return }
        #expect(error is CancellationError)
        #expect(store.reviewsInProgress.isEmpty)
    }

    @Test("A Stop during the head lookup does not stop the next review of the PR")
    func staleStopMarkerCleared() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = store(at: directory)
        let number = UUID().uuidString
        let key = ReviewProcessRegistry.key(prNumber: number, repoPath: "example/fixture")
        defer { ReviewProcessRegistry.shared.finish(key) }
        let stopped = await startPreparingReview(number: number, store: store)
        guard case .failure(let error) = stopped else { Issue.record("Expected cancellation"); return }
        #expect(error is CancellationError)
        #expect(ReviewProcessRegistry.shared.isCancelled(key), "the early exit leaves the Stop marker")
        for _ in 0..<100 where ReviewProcessRegistry.shared.isRunning(prNumber: number, repoPath: "example/fixture") {
            try await Task.sleep(for: .milliseconds(5))
        }

        let fixtureHead = head()
        let next = await withCheckedContinuation { continuation in
            HeadlessPRReview.reviewPR(prURL: url, prNumber: number, prTitle: "Synthetic review",
                author: "fixture", repoPath: "example/fixture", store: store, readinessPolicy: .skip,
                metadata: .init(head: { _, _ in fixtureHead }, readiness: { _, _, _ in
                    .init(issues: [.init(kind: .failingChecks, detail: "Fixture build failed")])
                }), onComplete: { continuation.resume(returning: $0) })
        }
        guard case .failure(let gate) = next, case .notReady = gate as? ReviewGateError else {
            Issue.record("Expected the next review to reach the readiness gate, got \(next)"); return
        }
        #expect(!ReviewProcessRegistry.shared.isCancelled(key))
    }

    @Test("Resume needs the reviewed commit checked out in the saved directory")
    func checkoutVerification() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "verdi-resume-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let checkout = root.appending(path: "slot-1")
        try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
        func git(_ arguments: [String]) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.com",
                                 "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"] + arguments
            process.currentDirectoryURL = checkout
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (String(bytes: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        _ = try git(["init", "-q"])
        _ = try git(["commit", "-q", "--allow-empty", "-m", "fixture"])
        let headSha = try git(["rev-parse", "HEAD"])
        try #require(!headSha.isEmpty)

        func record(_ directory: URL, headSha: String?) -> InterruptedReviewRecord {
            InterruptedReviewRecord(sessionId: UUID().uuidString, prNumber: "42", prTitle: "Fixture", author: "author",
                repoPath: "owner/repo", prURL: url, providerType: .claudeCode, workingDirectory: directory,
                headSha: headSha, createdAt: Date())
        }
        let staging = root.appending(path: "staging")
        let staged = staging.appending(path: "owner__repo-42-run")
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)

        func matches(_ directory: URL, _ headSha: String?) async -> Bool {
            await HeadlessPRReview.checkoutMatches(record(directory, headSha: headSha), stagingRoot: staging)
        }
        #expect(await matches(checkout, headSha))
        #expect(!(await matches(checkout, String(repeating: "0", count: 40))))
        #expect(!(await matches(checkout, nil)))
        #expect(!(await matches(root.appending(path: "missing"), headSha)))
        #expect(await matches(staged, nil))
    }
}

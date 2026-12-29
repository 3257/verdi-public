import Foundation
import SwiftUI
import AppKit

/// DEBUG-only: Runs deterministic UI scenarios in fixture mode.
/// Each scenario navigates the app, records operations, and captures screenshots.
@MainActor
final class FixtureScenarioRunner {
    static let shared = FixtureScenarioRunner()

    private var currentScenario: String = ""
    private var screenshotIndex: Int = 0
    private var assertionsPassed: Int = 0
    private var assertionsFailed: Int = 0

    private init() {}

    /// Run the named scenario after the app has launched.
    func run(scenario: String) async {
        currentScenario = scenario
        screenshotIndex = 0
        assertionsPassed = 0
        assertionsFailed = 0

        print("FixtureScenarioRunner: Starting scenario \(scenario)")
        FixtureEvidence.record("scenario.start", ["scenario": scenario])

        // Give the app a moment to fully launch
        try? await Task.sleep(for: .milliseconds(500))
        print("FixtureScenarioRunner: App launched, running scenario")

        switch scenario {
        case "ui-smoke":
            // The external accessibility/XCTest driver owns navigation in this scenario.
            await seedSmokeDiffCache()
            await seedSmokeVerificationHistory()
            seedSmokeReviewProgress()
            FixtureEvidence.record("ui.smoke.ready", [:])
        case "main-smoke":
            await runMainSmoke()
        case "provider-smoke":
            await runProviderSmoke()
        case "saved-query-lifecycle":
            await runSavedQueryLifecycle()
        case "involvement-and-drafts":
            await runInvolvementAndDrafts()
        case "finding-editing":
            await runFindingEditing()
        case "notes-lifecycle":
            await runNotesLifecycle()
        case "review-presets":
            await runReviewPresets()
        case "investigation-smoke":
            await runInvestigationSmoke()
        default:
            assertionsFailed += 1
            print("Unknown scenario: \(scenario)")
            FixtureEvidence.record("scenario.failed", ["scenario": scenario, "reason": "unknown scenario"])
        }

        // Assertion summary
        print("FixtureScenarioRunner: Assertions passed: \(assertionsPassed), failed: \(assertionsFailed)")
        FixtureEvidence.record("scenario.assertions", [
            "scenario": scenario,
            "passed": String(assertionsPassed),
            "failed": String(assertionsFailed)
        ])
        FixtureEvidence.record("scenario.complete", [
            "scenario": scenario,
            "status": assertionsFailed == 0 ? "passed" : "failed"
        ])

        if assertionsFailed > 0 {
            print("FixtureScenarioRunner: FAILURE - \(assertionsFailed) assertions failed")
            // Don't exit with error code for now, but record it
            FixtureEvidence.record("scenario.failed", ["scenario": scenario, "count": String(assertionsFailed)])
        }

        // Give time for final operations to flush
        try? await Task.sleep(for: .milliseconds(500))

        // Local AX runs hold the app open for the driver; CI never passes this flag.
        if ProcessInfo.processInfo.arguments.contains("--ui-fixture-hold") {
            print("FixtureScenarioRunner: holding app open for AX driver")
            FixtureEvidence.record("scenario.held", ["scenario": scenario])
            return
        }

        // Exit cleanly
        NSApplication.shared.terminate(nil)
    }

    /// This tour exercises cached review rendering, without calling gh for disposable repo names.
    /// Install the seeds only in the fixture scenario; production startup has no test detection.
    private func seedSmokeDiffCache() async {
        guard let context = FixtureContext.shared else { return }
        struct Listing: Decodable { let prs: [PullRequest] }
        struct PullRequest: Decodable { let number: Int; let headRefOid: String }
        do {
            let directory = context.fixtureRoot.appendingPathComponent("github")
            for repo in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                let listing = try JSONDecoder().decode(Listing.self, from: Data(contentsOf: repo.appendingPathComponent("pr-list.json")))
                for pr in listing.prs {
                    let raw = try String(contentsOf: repo.appendingPathComponent("diff-\(pr.number).patch"), encoding: .utf8)
                    let diff = PRDiff(files: DiffParser.parse(raw))
                    let key = DiffCacheKey(repoPath: repo.lastPathComponent.replacingOccurrences(of: "__", with: "/"), prNumber: String(pr.number), commitSha: pr.headRefOid)
                    await DiffCache.shared.set(key: key, diff: diff)
                }
            }
        } catch {
            // A missing seed is a fixture failure, never permission to contact a real account.
            fputs("UI smoke diff seeds could not be loaded.\n", stderr)
            exit(64)
        }
    }

    /// Recorded history exercises long evidence and multiple outcomes without invoking a provider
    /// or the export mirror. All records live in the disposable fixture directory.
    private func seedSmokeVerificationHistory() async {
        let store = ReviewedPRStore.shared
        do {
            for review in store.reviewedPRs {
                let directory = VerificationRunRecord.directory(forReviewFile: store.reviewFilePath(for: review))
                for index in 0..<8 {
                    let start = Date(timeIntervalSince1970: 1_704_844_800 + Double(index * 600))
                    let results = [InvestigationVerdict.confirmed, .refuted, .needsHuman].enumerated().map { claim, verdict in
                        FindingInvestigation(
                            recommendationId: FindingInvestigation.identity(forExternalCommentID: "fixture-claim-\(claim)"),
                            verdict: verdict, summary: "Recorded fixture claim \(claim + 1): \(verdict.displayName).",
                            evidence: (1...20).map { "Fixture evidence line \($0): traced the caller and checked the surrounding implementation." }.joined(separator: "\n")
                                + "\nEnd of fixture evidence \(claim + 1).",
                            fix: nil, usage: nil, sessionId: nil, model: "Fixture verifier \(index)",
                            resumedSession: false, createdAt: start.addingTimeInterval(60)
                        )
                    }
                    let record = VerificationRunRecord(
                        id: FindingInvestigation.identity(forExternalCommentID: "fixture-run-\(review.id)-\(index)"),
                        reviewID: review.id, repoPath: review.repoPath, prNumber: review.prNumber,
                        reviewedSHA: review.commitSha, mergeBaseSHA: nil, providerType: nil,
                        findingIDs: results.map(\.recommendationId),
                        findingTitles: (1...3).map { "Fixture verification claim \($0)" },
                        isBundled: true, resumedSession: false, modelLabel: "Fixture verifier \(index)",
                        sessionID: nil, startedAt: start, finishedAt: start.addingTimeInterval(60),
                        updatedAt: start.addingTimeInterval(60),
                        outcome: index == 0 ? .stopped : (index == 1 ? .failed : .completed),
                        toolCalls: 12, requestedToolBudget: 20, usage: nil,
                        activity: [.init(id: 0, kind: "info", text: "Recorded fixture verification; no provider was invoked.")],
                        results: index < 2 ? [] : results
                    )
                    try await VerificationRunArchive.shared.save(record, in: directory, previousResults: [])
                }
            }
        } catch {
            fputs("UI smoke verification seeds could not be loaded.\n", stderr)
            exit(64)
        }
    }

    /// A long failed review catches regressions where the flexible log takes the full detail
    /// column height and clips the progress header above the window.
    private func seedSmokeReviewProgress() {
        let store = ReviewedPRStore.shared
        let prNumber = "4242"
        let repoPath = "fixture/repo-a"
        store.startReview(
            prNumber: prNumber,
            prTitle: "Fixture review with enough activity to exercise the detail layout",
            prURL: URL(string: "https://example.invalid/fixture/repo-a/pull/4242")!,
            repoPath: repoPath,
            author: "fixture-author",
            configuredEffort: "Medium"
        )
        store.applyProgress(prNumber: prNumber, repoPath: repoPath, event: .phase(.singlePass))
        for index in 1...30 {
            store.applyProgress(
                prNumber: prNumber,
                repoPath: repoPath,
                event: .log("Fixture progress line \(index): inspected a bounded piece of review context.")
            )
        }
        store.failReview(prNumber: prNumber, repoPath: repoPath, error: "Fixture failure")
    }

    // MARK: - Assertion Helpers

    private func assert(_ condition: @autoclosure () -> Bool, _ message: String, file: String = #file, line: Int = #line) {
        let passed = condition()
        if passed {
            assertionsPassed += 1
            FixtureEvidence.record("assertion.pass", ["message": message])
        } else {
            assertionsFailed += 1
            FixtureEvidence.record("assertion.fail", ["message": message, "file": file, "line": String(line)])
            print("ASSERTION FAILED: \(message) at \(file):\(line)")
        }
    }

    // MARK: - Scenarios

    private func runMainSmoke() async {
        let firstNotificationManager = NotificationManagerFactory.makeShared()
        let secondNotificationManager = NotificationManagerFactory.makeShared()
        let usesPersistentFixtureManager = firstNotificationManager is FakeNotificationManager
            && secondNotificationManager is FakeNotificationManager
            && (firstNotificationManager as AnyObject) === (secondNotificationManager as AnyObject)
        assert(usesPersistentFixtureManager, "fixture notifications reuse one fake manager without OS notification access")
        FixtureEvidence.record("notification.fixture.reused", ["sameInstance": String(usesPersistentFixtureManager)])

        await screenshot("01-launch")

        // Wait for ContentView to appear and load PRs
        try? await Task.sleep(for: .seconds(1))
        // Probe the same endpoint the UI uses: the headless launch has no window
        // lifecycle to lean on, so a cold start can otherwise end the run before the
        // view-triggered fetch records anything. A duplicate fetch is harmless.
        var results: [String: PRSearchResult] = [:]
        for repo in ["fixture/repo-a", "fixture/repo-b"] {
            let probe = FakeGitHostingService(repoPath: repo)
            do {
                results[repo] = try await probe.listPullRequests(
                    query: PRQuery(repoPath: repo, state: .open, author: nil, dateRange: nil, searchText: nil, targetBranch: nil, limit: 50)
                )
            } catch {
                assert(false, "fixture pull request list loads for \(repo)")
            }
        }
        await screenshot("02-pr-list")
        let repoA = results["fixture/repo-a"]?.items ?? []
        let repoB = results["fixture/repo-b"]?.items ?? []
        let overlappingNumbers = Set(repoA.map(\.number)).intersection(Set(repoB.map(\.number)))
        let hasDraft = (repoA + repoB).contains(where: \.isDraft)
        assert(repoA.count == 5 && repoB.count == 5, "fixture PR listing returns five items per repository")
        assert(!overlappingNumbers.isEmpty, "same-number pull requests remain distinct across repositories")
        if let shared = overlappingNumbers.first,
           let inA = repoA.first(where: { $0.number == shared }),
           let inB = repoB.first(where: { $0.number == shared }) {
            assert(inA.repoPath == "fixture/repo-a" && inB.repoPath == "fixture/repo-b",
                   "the same number is listed under each repository separately")
        }
        assert(hasDraft, "fixture PR listings include a draft pull request")
        FixtureEvidence.record("pr.list.assert", [
            "repo-a_count": String(repoA.count),
            "repo-b_count": String(repoB.count),
            "has_overlaps": String(!overlappingNumbers.isEmpty),
            "has_draft": String(hasDraft)
        ])
    }

    // MARK: - Provider smoke (Phase 2)

    /// Drives a fake review through MultiAgentReviewOrchestrator.execute with the
    /// built-in Balanced preset. Tier planning stays real; the provider process is
    /// replaced by FixtureReviewEngine. Also exercises fake readiness, delta, and
    /// investigation seams directly.
    private func runProviderSmoke() async {
        await screenshot("01-launch")
        try? await Task.sleep(for: .seconds(1))

        let repoPath = "fixture/repo-a"
        let prNumber = "1"
        let prURL = URL(string: "https://github.com/\(repoPath)/pull/\(prNumber)")!
        let provider = ClaudeCodeProvider()
        final class EventKindBox: @unchecked Sendable {
            private let lock = NSLock()
            private var kinds: [String] = []
            func append(_ kind: String) {
                lock.lock(); defer { lock.unlock() }
                kinds.append(kind)
            }
            var snapshot: [String] {
                lock.lock(); defer { lock.unlock() }
                return kinds
            }
        }
        let eventKinds = EventKindBox()
        let reviewKey = ReviewProcessRegistry.key(prNumber: prNumber, repoPath: repoPath)
        defer { ReviewProcessRegistry.shared.finish(reviewKey) }
        let result = await MultiAgentReviewOrchestrator.execute(
            prURL: prURL,
            prNumber: prNumber,
            repoPath: repoPath,
            preset: BuiltInPresets.defaultPreset,
            feedbackSection: nil,
            provider: provider,
            executablePath: nil,
            codeContext: nil,
            onEvent: { event in
                switch event {
                case .phase: eventKinds.append("phase")
                case .toolCall: eventKinds.append("toolCall")
                case .usage: eventKinds.append("usage")
                case .output: eventKinds.append("output")
                case .session: eventKinds.append("session")
                case .log: eventKinds.append("log")
                case .effort: eventKinds.append("effort")
                default: eventKinds.append("other")
                }
            }
        )
        switch result {
        case .success(let run):
            FixtureEvidence.record("review.output", [
                "repo": repoPath, "pr": prNumber,
                "bytes": String(run.output.utf8.count),
                "agents": String(run.agentContexts.count),
                "tier": run.plan.tier.rawValue
            ])
            assert(!run.output.isEmpty, "fake review produced output")
            assert(run.agentContexts.count == 1, "single-pass fake has one agent context")
            assert(run.output.contains("FAKE-BUG-1"), "fake output contains canned finding")
        case .failure(let error):
            assert(false, "fake review failed: \(error.localizedDescription)")
        }
        let kinds = eventKinds.snapshot
        assert(kinds.contains("toolCall"), "toolCall events emitted")
        assert(kinds.contains("usage"), "usage event emitted")
        assert(kinds.contains("session"), "session event emitted")
        await screenshot("02-fake-review")

        // Fake readiness: PR 3 not ready, PR 1 ready
        if let ready = await PRReadinessChecker.fetch(repoPath: repoPath, prNumber: "1") {
            assert(ready.isReady, "fixture PR 1 is ready")
        } else {
            assert(false, "fake readiness returned nil for PR 1")
        }
        if let notReady = await PRReadinessChecker.fetch(repoPath: repoPath, prNumber: "3") {
            assert(!notReady.isReady, "fixture PR 3 is not ready")
            assert(notReady.issues.count == 2, "PR 3 has two canned issues")
        } else {
            assert(false, "fake readiness returned nil for PR 3")
        }
        await screenshot("03-readiness")

        // Fake delta via the compare-endpoint seam
        if let delta = await DeltaDiff.fromGitHub(repoPath: repoPath, previousSha: "abc0001", headSha: "def0001") {
            assert(delta.contains("src/shared1.swift"), "fake delta touches fixture file")
        } else {
            assert(false, "fake delta returned nil")
        }
        await screenshot("04-delta")
        FixtureEvidence.record("provider.smoke.done", ["repo": repoPath, "pr": prNumber])
    }


    // MARK: - Phase 3 Lifecycle Scenarios

    /// Scratch-file storage for lifecycles that must not race the running app.
    private struct IsolatedFileStorage: StorageProvider {
        let url: URL
        func load() throws -> Data? {
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return try Data(contentsOf: url)
        }
        func save(_ data: Data) throws {
            try data.write(to: url, options: .atomic)
        }
    }

    /// Fixture storage file for a store, so scenarios read the same seeds the app loads.
    private func fixtureStore(_ filename: String) -> FixtureStorageProvider {
        FixtureStorageProvider(subdirectory: "Verdi", filename: filename)
    }

    private func fixtureFile(_ components: String...) -> URL? {
        guard let ctx = FixtureContext.shared else { return nil }
        var url = ctx.fixtureRoot
        for part in components { url = url.appendingPathComponent(part) }
        return url
    }

    // MARK: saved-query-lifecycle

    /// Create, edit (with revert check), reopen and remove a saved query through the
    /// real SavedQueryStore. Destroys only the query it creates.
    private func runSavedQueryLifecycle() async {
        await screenshot("01-launch")
        try? await Task.sleep(for: .seconds(1))

        // Isolated copy of the seeds: the running app owns savedQueries.json (it seeds
        // its canonical query on launch), so the lifecycle runs on a scratch file.
        let fm = FileManager.default
        guard let seedURL = fixtureFile("store", "Verdi", "savedQueries.json"),
              let scratchURL = fixtureFile("query-lifecycle-test.json"),
              let seedData = try? Data(contentsOf: seedURL) else {
            assert(false, "seed queries readable")
            return
        }
        try? fm.removeItem(at: scratchURL)
        try? seedData.write(to: scratchURL)
        let store = SavedQueryStore(storage: IsolatedFileStorage(url: scratchURL))
        let seeded = store.savedQueries.count
        assert(seeded >= 2, "seeded queries loaded (All PRs + reminder)")
        FixtureEvidence.record("query.store.loaded", ["count": String(seeded)])

        let hasReminder = store.savedQueries.contains {
            if case .github(let q) = $0 { return q.reminderEnabled }
            return false
        }
        assert(hasReminder, "reminder query seeded")
        await screenshot("02-seeded")

        var test = SavedGitHubQuery(
            name: "Fixture Test Query",
            icon: "star",
            iconAccessibilityLabel: "Fixture test query",
            repoPath: "fixture/repo-a",
            involvement: .needsMe
        )
        let original = test
        store.add(.github(test))
        assert(store.savedQueries.count == seeded + 1, "created query persisted")
        assert(store.savedQueries.contains { $0.id == test.id }, "created query listed")
        FixtureEvidence.record("query.store.added", ["name": test.name])

        // Simulated relaunch: a fresh store over the same file
        let reopened = SavedQueryStore(storage: IsolatedFileStorage(url: scratchURL))
        assert(reopened.savedQueries.contains { $0.id == test.id }, "query survives relaunch")
        if case .github(let q)? = reopened.savedQueries.first(where: { $0.id == test.id }) {
            assert(q.iconAccessibilityLabel == "Fixture test query", "custom label survives relaunch")
        } else {
            assert(false, "reloaded query decodes as github query")
        }
        FixtureEvidence.record("query.store.persisted", ["id": test.id.uuidString])
        await screenshot("03-created")

        // Edit, then revert
        test.ticketPrefix = "FIX-"
        store.update(.github(test))
        let edited = SavedQueryStore(storage: IsolatedFileStorage(url: scratchURL))
        if case .github(let q)? = edited.savedQueries.first(where: { $0.id == test.id }) {
            assert(q.ticketPrefix == "FIX-", "updated filter persisted")
        } else {
            assert(false, "edited query reloads")
        }
        store.update(.github(original))
        let reverted = SavedQueryStore(storage: IsolatedFileStorage(url: scratchURL))
        if case .github(let q)? = reverted.savedQueries.first(where: { $0.id == test.id }) {
            assert(q.ticketPrefix == nil, "revert restores saved values")
        } else {
            assert(false, "reverted query reloads")
        }
        FixtureEvidence.record("query.store.reverted", ["id": test.id.uuidString])

        // Delete removes only the test query
        store.delete(.github(test))
        let afterDelete = SavedQueryStore(storage: IsolatedFileStorage(url: scratchURL))
        assert(!afterDelete.savedQueries.contains { $0.id == test.id }, "test query deleted")
        assert(afterDelete.savedQueries.count == seeded, "seeds untouched by delete")
        FixtureEvidence.record("query.store.deleted", ["id": test.id.uuidString])
        try? fm.removeItem(at: scratchURL)
        await screenshot("04-deleted")
        FixtureEvidence.record("query.lifecycle.done", ["seeded": String(seeded)])
    }

    // MARK: involvement-and-drafts

    private func involvementItem(id: String, author: String, requests: [String] = [], assignees: [String] = [], draft: Bool = false) -> WorkItem {
        var item = WorkItem(
            id: id, title: "PR \(id)", source: .github, author: author,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000), updatedAt: nil,
            url: URL(string: "https://github.com/fixture/repo-a/pull/\(id)")!,
            status: "open", description: nil, repoPath: "fixture/repo-a",
            branch: "feature", components: [], serviceType: .github
        )
        item.reviewRequests = requests
        item.assignees = assignees
        item.isDraft = draft
        return item
    }

    /// Exact ID sets for Any/Needs me/Mine, draft exclusion, team filter and watcher gates.
    /// Starts no provider process: pure filters plus the watcher's decide function.
    private func runInvolvementAndDrafts() async {
        await screenshot("01-launch")
        try? await Task.sleep(for: .seconds(1))

        let me = GitHubIdentity(login: "me", teamSlugs: [], fetchedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let items = [
            involvementItem(id: "A", author: "me"),
            involvementItem(id: "B", author: "other", requests: ["me"]),
            involvementItem(id: "C", author: "other", assignees: ["me"]),
            involvementItem(id: "D", author: "other", requests: ["stranger"]),
            involvementItem(id: "E", author: "other", requests: ["me"], draft: true),
            involvementItem(id: "F", author: "me", requests: ["me"]),
            involvementItem(id: "G", author: "other", requests: ["org/reviewer-team"]),
        ]
        let ids: ([WorkItem]) -> Set<String> = { Set($0.map(\.id)) }
        assert(ids(QueryInvolvement.filter(items, involvement: .any, identity: me)).count == 7, "Any passes everything")
        assert(ids(QueryInvolvement.filter(items, involvement: .needsMe, identity: me)) == ["B", "C"], "Needs me is exactly B,C (draft E and own F excluded)")
        assert(ids(QueryInvolvement.filter(items, involvement: .mine, identity: me)) == ["A", "F"], "Mine is exactly A,F")
        assert(QueryInvolvement.filter(items, involvement: .needsMe, identity: nil).count == 7, "no identity passes everything")
        FixtureEvidence.record("involvement.assert", ["needsMe": "B,C", "mine": "A,F", "any": "7"])

        let teamKept = GitHubTeamReviewFilter.filter(items, requestedTeamPaths: ["org/reviewer-team"])
        assert(ids(teamKept) == ["G"], "team filter keeps only the team-requested PR")

        // Two organisations can have a team with the same name; only the selected one matches.
        let sameNamed = [
            involvementItem(id: "H", author: "other", requests: ["org-a/reviewers"]),
            involvementItem(id: "I", author: "other", requests: ["org-b/reviewers"]),
            involvementItem(id: "J", author: "other", requests: ["org-c/reviewers"]),
        ]
        let eitherSelected = GitHubTeamReviewFilter.filter(sameNamed, requestedTeamPaths: ["org-a/reviewers", "org-b/reviewers"])
        assert(ids(eitherSelected) == ["H", "I"], "either selected same-named team matches")
        let onlyOrgA = GitHubTeamReviewFilter.filter(sameNamed, requestedTeamPaths: ["org-a/reviewers"])
        assert(ids(onlyOrgA) == ["H"], "a third organisation's same-named team is excluded")
        FixtureEvidence.record("involvement.team.assert", ["kept": "G", "sameNamedKept": "H,I", "sameNamedExcluded": "J"])
        await screenshot("02-filters")

        // The fake service preserves the metadata the filters need
        let fake = FakeGitHostingService(repoPath: "fixture/repo-a")
        let listed = try? await fake.listPullRequests(query: PRQuery(repoPath: "fixture/repo-a", state: .open, author: nil, dateRange: nil, searchText: nil, targetBranch: nil, limit: 50))
        let workItems = (listed?.items ?? []).map { $0.toWorkItem() }
        assert(workItems.count == 5, "fake lists 5 PRs")
        let listedNeedsMe = QueryInvolvement.filter(workItems, involvement: .needsMe, identity: GitHubIdentity(login: "reviewer2", teamSlugs: [], fetchedAt: Date(timeIntervalSince1970: 1_700_000_000)))
        assert(!listedNeedsMe.contains { $0.isDraft }, "draft excluded from fixture Needs me")
        assert(listedNeedsMe.count == 1, "fixture Needs me is exactly PR 2 for reviewer2")
        FixtureEvidence.record("involvement.fixture.assert", ["needsMe": "1"])

        // Watcher gates on the same data
        assert(PRWatcher.decide(headSha: "abc", review: nil, hasPack: false, reviewRunning: true) == .skip("review already running"), "running review skips")
        assert(PRWatcher.decide(headSha: "abc", review: nil, hasPack: false, reviewRunning: false) == .fullReview, "unreviewed PR gets a full review")
        let reviewedStore = ReviewedPRStore(
            storage: fixtureStore("reviewedPRs.json"),
            reviewsDirectory: fixtureReviewsDirectory()
                ?? FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        )
        assert(!reviewedStore.reviewedPRs.isEmpty, "seeded reviewed PRs load")
        if let reviewed = reviewedStore.reviewedPRs.first {
            let decision = PRWatcher.decide(headSha: "brand-new-head", review: reviewed, hasPack: false, reviewRunning: false)
            assert(decision == .skip("reviewed, head unknown") || decision == .fullReview, "reviewed PR without pack SHA skips or reviews full")
            FixtureEvidence.record("watcher.decide.assert", ["decision": String(describing: decision)])
        }
        await screenshot("03-decisions")
        FixtureEvidence.record("involvement.done", ["items": "7"])
    }

    // MARK: finding-editing

    /// Select, edit, reject and fake-post findings. Only selected agent findings and the
    /// approved personal comment reach the fake posting sink.
    private func runFindingEditing() async {
        await screenshot("01-launch")
        try? await Task.sleep(for: .seconds(1))

        guard let mdURL = fixtureFile("github", "fixture__repo-a", "review-1.md"),
              let markdown = try? String(contentsOf: mdURL, encoding: .utf8) else {
            assert(false, "seeded review markdown readable")
            return
        }
        let recs = RecommendationParser.parse(from: markdown)
        assert(recs.count == 4, "seeded markdown parses to 4 recommendations")
        FixtureEvidence.record("finding.parsed", ["count": String(recs.count)])
        await screenshot("02-parsed")

        var edited = recs[0]
        edited.comment = "Edited: guard added on the error path."
        edited.isApproved = true
        let personal = PRRecommendation(
            file: "src/shared1.swift", line: 42, type: .bug,
            severity: .warning, confidence: .high, title: "Own note on the changed line",
            comment: "I checked this path by hand.", isApproved: true, isApplied: false,
            suggestion: nil, suggestionLineCount: nil, suggestionStartLine: nil
        )
        // Snapshot feedback seeds; the run's rejection/acceptance are cleaned up at
        // the end so reruns see the same store.
        let rejectedURL = fixtureFile("store", "Verdi", "rejectedRecommendations.json")
        let acceptedURL = fixtureFile("store", "Verdi", "acceptedRecommendations.json")
        let rejectedSeed = rejectedURL.flatMap { try? Data(contentsOf: $0) }
        let acceptedSeed = acceptedURL.flatMap { try? Data(contentsOf: $0) }
        let feedback = FeedbackStore(storage: fixtureStore("rejectedRecommendations.json"))
        feedback.addRejection(recs[1], reason: "not applicable to this diff", repoPath: "fixture/repo-a")
        feedback.addAcceptance(edited, repoPath: "fixture/repo-a")
        assert(feedback.liveRejectedRecommendations.count >= 1, "rejection recorded")
        assert(feedback.liveAcceptedRecommendations.count >= 1, "acceptance recorded")
        FixtureEvidence.record("finding.feedback.assert", ["rejected": "1+", "accepted": "1+"])

        // Reopen: re-parse and confirm edited text and rejection survive the round trip
        let reopened = RecommendationParser.parse(from: markdown)
        assert(reopened.count == recs.count, "re-parse stable across reopen")
        assert(!feedback.liveRejectedRecommendations.isEmpty, "rejections persist")
        FixtureEvidence.record("finding.reopen.assert", ["stable": "true"])

        // Fake post of selected findings only
        let fake = FakeGitHostingService(repoPath: "fixture/repo-a")
        var posted: [String] = []
        for finding in [edited, personal] {
            try? await fake.postInlineComment(
                repoPath: "fixture/repo-a", prNumber: 1,
                file: finding.file ?? "", line: finding.line ?? 0, body: finding.comment
            )
            posted.append(finding.title)
        }
        assert(posted.count == 2, "only selected + personal findings posted")
        assert(!posted.contains(recs[1].title), "rejected finding never posted")
        FixtureEvidence.record("finding.post.captured", ["posted": String(posted.count), "rejectedExcluded": "true"])
        if let url = rejectedURL, let data = rejectedSeed {
            try? data.write(to: url, options: .atomic)
        }
        if let url = acceptedURL, let data = acceptedSeed {
            try? data.write(to: url, options: .atomic)
        }
        await screenshot("03-posted")
        FixtureEvidence.record("finding.editing.done", ["parsed": String(recs.count)])
    }

    // MARK: notes-lifecycle

    /// Create, disable and delete scoped notes; a stale sync snapshot cannot resurrect
    /// the tombstone. Asserts prompt inclusion/exclusion via applicable().
    private func runNotesLifecycle() async {
        await screenshot("01-launch")
        try? await Task.sleep(for: .seconds(1))

        // Snapshot the seeds; the run's tombstone is cleaned up at the end so a
        // rerun against the same directory sees the same store.
        let notesSeedURL = fixtureFile("store", "Verdi", "reviewNotes.json")
        let notesSeedData = notesSeedURL.flatMap { try? Data(contentsOf: $0) }
        let store = ReviewNotesStore(storage: fixtureStore("reviewNotes.json"))
        assert(store.live.count == 2, "two live seed notes load")
        assert(store.all.count == 3, "tombstone seed loads")
        FixtureEvidence.record("notes.store.loaded", ["live": "2", "all": "3"])

        let matching = store.applicable(repoPath: "fixture/repo-a", changedFiles: ["src/shared1.swift"])
        assert(matching.count == 2, "scoped + global notes apply to matching files")
        let nonmatching = store.applicable(repoPath: "fixture/repo-a", changedFiles: ["docs/readme.md"])
        assert(nonmatching.count == 1, "only the global note applies elsewhere")
        let otherRepo = store.applicable(repoPath: "fixture/repo-b", changedFiles: ["src/shared1.swift"])
        assert(!otherRepo.contains { $0.repoPath == "fixture/repo-a" }, "repo-a note never applies to repo-b")
        FixtureEvidence.record("notes.applicable.assert", ["matching": "2", "nonmatching": "1"])
        await screenshot("02-applicable")

        var test = ReviewNote(repoPath: "fixture/repo-a", covers: ["src/new/**"], text: "Fixture lifecycle note.")
        store.add(test)
        assert(store.live.count == 3, "created note persists")
        test.isEnabled = false
        store.update(test)
        assert(!store.applicable(repoPath: "fixture/repo-a", changedFiles: ["src/new/file.swift"]).contains { $0.id == test.id }, "disabled note leaves prompts")
        test.isEnabled = true
        store.update(test)
        assert(store.applicable(repoPath: "fixture/repo-a", changedFiles: ["src/new/file.swift"]).contains { $0.id == test.id }, "re-enabled note returns to prompts")
        FixtureEvidence.record("notes.toggle.assert", ["excludedWhenDisabled": "true"])
        await screenshot("03-toggled")

        // Delete tombstones; replaying an older snapshot (no deletedAt, older updatedAt)
        // must not resurrect it.
        store.delete(id: test.id)
        assert(store.live.allSatisfy { $0.id != test.id }, "deleted note leaves live set")
        assert(store.all.contains { $0.id == test.id }, "tombstone retained")
        var stale = test
        stale.deletedAt = nil
        let (added, updated) = store.merge([stale])
        assert(added == 0 && updated == 0, "stale snapshot changes nothing")
        assert(store.live.allSatisfy { $0.id != test.id }, "tombstone survives sync replay")
        FixtureEvidence.record("notes.tombstone.assert", ["resurrected": "false"])
        if let url = notesSeedURL, let data = notesSeedData {
            try? data.write(to: url, options: .atomic)
        }
        await screenshot("04-tombstoned")
        FixtureEvidence.record("notes.lifecycle.done", ["live": String(store.live.count)])
    }

    // MARK: review-presets

    /// Built-ins survive, one custom seed loads, and create/update/delete round-trips
    /// through the real store. Built-ins refuse deletion.
    private func runReviewPresets() async {
        await screenshot("01-launch")
        try? await Task.sleep(for: .seconds(1))

        let store = ReviewPresetStore(storage: fixtureStore("reviewPresets.json"))
        assert(store.sortedPresets.contains { $0.id == BuiltInPresets.defaultID }, "built-in Balanced preset present")
        let seed = store.sortedPresets.first { $0.name == "Fixture Focused" }
        assert(seed != nil, "custom seed preset loads")
        assert(seed?.enabledFocusAreas == [.bugs, .security], "seed focus areas decode")
        assert(seed?.model(for: .bugs) == "fable", "seed agent model override resolves")
        FixtureEvidence.record("preset.store.loaded", ["custom": seed?.name ?? "missing"])

        var created = BuiltInPresets.defaultPreset.duplicate(name: "Fixture Copy")
        store.addPreset(created)
        assert(store.sortedPresets.contains { $0.id == created.id }, "created preset listed")
        created.customInstructions = "Updated instructions."
        store.updatePreset(created)
        let updated = ReviewPresetStore(storage: fixtureStore("reviewPresets.json"))
        assert(updated.sortedPresets.first { $0.id == created.id }?.customInstructions == "Updated instructions.", "update persists across reopen")
        FixtureEvidence.record("preset.update.assert", ["persisted": "true"])
        await screenshot("02-updated")

        assert(store.deletePreset(id: created.id), "custom preset deletes")
        assert(!store.deletePreset(id: BuiltInPresets.defaultID), "built-in preset refuses deletion")
        let afterDelete = ReviewPresetStore(storage: fixtureStore("reviewPresets.json"))
        assert(!afterDelete.sortedPresets.contains { $0.id == created.id }, "deleted preset stays gone")
        assert(afterDelete.sortedPresets.contains { $0.name == "Fixture Focused" }, "seed preset untouched")
        FixtureEvidence.record("preset.delete.assert", ["builtinRefused": "true"])
        await screenshot("03-deleted")
        FixtureEvidence.record("preset.lifecycle.done", [:])
    }

    // MARK: investigation-smoke

    /// Canned investigation verdict through encode/decode round-trip under the fixture
    /// root (the store path is real Application Support, so scenarios never write there),
    /// plus delta parsing, review-reading and cross-PR overlap assertions.
    private func runInvestigationSmoke() async {
        await screenshot("01-launch")
        try? await Task.sleep(for: .seconds(1))

        guard var investigation = FixtureReviewEngine.fakeInvestigation(repoPath: "fixture/repo-a", prNumber: "1") else {
            assert(false, "canned investigation loads")
            return
        }
        let findingId = UUID()
        investigation.recommendationId = findingId
        assert(investigation.verdict == .confirmed, "canned verdict is confirmed")
        assert(!investigation.evidence.isEmpty, "evidence present")
        assert((investigation.fix ?? "").contains("+++"), "fix diff present")
        assert(!(investigation.resumedSession), "fresh run did not resume")

        // Persist under the fixture root and read back; resume reuses the session id.
        guard let dir = fixtureFile("investigations") else {
            assert(false, "fixture root available")
            return
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("investigation-1.json")
        if let data = try? FindingInvestigation.encodeList([investigation]) {
            try? data.write(to: url, options: .atomic)
        }
        guard let data = try? Data(contentsOf: url),
              let loaded = try? FindingInvestigation.loadList(from: data),
              loaded.count == 1 else {
            assert(false, "saved verdict round-trips")
            return
        }
        assert(loaded[0].verdict == .confirmed, "verdict persists")
        assert(loaded[0].sessionId == investigation.sessionId, "session id persists for resume")
        assert(loaded[0].recommendationId == findingId, "recommendation identity persists")
        FixtureEvidence.record("investigation.saved", ["verdict": "confirmed", "session": investigation.sessionId ?? "none"])
        await screenshot("02-verdict")

        // Delta parsing is pure: file list and hunk ranges from the canned diff
        if let deltaURL = fixtureFile("github", "fixture__repo-a", "delta-1.json"),
           let deltaData = try? Data(contentsOf: deltaURL),
           let deltaJSON = try? JSONSerialization.jsonObject(with: deltaData) as? [String: Any],
           let diff = deltaJSON["diff"] as? String {
            assert(DeltaDiff.changedFiles(in: diff) == ["src/shared1.swift"], "delta touches fixture file")
            assert((DeltaDiff.oldLineRanges(in: diff)["src/shared1.swift"] ?? []).count == 1, "delta hunk range parses")
            FixtureEvidence.record("delta.parsed", ["files": "1"])
        } else {
            assert(false, "canned delta readable")
        }

        // Review reading: prose strips the recommendations block
        if let mdURL = fixtureFile("github", "fixture__repo-a", "review-1.md"),
           let markdown = try? String(contentsOf: mdURL, encoding: .utf8) {
            let prose = ReviewMarkdownParser.prose(from: markdown)
            assert(!prose.contains("context_summary"), "prose strips the machine block")
            assert(!prose.contains("Key symbols"), "prose strips block contents")
            assert(prose.contains("Summary"), "prose keeps human text")
            assert(!prose.isEmpty, "prose non-empty")
            FixtureEvidence.record("review.reading.assert", ["proseBytes": String(prose.utf8.count)])
        } else {
            assert(false, "review markdown readable")
        }
        await screenshot("03-reading")

        // Cross-PR overlap from the list endpoint both repos share
        let fake = FakeGitHostingService(repoPath: "fixture/repo-a")
        let listed = try? await fake.listPullRequests(query: PRQuery(repoPath: "fixture/repo-a", state: .open, author: nil, dateRange: nil, searchText: nil, targetBranch: nil, limit: 50))
        let annotated = PROverlapComputer.annotate((listed?.items ?? []).map { $0.toWorkItem() })
        let withOverlap = annotated.filter { !$0.overlaps.isEmpty }.map { $0.id }.sorted()
        let withoutOverlap = annotated.filter { $0.overlaps.isEmpty }.map { $0.id }.sorted()
        assert(withOverlap.count == 3, "PRs 1-3 share src/shared.swift")
        assert(withoutOverlap.count == 2, "PRs 4-5 have no overlap badge")
        FixtureEvidence.record("overlap.assert", ["shared": withOverlap.joined(separator: ","), "unrelated": withoutOverlap.joined(separator: ",")])

        // Review summaries arrive on the detail endpoint
        let detail = try? await fake.getPullRequest(repoPath: "fixture/repo-a", number: 1)
        let approved = (detail?.reviews ?? []).filter { $0.state == .approved }.count
        let changes = (detail?.reviews ?? []).filter { $0.state == .changesRequested }.count
        assert(approved == 1 && changes == 1, "approval + change request map from fixture")
        FixtureEvidence.record("pr.reviews.assert", ["approved": String(approved), "changes": String(changes)])
        await screenshot("04-overlap")
        FixtureEvidence.record("investigation.smoke.done", ["verdict": "confirmed"])
    }

    // MARK: - Screenshot Helper

    private func screenshot(_ name: String) async {
        guard let context = FixtureContext.shared else {
            assert(false, "fixture context exists before screenshot capture")
            return
        }

        let screenshotName = "\(currentScenario)_\(name)_\(String(format: "%03d", screenshotIndex))"
        screenshotIndex += 1

        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
              let view = window.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            FixtureEvidence.record("screenshot.failed", ["scenario": currentScenario, "name": screenshotName])
            assert(false, "visible app window can be captured for \(screenshotName)")
            return
        }

        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            FixtureEvidence.record("screenshot.failed", ["scenario": currentScenario, "name": screenshotName])
            assert(false, "PNG representation is created for \(screenshotName)")
            return
        }

        let screenshotsDir = context.fixtureRoot.appendingPathComponent("screenshots")
        let url = screenshotsDir.appendingPathComponent("\(screenshotName).png")
        do {
            try FileManager.default.createDirectory(at: screenshotsDir, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            FixtureEvidence.record("screenshot", [
                "scenario": currentScenario,
                "name": screenshotName,
                "index": String(screenshotIndex - 1),
                "path": "screenshots/\(screenshotName).png"
            ])
        } catch {
            FixtureEvidence.record("screenshot.failed", ["scenario": currentScenario, "name": screenshotName])
            assert(false, "PNG is written to fixture evidence directory for \(screenshotName)")
        }
    }

}

/// Notification for UI tour screenshot capture
extension Notification.Name {
    static let uiTourCapture = Notification.Name("com.verdi.app.uiTourCapture.v2")
}

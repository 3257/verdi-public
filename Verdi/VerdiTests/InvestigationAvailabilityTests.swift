import Testing
import Foundation
@testable import Verdi

private actor ReviewLoadCompletion {
    private(set) var isComplete = false

    func markComplete() { isComplete = true }
}

/// The two rules that decide what the investigation controls offer. Both the recommendation list
/// and the inline comments in the diff read them, so a change that only reaches one of the two
/// views is what these tests are here to catch.
@Suite("Investigation Availability Tests")
struct InvestigationAvailabilityTests {

    @Test("Repository revalidation overrides inherit independently, survive coding and migrate old records")
    func repositoryVerificationPreferences() throws {
        let name = "repository-verification-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let global = FindingVerificationSettings(model: "sonnet", effort: "medium")
        global.save(for: .claudeCode, defaults: defaults)
        var repo = ConfiguredRepository(displayName: "Fixture", owner: "fixture", repoName: "repo", reviewEffort: "high")
        #expect(FindingVerificationSettings.load(for: .claudeCode, repository: repo, defaults: defaults) == global)
        repo.verificationOverrides[PRReviewProviderType.claudeCode.rawValue] = .init(effort: "low")
        let effortOnly = FindingVerificationSettings.load(for: .claudeCode, repository: repo, defaults: defaults)
        #expect(effortOnly == FindingVerificationSettings(model: "sonnet", effort: "low"))
        repo.verificationOverrides[PRReviewProviderType.claudeCode.rawValue] = .init(model: "haiku")
        #expect(FindingVerificationSettings.load(for: .claudeCode, repository: repo, defaults: defaults)
            == FindingVerificationSettings(model: "haiku", effort: "medium"))
        repo.verificationOverrides[PRReviewProviderType.codex.rawValue] = .init(model: "", effort: "")
        #expect(FindingVerificationSettings.load(for: .codex, repository: repo, defaults: defaults)
            == FindingVerificationSettings(model: "", effort: ""))
        repo.verificationOverrides[PRReviewProviderType.claudeCode.rawValue] = .init(automaticallyRevalidate: true)
        let encoded = try JSONEncoder().encode(repo)
        let restored = try JSONDecoder().decode(ConfiguredRepository.self, from: encoded)
        #expect(restored.verificationOverrides == repo.verificationOverrides)
        #expect(restored.reviewEffort == "high")
        var legacy = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "verificationOverrides")
        let old = try JSONDecoder().decode(ConfiguredRepository.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(old.verificationOverrides.isEmpty)
        #expect(FindingVerificationSettings.load(for: .claudeCode, repository: old, defaults: defaults) == global)
        repo.verificationOverrides.removeValue(forKey: PRReviewProviderType.claudeCode.rawValue)
        #expect(FindingVerificationSettings.load(for: .claudeCode, repository: repo, defaults: defaults) == global)
        #expect(FindingVerificationSettings.load(for: .codex, repository: repo, defaults: defaults).model == "")
    }

    @Test("Automatic revalidation is opt-in and selects only medium/high confidence findings")
    func automaticRevalidationPolicy() throws {
        let name = "automatic-verification-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var repository = ConfiguredRepository(displayName: "Fixture", owner: "fixture", repoName: "repo")
        #expect(!FindingVerificationSettings.load(for: .claudeCode, repository: repository, defaults: defaults).automaticallyRevalidate)
        var global = FindingVerificationSettings(model: "opus", effort: "medium", automaticallyRevalidate: true)
        global.save(for: .claudeCode, defaults: defaults)
        #expect(FindingVerificationSettings.load(for: .claudeCode, repository: repository, defaults: defaults).automaticallyRevalidate)
        repository.verificationOverrides[PRReviewProviderType.claudeCode.rawValue] = .init(automaticallyRevalidate: false)
        #expect(!FindingVerificationSettings.load(for: .claudeCode, repository: repository, defaults: defaults).automaticallyRevalidate)
        repository.verificationOverrides[PRReviewProviderType.claudeCode.rawValue]?.automaticallyRevalidate = true
        #expect(FindingVerificationSettings.load(for: .claudeCode, repository: repository, defaults: defaults).automaticallyRevalidate)

        let candidates = [
            PRRecommendation(confidence: .high, title: "high", comment: "h"),
            PRRecommendation(confidence: .medium, title: "medium", comment: "m"),
            PRRecommendation(confidence: .low, title: "low", comment: "l"),
            PRRecommendation(confidence: .unknown, title: "unknown", comment: "u")
        ]
        #expect(FindingVerificationPolicy.automaticCandidates(in: candidates).map(\.title) == ["high", "medium"])
        global.automaticallyRevalidate = false
        global.save(for: .claudeCode, defaults: defaults)
        #expect(!FindingVerificationSettings.load(for: .claudeCode, defaults: defaults).automaticallyRevalidate)
    }

    @Test("Fresh and resumed verification pin Balanced models and medium effort")
    func predictableVerificationRequests() throws {
        let name = "verification-defaults-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        for provider in [PRReviewProviderType.claudeCode, .codex] {
            for operation in [ReviewProviderOperation.review, .resume(sessionId: "saved-session")] {
                let request = FindingVerificationPolicy.request(operation: operation,
                    prURL: URL(string: "https://github.com/fixture/repo/pull/1")!, prompt: "Verify",
                    settings: FindingVerificationSettings.load(for: provider, defaults: defaults),
                    agentContext: .init(scope: .project, loadMCP: false, restrictTools: true))
                #expect(request.model == (provider == .codex ? "gpt-6-sol" : "opus"))
                #expect(request.effort == "medium")
                let adapter: any CLIReviewProvider = provider == .codex ? CodexProvider() : ClaudeCodeProvider()
                let arguments = adapter.buildArguments(prURL: request.prURL, prompt: request.prompt,
                    model: request.model, effort: request.effort)
                #expect(arguments.contains("medium") || arguments.contains("model_reasoning_effort=\"medium\""))
            }
        }
        #expect(FindingVerificationPolicy.toolBudget(findingCount: 1, bundled: false) == 8)
        #expect(FindingVerificationPolicy.toolBudget(findingCount: 1, bundled: true) == 6)
        #expect(FindingVerificationPolicy.toolBudget(findingCount: 3, bundled: true) == 18)
        #expect(FindingVerificationPolicy.toolBudget(findingCount: 50, bundled: true) == 30)
    }

    @Test("Verification preferences persist separately and requests retain their starting snapshot")
    func verificationPreferences() throws {
        let name = "verification-preferences-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let chosen = FindingVerificationSettings(model: "sonnet", effort: "low")
        chosen.save(for: .claudeCode, defaults: defaults)
        #expect(FindingVerificationSettings.load(for: .claudeCode, defaults: defaults) == chosen)
        #expect(FindingVerificationSettings.load(for: .codex, defaults: defaults).model == "gpt-6-sol")
        let snapshot = FindingVerificationSettings.load(for: .claudeCode, defaults: defaults)
        FindingVerificationSettings(model: "haiku", effort: "high").save(for: .claudeCode, defaults: defaults)
        let request = FindingVerificationPolicy.request(operation: .resume(sessionId: "session"),
            prURL: URL(string: "https://github.com/fixture/repo/pull/1")!, prompt: "Verify",
            settings: snapshot, agentContext: .init(scope: .project, loadMCP: false, restrictTools: true))
        #expect(request.model == "sonnet")
        #expect(request.effort == "low")
        let inherited = FindingVerificationSettings(model: "", effort: "")
        inherited.save(for: .codex, defaults: defaults)
        #expect(FindingVerificationSettings.load(for: .codex, defaults: defaults) == inherited)
        let inheritedRequest = FindingVerificationPolicy.request(operation: .review, prURL: request.prURL,
            prompt: "Verify", settings: inherited, agentContext: request.agentContext)
        #expect(inheritedRequest.model == nil)
        #expect(inheritedRequest.effort == nil)
        let args = ClaudeCodeProvider().buildResumeArguments(sessionId: "session", prompt: request.prompt,
            model: request.model, effort: request.effort, agentContext: request.agentContext)
        #expect(args.contains("sonnet"))
        #expect(args.contains("low"))
    }

    @Test("Verification limits inline context while preserving complete code access", arguments: [false, true])
    func focusedVerificationContext(apiOnly: Bool) {
        var context = ReviewCodeContext(checkoutPath: apiOnly ? nil : URL(fileURLWithPath: "/tmp/checkout"),
            headSha: "saved-sha", mergeBaseSha: "saved-base", diff: "UNRELATED_FULL_DIFF",
            changedFiles: ["Relevant.swift", "Unrelated.swift", "Large.swift"],
            contextDirectory: URL(fileURLWithPath: "/tmp/context"))
        context.inlinedFiles = [
            .init(path: "Relevant.swift", contents: "COMPLETE_RELEVANT_FUNCTION"),
            .init(path: "Unrelated.swift", contents: "UNRELATED_CONTENT"),
            .init(path: "Large.swift", contents: String(repeating: "LARGE_CONTENT", count: 3000))
        ]
        if apiOnly { context.filesDirectory = URL(fileURLWithPath: "/tmp/context/files") }
        let prompt = PRReviewPromptBuilder.verificationContextSection(context, paths: ["Relevant.swift", "Large.swift"])
        #expect(prompt.contains("COMPLETE_RELEVANT_FUNCTION"))
        #expect(!prompt.contains("UNRELATED_CONTENT"))
        #expect(!prompt.contains("LARGE_CONTENT"))
        #expect(!prompt.contains("UNRELATED_FULL_DIFF"))
        #expect(prompt.contains("saved at /tmp/context/pr.diff"))
        #expect(prompt.contains("Unrelated.swift"))
        #expect(prompt.contains("Large.swift"))
        #expect(prompt.contains("saved-sha"))
        #expect(context.inlinedFiles.count == 3)
        #expect(PRReviewPromptBuilder.codeContextSection(context).contains("UNRELATED_FULL_DIFF"))
    }

    @Test("Verification budgets permit changed-code inspection for inline, disk and API context",
          arguments: ["inline", "disk", "api"], [false, true])
    func changedCodeRemainsReadable(location: String, resuming: Bool) {
        let finding = PRRecommendation(file: "Changed.swift", line: 10, type: .bug,
            severity: .critical, confidence: .high, title: "Synthetic claim", comment: "Verify behavior")
        var context = ReviewCodeContext(
            checkoutPath: location == "api" ? nil : URL(fileURLWithPath: "/tmp/pinned-checkout"),
            headSha: "saved-sha", mergeBaseSha: "saved-base",
            diff: location == "inline" ? "+synthetic\n" : String(repeating: "+synthetic\n", count: 10_000),
            changedFiles: ["Changed.swift"], contextDirectory: URL(fileURLWithPath: "/tmp/context"))
        context.omittedFiles = ["Changed.swift"]
        if location == "api" { context.filesDirectory = URL(fileURLWithPath: "/tmp/context/files") }
        let single = PRReviewPromptBuilder.buildInvestigationPrompt(finding: finding,
            pack: nil, codeContext: context, toolBudget: 8, resuming: resuming)
        let bundle = PRReviewPromptBuilder.buildBundleInvestigationPrompt(findings: [finding],
            pack: nil, codeContext: context, toolBudget: 6)
        let comment = ReviewConversationComment(id: "synthetic", author: "fixture", authorKind: .person,
            body: "Verify external claim", createdAt: Date(), url: nil)
        let external = PRReviewPromptBuilder.buildInvestigationPrompt(comment: comment,
            thread: ReviewConversationThread(id: "synthetic", kind: .inline,
                filePath: "Changed.swift", line: 10, comments: [comment]),
            pack: nil, codeContext: context, toolBudget: 8, resuming: resuming)
        for prompt in [single, bundle, external] {
            #expect(prompt.contains("Read the complete relevant changed functions"))
            #expect(prompt.contains("A changed-file list is not file contents"))
            #expect(prompt.contains("return needs_human for that claim"))
            #expect(prompt.contains("saved-sha"))
            #expect(!prompt.contains("already in this prompt; do not read them again"))
            #expect(!prompt.contains("Spend calls only"))
            #expect(!prompt.contains("mark those items \"confidence\""))
            #expect(!prompt.contains("Use Read/Grep only for code the PR did not touch"))
            #expect(prompt.contains("saved at /tmp/context/pr.diff"))
            #expect(prompt.contains("Do not produce or apply a fix"))
            #expect(prompt.contains(location == "api" ? "copies are under /tmp/context/files/" : "read them from the checkout"))
        }
        let reviewBudget = PRReviewPromptBuilder.workBudgetSection(10)
        #expect(reviewBudget.contains("changed files may need reading"))
        #expect(!reviewBudget.contains("already in this prompt"))
    }

    @Test("First tool work clears retry status but preserves model warnings and safe activity", arguments: [false, true])
    @MainActor
    func fallbackProgressStartsWorking(bundled: Bool) {
        let progress = InvestigationProgress()
        progress.isBundled = bundled
        progress.warning = "Native instruction scope"
        progress.recordModelFallback(from: "CLI default (gpt-6.1-sol)", to: "gpt-6-sol", providerName: "Codex CLI")
        #expect(progress.status == "Retrying with gpt-6-sol…")
        #expect(progress.entries.last?.kind == .status)
        let warning = progress.warning
        progress.recordToolCall(.init(name: "Bash", summary: "synthetic-shell-arguments"))
        #expect(progress.status == "Investigating…")
        #expect(progress.toolCalls == 1)
        #expect(progress.modelLabel == "Codex CLI · gpt-6-sol")
        #expect(progress.warning == warning)
        #expect(progress.entries.last?.text == "Bash")
        #expect(!progress.entries.contains { $0.text.contains("synthetic-shell-arguments") })
        progress.isRunning = false
        progress.status = "Verified"
        progress.recordToolCall(.init(name: "Bash", summary: "late-event"))
        #expect(progress.status == "Verified")
        #expect(progress.toolCalls == 1)
    }

    @Test("Run history retains independent results and rejects late running checkpoints")
    func verificationHistoryRetainsRuns() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "verification-history-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let result = Self.investigation(summary: "First verdict")
        let first = VerificationRunRecord(
            id: UUID(), reviewID: UUID(), repoPath: "owner/repo", prNumber: "1",
            reviewedSHA: "saved-sha", mergeBaseSHA: "saved-base", providerType: .claudeCode,
            findingIDs: [result.recommendationId], findingTitles: ["Private finding title"],
            isBundled: false, resumedSession: false, modelLabel: "configured-model", sessionID: "session-a",
            startedAt: date, finishedAt: date.addingTimeInterval(10), updatedAt: date.addingTimeInterval(10),
            outcome: .completed, toolCalls: 3, requestedToolBudget: 8,
            usage: ReviewUsage(costUSD: 0.4, inputTokens: 100, outputTokens: 20),
            activity: [.init(id: 0, kind: "tool", text: "Read file")], results: [result],
            warning: "Requested model unavailable; used a smaller model"
        )
        try await VerificationRunArchive.shared.save(first, in: directory, previousResults: [])
        var second = first
        second.id = UUID()
        second.updatedAt = date.addingTimeInterval(20)
        second.sessionID = "session-b"
        second.results[0].verdict = .refuted
        try await VerificationRunArchive.shared.save(second, in: directory, previousResults: [])
        var late = first
        late.outcome = .running
        late.updatedAt = date.addingTimeInterval(30)
        late.results = []
        try await VerificationRunArchive.shared.save(late, in: directory, previousResults: [])
        let restored = await VerificationRunArchive.shared.load(in: directory)
        #expect(restored.count == 2)
        #expect(restored.first(where: { $0.id == first.id })?.results.first?.verdict == .confirmed)
        #expect(restored.first(where: { $0.id == second.id })?.results.first?.verdict == .refuted)
        #expect(restored.first(where: { $0.id == first.id })?.outcome == .completed)
        #expect(restored.first(where: { $0.id == first.id })?.toolCalls == 3)
        #expect(restored.first(where: { $0.id == first.id })?.warning == first.warning)
        let summary = try JSONEncoder().encode(VerificationRunSummary(first))
        let text = String(decoding: summary, as: UTF8.self)
        #expect(!text.contains("Private finding title"))
        #expect(!text.contains("First verdict"))
        #expect(!text.contains("Read file"))
        #expect(text.contains("confirmed"))
        #expect(try JSONDecoder().decode(VerificationRunSummary.self, from: summary).warning == first.warning)
    }

    @Test("Verification challenges confidence and includes pinned context even on resume")
    func verificationPromptChecksCounterevidence() throws {
        for confidence in ["high", "medium"] {
            let data = Data("""
            {"id":"00000000-0000-0000-0000-000000000001","type":"bug","severity":"warning",
             "confidence":"\(confidence)","title":"Claim","comment":"Check this claim"}
            """.utf8)
            let finding = try JSONDecoder().decode(PRRecommendation.self, from: data)
            var context = ReviewCodeContext()
            context.headSha = "saved-commit"
            context.diff = "diff --git a/File.swift b/File.swift"
            context.checkoutPath = URL(fileURLWithPath: "/tmp/pinned-checkout")
            let prompt = PRReviewPromptBuilder.buildInvestigationPrompt(
                finding: finding, pack: nil, codeContext: context, toolBudget: 8, resuming: true
            )
            #expect(prompt.contains("saved-commit"))
            #expect(prompt.contains("counterevidence"))
            #expect(prompt.contains("existing tests"))
            #expect(prompt.contains("unresolved assumptions"))
            #expect(prompt.contains("Do not produce or apply a fix"))
            #expect(prompt.contains(confidence == "high" ? "actively trying to disprove" : "missing links"))
        }
    }

    @Test("Investigation context warnings survive storage and older records remain readable")
    func contextWarningSurvivesStorage() throws {
        var investigation = Self.investigation(summary: "Verified")
        let old = try FindingInvestigation.loadList(from: FindingInvestigation.encodeList([investigation]))
        #expect(old.first?.contextWarning == nil)
        investigation.contextWarning = "Uses repository and personal instructions"
        let saved = try FindingInvestigation.loadList(from: FindingInvestigation.encodeList([investigation]))
        #expect(saved.first?.contextWarning == investigation.contextWarning)
    }

    private static func agent(sessionId: String?) -> ReviewAgentContext {
        ReviewAgentContext(label: "Bugs & Logic", leadArea: nil, model: "", sessionId: sessionId, summary: "")
    }

    private static func pack(workingDirectory: String?, agents: [ReviewAgentContext]) -> ReviewContextPack {
        var pack = ReviewContextPack(
            prNumber: "1",
            repoPath: "owner/repo",
            prURL: URL(string: "https://github.com/owner/repo/pull/1")!,
            prTitle: "A pull request",
            changedFiles: [],
            agents: agents,
            createdAt: Date()
        )
        pack.workingDirectory = workingDirectory
        return pack
    }

    private static func investigation(summary: String) -> FindingInvestigation {
        FindingInvestigation(
            recommendationId: UUID(),
            verdict: .confirmed,
            summary: summary,
            evidence: "",
            model: "",
            resumedSession: false,
            createdAt: Date()
        )
    }

    // MARK: - Resuming the reviewer

    @Test("Resume needs both the checkout and a recorded session")
    func resumeNeedsDirectoryAndSession() {
        let pack = Self.pack(workingDirectory: "/tmp/checkout", agents: [Self.agent(sessionId: "abc")])
        #expect(pack.canResumeReviewer)
    }

    @Test("Resume is unavailable without the directory the agents ran in")
    func resumeNeedsWorkingDirectory() {
        let pack = Self.pack(workingDirectory: nil, agents: [Self.agent(sessionId: "abc")])
        #expect(pack.canResumeReviewer == false)
    }

    @Test("Resume is unavailable when no agent recorded a session")
    func resumeNeedsASession() {
        let pack = Self.pack(workingDirectory: "/tmp/checkout", agents: [Self.agent(sessionId: nil)])
        #expect(pack.canResumeReviewer == false)
    }

    @Test("One resumable agent among several is enough")
    func oneResumableAgentIsEnough() {
        let agents = [Self.agent(sessionId: nil), Self.agent(sessionId: "abc"), Self.agent(sessionId: nil)]
        #expect(Self.pack(workingDirectory: "/tmp/checkout", agents: agents).canResumeReviewer)
    }

    @Test("A review that ran no agents cannot be resumed")
    func noAgentsCannotResume() {
        #expect(Self.pack(workingDirectory: "/tmp/checkout", agents: []).canResumeReviewer == false)
    }

    // MARK: - Which verdict a finding shows

    @Test("A live run wins over the verdict stored on disk")
    func liveResultWins() {
        let id = UUID()
        let live = Self.investigation(summary: "fresh")
        let saved = Self.investigation(summary: "stored")
        let shown = FindingInvestigation.current(for: id, live: [id: live], saved: [id: saved])
        #expect(shown?.summary == "fresh")
    }

    @Test("The stored verdict shows when nothing has run this session")
    func savedResultIsUsed() {
        let id = UUID()
        let saved = Self.investigation(summary: "stored")
        let shown = FindingInvestigation.current(for: id, live: [:], saved: [id: saved])
        #expect(shown?.summary == "stored")
    }

    @Test("A finding with no verdict either way shows none")
    func noResultAtAll() {
        #expect(FindingInvestigation.current(for: UUID(), live: [:], saved: [:]) == nil)
    }

    @Test("Another finding's verdict is never shown")
    func verdictsDoNotLeakBetweenFindings() {
        let mine = UUID()
        let other = UUID()
        let shown = FindingInvestigation.current(
            for: mine,
            live: [other: Self.investigation(summary: "not mine")],
            saved: [other: Self.investigation(summary: "also not mine")]
        )
        #expect(shown == nil)
    }

    @Test("Review screen snapshot loads saved markdown and companion data")
    func reviewScreenSnapshotLoadsSavedData() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let reviewURL = directory.appendingPathComponent("review.md")
        let markdown = """
        Saved review content

        ## Previous findings
        - **Addressed** — Old issue (`Sources/Client.swift:42`) — Fixed in the new commit
        Reading additional input from stdin...
        Reading additional input from stdin...
        """
        try markdown.write(to: reviewURL, atomically: true, encoding: .utf8)

        let contextPack = Self.pack(workingDirectory: "/tmp/checkout", agents: [Self.agent(sessionId: "abc")])
        try contextPack.encoded().write(to: ReviewContextPack.url(forReviewFile: reviewURL))

        let investigation = Self.investigation(summary: "saved investigation")
        let investigationData = try FindingInvestigation.encodeList([investigation])
        try investigationData.write(to: FindingInvestigation.url(forReviewFile: reviewURL))

        let snapshot = await ReviewScreenDataLoader.shared.load(reviewFileURL: reviewURL)
        #expect(snapshot.markdown == ReviewProviderOutputText.persistedReviewContent(markdown))
        #expect(snapshot.resolvedFindings.count == 1)
        #expect(snapshot.resolvedFindings.first?.title == "Old issue")
        #expect(snapshot.resolvedFindings.first?.file == "Sources/Client.swift")
        #expect(snapshot.contextPack?.prNumber == contextPack.prNumber)
        #expect(snapshot.contextPack?.workingDirectory == contextPack.workingDirectory)
        #expect(snapshot.investigations[investigation.recommendationId]?.summary == investigation.summary)
    }

    @MainActor
    @Test("Opening a large saved review keeps the main actor responsive under 100 ms")
    func largeReviewLoadKeepsMainActorResponsive() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let reviewURL = directory.appendingPathComponent("large-review.md")
        let previousFindings = (1...50_000).map {
            "- **Addressed** — Finding \($0) (`Sources/Client.swift:\($0)`) — fixed"
        }.joined(separator: "\n")
        try ("## Previous findings\n" + previousFindings)
            .write(to: reviewURL, atomically: true, encoding: .utf8)

        let completion = ReviewLoadCompletion()
        let loadTask = Task { @MainActor in
            let snapshot = await ReviewScreenDataLoader.shared.load(reviewFileURL: reviewURL)
            await completion.markComplete()
            return snapshot
        }
        // Let the load reach its first actor hop before scheduling the main-actor heartbeat.
        await Task.yield()

        let clock = ContinuousClock()
        let heartbeatStarted = clock.now
        let heartbeat = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(10))
            return clock.now
        }
        let heartbeatAt = await heartbeat.value
        let heartbeatDelay = heartbeatStarted.duration(to: heartbeatAt)
        #expect(heartbeatDelay < .milliseconds(100))
        #expect(await completion.isComplete == false)

        let snapshot = await loadTask.value
        #expect(snapshot.resolvedFindings.count == 50_000)
    }
}

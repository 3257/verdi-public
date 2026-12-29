import SwiftUI
import AppKit
import os
import SessionReplayKit

// MARK: - Headless PR Review Helper

/// Executes PR review using the selected provider and saves the output
final class HeadlessPRReview {

    /// Head and base refs of a PR, straight from `gh pr view`
    struct PRHead: Decodable, Sendable {
        let headRefOid: String
        let headRefName: String
        let baseRefName: String
        let title: String?
        let url: String?
        let additions: Int?
        let deletions: Int?
        /// CI checks when the review started; staged in pr.json because agents run no gh
        var statusCheckRollup: [PRReadinessChecker.ViewPayload.Check]?
    }

    struct MetadataSource: Sendable {
        var head: @Sendable (String, String) async -> PRHead?
        var readiness: @Sendable (String, String, String?) async -> PRReadinessReport?

        static let live = MetadataSource(
            head: { await fetchPRHead(prNumber: $0, repoPath: $1) },
            readiness: { await PRReadinessChecker.fetch(repoPath: $0, prNumber: $1, ignoringThreadsBy: $2) }
        )
    }

    /// Fetch the PR head/base refs using gh CLI; nil when gh is missing or the call fails
    private static func fetchPRHead(prNumber: String, repoPath: String) async -> PRHead? {
        guard let ghPath = ExecutableFinder.find("gh") else {
            return nil
        }

        let process = Process()
        process.executableURL = ghPath
        process.arguments = [
            "pr", "view", prNumber,
            "--repo", repoPath,
            "--json", "headRefOid,headRefName,baseRefName,title,url,additions,deletions,statusCheckRollup"
        ]
        ExecutableFinder.configureGitHubEnvironment(for: process, repoPath: repoPath)

        do {
            let output = try await AsyncProcessRunner.shared.run(process)
            guard output.status == 0 else { return nil }
            var head = try JSONDecoder().decode(PRHead.self, from: output.stdout)
            if let rollup = head.statusCheckRollup {
                head.statusCheckRollup = await PRReadinessChecker.annotatingRequired(rollup, repoPath: repoPath, prNumber: prNumber)
            }
            return head
        } catch {
            // Metadata is optional; the review still runs through the API
            return nil
        }
    }

    // MARK: - Staging folder sweep

    /// Age past which a leftover per-review staging folder is considered abandoned. The
    /// staging folder holds private file copies, so anything older than a week is swept at
    /// launch before reviews can stage fresh folders.
    static let stagingFolderMaxAge: TimeInterval = 7 * Constants.secondsPerDay

    /// Name of the per-review staging folder inside the system temp directory
    static let stagingFolderName = "VerdiReview"

    /// Root directory that per-review staging folders live under
    static var stagingRootDirectory: URL {
        FileManager.default.temporaryDirectory.appending(path: Self.stagingFolderName)
    }

    /// Remove staging folders older than `maxAge`. A crashed or force-quit review leaves its
    /// staging folder behind (only the happy path removes it), so the app sweeps these at
    /// launch. Returns the number of folders removed.
    @discardableResult
    static func sweepStaleStagingFolders(
        fileManager: FileManager = .default,
        root: URL? = nil,
        olderThan maxAge: TimeInterval = stagingFolderMaxAge
    ) -> Int {
        let base = root ?? stagingRootDirectory
        guard let contents = try? fileManager.contentsOfDirectory(
            at: base,
            includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        let cutoff = Date().addingTimeInterval(-maxAge)
        var removed = 0
        for url in contents {
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDirectory else { continue }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            guard modified < cutoff else { continue }
            if (try? fileManager.removeItem(at: url)) != nil {
                removed += 1
            }
        }
        return removed
    }

    /// Whether the record's directory still holds the reviewed commit. A pooled worktree slot
    /// is reused for other PRs, so an existing directory alone proves nothing. A per-review
    /// staging folder holds no checkout and belongs to this review only.
    static func checkoutMatches(_ record: InterruptedReviewRecord,
                                stagingRoot: URL = stagingRootDirectory) async -> Bool {
        let directory = record.workingDirectory
        guard FileManager.default.fileExists(atPath: directory.path) else { return false }
        let stagingPath = stagingRoot.resolvingSymlinksInPath().path + "/"
        if directory.resolvingSymlinksInPath().path.hasPrefix(stagingPath) { return true }
        guard let headSha = record.headSha, !headSha.isEmpty,
              let git = ExecutableFinder.find("git") else { return false }
        let process = Process()
        process.executableURL = git
        process.arguments = ["rev-parse", "HEAD"]
        process.currentDirectoryURL = directory
        ExecutableFinder.configureEnvironment(for: process)
        guard let output = try? await AsyncProcessRunner.shared.run(process), output.status == 0 else { return false }
        let checkedOut = (String(bytes: output.stdout, encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return checkedOut.caseInsensitiveCompare(headSha) == .orderedSame
    }

    /// Resume a Claude Code session saved while a review was running. The original checkout is
    /// reused so Claude can recover its transcript and continue from the same files. The caller
    /// verifies the checkout first with `checkoutMatches`. Returns false when nothing started.
    @MainActor
    @discardableResult
    static func resumeInterruptedReview(_ record: InterruptedReviewRecord, store: ReviewedPRStore) -> Bool {
        guard record.providerType == .claudeCode, !record.isMultiAgent,
              FileManager.default.fileExists(atPath: record.workingDirectory.path),
              !ReviewProcessRegistry.shared.isRunning(prNumber: record.prNumber, repoPath: record.repoPath)
        else { return false }
        let provider = PRReviewProviderManager.shared.provider(forRepoPath: record.repoPath)
        guard provider.type == .claudeCode, let executablePath = provider.cliExecutablePath else { return false }
        let reviewKey = ReviewProcessRegistry.key(prNumber: record.prNumber, repoPath: record.repoPath)
        ReviewProcessRegistry.shared.finish(reviewKey)
        store.startReview(prNumber: record.prNumber, prTitle: record.prTitle, prURL: record.prURL,
                          repoPath: record.repoPath, author: record.author, configuredEffort: "Resumed")
        let prompt = "Continue the interrupted review of PR #\(record.prNumber) in \(record.repoPath). Your previous review context is in this session. Finish the review and return the complete review in the same structured findings format requested earlier. Do not fetch the PR again."
        let request = ReviewProviderRequest(
            operation: .resume(sessionId: record.sessionId), prURL: record.prURL, prompt: prompt,
            model: nil, effort: nil, agentContext: ReviewAgentContextSettings.configuration()
        )
        return ReviewSessionTasks.shared.start(key: reviewKey) {
            let delivery = ReviewEventDelivery()
            defer { delivery.finish() }
            async let delivered: Void = delivery.consume { event in
                store.applyProgress(prNumber: record.prNumber, repoPath: record.repoPath, event: event)
            }
            let outcome = await ReviewProviderFunctionality.run(
                provider: provider, request: request, executablePath: executablePath,
                workingDirectory: record.workingDirectory, repoPath: record.repoPath, reviewKey: reviewKey,
                onOutput: { text in
                    delivery.send(.output(text))
                },
                onToolCall: { call in
                    delivery.send(.toolCall(nil, call))
                },
                onUsage: { usage in
                    delivery.send(.usage(nil, usage))
                },
                onSession: { sessionId in
                    var updated = record
                    // The provider normally keeps the same id; retaining a rotated id is safe too.
                    if sessionId != record.sessionId {
                        InterruptedReviewStore.remove(record.id)
                        updated = InterruptedReviewRecord(sessionId: sessionId, prNumber: record.prNumber,
                            prTitle: record.prTitle, author: record.author, repoPath: record.repoPath,
                            prURL: record.prURL, providerType: record.providerType,
                            workingDirectory: record.workingDirectory, headSha: record.headSha, createdAt: Date(),
                            baseBranch: record.baseBranch, mergeBaseSha: record.mergeBaseSha,
                            agentCount: record.agentCount)
                    }
                    InterruptedReviewStore.save(updated)
                }
            )
            delivery.finish()
            await delivered
            // The caller confirmed the directory still holds the reviewed commit
            var resolvedText: String?
            if case .success(let output) = outcome {
                let scheme = await MainActor.run { SeveritySchemeSettings.scheme(forRepoPath: record.repoPath) }
                resolvedText = FindingLineResolver.resolveBlock(
                    in: output.text, scheme: scheme,
                    fileText: FindingLineResolver.fileTextSource(roots: [record.workingDirectory])
                ).output
            }
            let checkedText = resolvedText
            ReviewProcessRegistry.shared.finish(reviewKey)
            // A stopped or failed resume is not offered again at the next launch
            await ReviewSessionTasks.shared.start(key: "cleanup-\(reviewKey)") {
                InterruptedReviewStore.removeAll(prNumber: record.prNumber, repoPath: record.repoPath)
            }
            await MainActor.run {
                switch outcome {
                case .failure(let error):
                    store.failReview(prNumber: record.prNumber, repoPath: record.repoPath,
                                     error: error.localizedDescription, wasStopped: Task.isCancelled)
                case .success(let output):
                    let filename = store.generateReviewFilename(prNumber: record.prNumber, repoPath: record.repoPath)
                    let outputURL = store.reviewsDirectory.appending(path: filename)
                    let cleanOutput = LogRedactor.maskSecrets(checkedText ?? output.text)
                    do {
                        try cleanOutput.write(to: outputURL, atomically: true, encoding: .utf8)
                    } catch {
                        store.failReview(prNumber: record.prNumber, repoPath: record.repoPath,
                                         error: "Failed to save resumed review: \(error.localizedDescription)")
                        return
                    }
                    let pack = resumedReviewPack(for: record, sessionId: output.sessionId ?? record.sessionId)
                    if let data = try? pack.encoded() {
                        try? data.write(to: ReviewContextPack.url(forReviewFile: outputURL), options: .atomic)
                    }
                    let reviewed = ReviewedPR(prNumber: record.prNumber, prTitle: record.prTitle, prURL: record.prURL,
                        repoPath: record.repoPath, author: record.author, reviewedAt: Date(), reviewFilePath: filename,
                        commitSha: record.headSha)
                    store.completeReview(prNumber: record.prNumber, repoPath: record.repoPath)
                    store.add(reviewed)
                }
            }
        }
    }

    /// Context pack for a resumed interrupted review. It keeps the reviewed comparison, so
    /// Investigate and Continue in Terminal work on the result.
    static func resumedReviewPack(for record: InterruptedReviewRecord, sessionId: String) -> ReviewContextPack {
        let agent = ReviewAgentContext(label: "Resumed review", leadArea: nil, model: "",
                                       sessionId: sessionId, summary: "")
        return ReviewContextPack(prNumber: record.prNumber, repoPath: record.repoPath,
            prURL: record.prURL, prTitle: record.prTitle, providerType: .claudeCode,
            headSha: record.headSha, baseBranch: record.baseBranch, mergeBaseSha: record.mergeBaseSha,
            changedFiles: [], tier: ReviewTier.quick.rawValue, planSummary: "Resumed interrupted review",
            agents: [agent], createdAt: Date(), workingDirectory: record.workingDirectory.path)
    }

    // MARK: - Investigate a finding

    /// Whether the investigation runs in the directory the saved session ran in. Compare
    /// paths, not URLs: `URL(fileURLWithPath:)` adds a trailing slash for an existing
    /// directory, and the lease path has none, so URL equality never matches.
    static func resumesInPlace(savedDirectory: URL?, workingDirectory: URL?) -> Bool {
        guard let savedDirectory, let workingDirectory else { return false }
        return ReviewWorktreePool.samePath(savedDirectory.path, workingDirectory)
    }

    /// Run one focused agent on a single finding. Uses the saved context pack; with `resume`
    /// the original review agent's session is continued instead (full memory, higher cost).
    @MainActor
    static func investigateSelected(findings: [PRRecommendation], review: ReviewedPR, store: ReviewedPRStore) {
        let unique = findings.reduce(into: [PRRecommendation]()) { result, finding in
            if !result.contains(where: { $0.id == finding.id }) { result.append(finding) }
        }
        guard let first = unique.first else { return }
        investigate(finding: first, review: review, store: store, resume: false,
                    selectedFindings: unique)
    }

    @MainActor
    static func investigate(
        finding: PRRecommendation,
        review: ReviewedPR,
        store: ReviewedPRStore,
        resume: Bool,
        externalComment: ReviewConversationComment? = nil,
        externalThread: ReviewConversationThread? = nil,
        selectedFindings: [PRRecommendation]? = nil
    ) {
        let center = InvestigationCenter.shared
        let investigationID = externalComment.map { FindingInvestigation.identity(forExternalCommentID: $0.id) } ?? finding.id
        let findings = selectedFindings ?? [finding]
        let investigationIDs = externalComment == nil ? findings.map(\.id) : [investigationID]
        guard !investigationIDs.contains(where: { center.isRunning($0) }) else { return }
#if FIXTURE_RUNTIME
        // Fixture binary only (compiled out of production): canned verdict saved
        // through the real store; no agent runs.
        if fixtureContext?.isActive == true,
           let fake = FixtureReviewEngine.fakeInvestigation(repoPath: review.repoPath, prNumber: review.prNumber) {
            let progress = InvestigationProgress()
            progress.isBundled = selectedFindings != nil
            progress.findingTitles = findings.map(\.title)
            progress.findingIDs = investigationIDs
            progress.processRecommendationID = investigationID
            if selectedFindings != nil { center.bundleProgressByReview[review.id] = progress }
            progress.status = "Investigating synthetic findings…"
            let saved = investigationIDs.enumerated().map { index, id in
                var result = fake
                result.recommendationId = id
                result.externalCommentId = externalComment?.id
                if index > 0 { result.usage = nil }
                center.progress[id] = progress
                center.bundleLeaders[id] = investigationID
                return result
            }
            let number = InvestigationCenter.processNumber(prNumber: review.prNumber, recommendationId: investigationID)
            let key = ReviewProcessRegistry.key(prNumber: number, repoPath: review.repoPath)
            ReviewSessionTasks.shared.start(key: key) { @MainActor in
                do {
                    // Bounded fixture activity exercises the real running-control transition,
                    // shared progress sheet and cancellation, without calling a provider.
                    for index in 0..<20 {
                        try await Task.sleep(for: .milliseconds(250))
                        progress.toolCalls = index + 1
                        progress.appendActivity("Read synthetic file \(index + 1)", kind: .toolCall("Read"))
                    }
                    try Task.checkCancellation()
                    for result in saved { center.results[result.recommendationId] = result }
                    progress.savedResults = saved
                    progress.usage = fake.usage
                    progress.status = "Fixture investigation complete"
                    try await store.saveInvestigations(saved, for: review)
                } catch is CancellationError {
                    progress.wasStopped = true
                    progress.status = "Stopped"
                } catch {
                    progress.historySaveError = "Could not save verification results."
                }
                progress.isRunning = false
                progress.finishedAt = Date()
                for id in investigationIDs { center.bundleLeaders[id] = nil }
                persistVerificationRun(progress, review: review, store: store)
            }
            persistVerificationRun(progress, review: review, store: store)
            return
        }
#endif
        let progress = InvestigationProgress()
        progress.isBundled = selectedFindings != nil
        progress.processRecommendationID = investigationID
        progress.findingTitles = findings.map(\.title)
        progress.findingIDs = investigationIDs
        progress.requestedToolBudget = FindingVerificationPolicy.toolBudget(findingCount: findings.count, bundled: selectedFindings != nil)
        progress.reviewedSHA = review.commitSha
        if selectedFindings != nil { center.bundleProgressByReview[review.id] = progress }
        for id in investigationIDs {
            center.progress[id] = progress
            center.bundleLeaders[id] = investigationID
        }

        let provider = PRReviewProviderManager.shared.provider(forRepoPath: review.repoPath)
        progress.providerType = provider.type
        let executablePath = provider.cliExecutablePath
        guard provider.transport == .api || executablePath != nil else {
            progress.error = "\(provider.name) not found. Install it or add to PATH."
            progress.isRunning = false
            progress.finishedAt = Date()
            for id in investigationIDs { center.bundleLeaders[id] = nil }
            persistVerificationRun(progress, review: review, store: store)
            return
        }
        let prNumber = review.prNumber, repoPath = review.repoPath, prURL = review.prURL, prTitle = review.prTitle
        let pack = store.contextPack(for: review)
        guard let reviewedSha = review.commitSha ?? pack?.headSha,
              let reviewedBase = pack?.mergeBaseSha, !reviewedSha.isEmpty, !reviewedBase.isEmpty else {
            progress.error = "This review has no saved commit comparison. Run a new review before investigating it."
            progress.isRunning = false
            progress.finishedAt = Date()
            for id in investigationIDs { center.bundleLeaders[id] = nil }
            persistVerificationRun(progress, review: review, store: store)
            return
        }
        let configuredRepository = ConfigurationStore.shared.repository(forPath: repoPath)
        progress.reviewedSHA = reviewedSha
        progress.mergeBaseSHA = reviewedBase
        let resolvedContext = provider.resolvedAgentContext(
            ReviewAgentContextSettings.configuration(for: configuredRepository?.reviewGuidance)
        )
        progress.warning = resolvedContext.warning
        let useLocalWorktrees = ReviewWorktreeSettings.useWorktrees
        let registryNumber = InvestigationCenter.processNumber(prNumber: prNumber, recommendationId: investigationID)
        let reviewKey = ReviewProcessRegistry.key(prNumber: registryNumber, repoPath: repoPath)

        // Resume only when the session and the directory it ran in are both still around
        let resumeCandidate: (agent: ReviewAgentContext, directory: URL)? = {
            guard resume, pack?.canResumeReviewer(with: provider.type) == true,
                  let dir = pack?.workingDirectory, FileManager.default.fileExists(atPath: dir) else { return nil }
            let agent: ReviewAgentContext?
            if externalComment != nil {
                guard let saved = store.investigations(for: review)[investigationID],
                      let sessionId = saved.sessionId else { return nil }
                agent = ReviewAgentContext(label: "External comment investigation", leadArea: nil,
                                           model: saved.model, sessionId: sessionId, summary: saved.summary)
            } else {
                agent = InvestigationCenter.resumableAgent(for: finding, in: pack)
            }
            guard let agent, agent.sessionId != nil else { return nil }
            return (agent, URL(fileURLWithPath: dir))
        }()
        let verificationSettings = FindingVerificationSettings.load(for: provider.type, repository: configuredRepository)
        let freshModel = verificationSettings.model
        progress.modelLabel = "\(provider.name) · \(freshModel.isEmpty ? "CLI default" : freshModel)"
        progress.status = "Preparing reviewed commit…"
        progress.appendActivity(progress.status, kind: .phase)
        persistVerificationRun(progress, review: review, store: store)

        ReviewSessionTasks.shared.start(key: reviewKey) {
            // Clone discovery can walk configured search roots and read many .git/config files;
            // resolve it only when worktrees are enabled and keep that filesystem work off MainActor.
            let localClone = useLocalWorktrees
                ? configuredRepository.flatMap { LocalCloneLocator.resolve(for: $0) }
                : nil
            let delivery = ReviewEventDelivery()
            defer { delivery.finish() }
            async let delivered: Void = delivery.consume { event in
                    switch event {
                    case .log(let line):
                        progress.status = line
                        progress.appendActivity(line)
                    case .toolCall(_, let call):
                        progress.recordToolCall(call)
                    case .usage(_, let usage): progress.usage = usage
                    default: break
                    }
                    if progress.isRunning { persistVerificationRun(progress, review: review, store: store) }
            }
            let onEvent: @Sendable (ReviewProgressEvent) -> Void = { delivery.send($0) }

            // Acquire a lease even for resumes: the old directory may have been reused.
            // Both checkout and diff must refer to the saved review, never today's PR head.
            let head = PRHead(headRefOid: reviewedSha, headRefName: "reviewed-\(reviewedSha.prefix(7))",
                              baseRefName: pack?.baseBranch ?? "", title: prTitle, url: prURL.absoluteString,
                              additions: nil, deletions: nil)
            var prepared = await ReviewContextPreparation.prepare(
                prNumber: prNumber, repoPath: repoPath, prURL: prURL, prTitle: prTitle,
                head: head, localClone: localClone, pinnedMergeBase: reviewedBase,
                preferredPath: resumeCandidate?.directory, onEvent: onEvent
            )
            guard prepared.context != nil else {
                ReviewProcessRegistry.shared.finish(reviewKey)
                await MainActor.run {
                    for id in investigationIDs { center.bundleLeaders[id] = nil }
                    progress.error = "Could not load the saved review commit. Try again after checking repository access."
                    progress.isRunning = false
                    progress.finishedAt = Date()
                    progress.appendActivity("Could not load the saved review commit", kind: .failure)
                    persistVerificationRun(progress, review: review, store: store)
                }
                return
            }
            if ReviewProcessRegistry.shared.isCancelled(reviewKey) {
                if let lease = prepared.lease, let localClone {
                    await ReviewWorktreePool.shared.release(lease, clonePath: localClone.path.path)
                }
                if let dir = prepared.tempDirectory { try? FileManager.default.removeItem(at: dir) }
                ReviewProcessRegistry.shared.finish(reviewKey)
                await MainActor.run {
                    progress.status = "Stopped"
                    progress.wasStopped = true
                    progress.isRunning = false
                    progress.finishedAt = Date()
                    progress.appendActivity("Stopped")
                    persistVerificationRun(progress, review: review, store: store)
                    for id in investigationIDs { center.bundleLeaders[id] = nil }
                }
                return
            }
            if let snapshot = await ReviewGuidanceLoader.load(configuredRepository?.reviewGuidance, context: prepared.context, repoPath: repoPath) {
                prepared.context?.guidance = snapshot
            }
            let workingDirectory = prepared.context?.workingDirectory
            let resumeAgent = Self.resumesInPlace(savedDirectory: resumeCandidate?.directory,
                                                  workingDirectory: workingDirectory) ? resumeCandidate?.agent : nil
            let resuming = resumeAgent != nil
            if resume, !resuming {
                onEvent(.log(resumeCandidate == nil
                    ? "The reviewer's saved session is not available; using a fresh session"
                    : "The reviewer's worktree slot is busy or gone; using a fresh session"))
            }
            await MainActor.run {
                progress.resumedSession = resuming
            }
            let prompt: String
            if selectedFindings != nil {
                prompt = PRReviewPromptBuilder.buildBundleInvestigationPrompt(
                    findings: findings, pack: pack, codeContext: prepared.context,
                    toolBudget: FindingVerificationPolicy.toolBudget(findingCount: findings.count, bundled: true)
                )
            } else if let externalComment {
                let thread = externalThread ?? ReviewConversationThread(
                    id: "external-\(externalComment.id)", kind: .inline,
                    filePath: finding.file, line: finding.line, comments: [externalComment]
                )
                prompt = PRReviewPromptBuilder.buildInvestigationPrompt(
                    comment: externalComment, thread: thread, pack: pack, codeContext: prepared.context,
                    toolBudget: 8, resuming: resuming
                )
            } else {
                prompt = PRReviewPromptBuilder.buildInvestigationPrompt(
                    finding: finding, pack: pack, codeContext: prepared.context, toolBudget: 8, resuming: resuming
                )
            }
            let operation: ReviewProviderOperation
            if let sessionId = resumeAgent?.sessionId {
                operation = .resume(sessionId: sessionId)
            } else {
                operation = .review
            }
            let guarded = await ReviewContextPreparation.guardingInstructions(
                resolvedContext.configuration, context: prepared.context, provider: provider
            )
            let request = FindingVerificationPolicy.request(
                operation: operation,
                prURL: prURL,
                prompt: prompt,
                settings: verificationSettings,
                agentContext: guarded.configuration
            )
            await MainActor.run {
                if let note = guarded.note { progress.appendActivity(note) }
                progress.status = "Investigating…"
                progress.appendActivity("Verification effort: \(ReviewEffortSettings.label(for: verificationSettings.effort)). Tool budget is a requested limit, not a spending cap.")
                progress.appendActivity(progress.status, kind: .phase)
            }

            let outcome = await ReviewProviderFunctionality.run(
                provider: provider,
                request: request,
                executablePath: executablePath,
                workingDirectory: workingDirectory,
                repoPath: review.repoPath,
                reviewKey: reviewKey,
                onOutput: { _ in },
                onToolCall: { call in onEvent(.toolCall(nil, call)) },
                onUsage: { usage in onEvent(.usage(nil, usage)) },
                allowModelFallback: true,
                onModelFallback: { previous, next in
                    await MainActor.run {
                        progress.recordModelFallback(from: previous, to: next, providerName: provider.name)
                        persistVerificationRun(progress, review: review, store: store)
                    }
                }
            )
            let wasStopped = ReviewProcessRegistry.shared.isCancelled(reviewKey)
            ReviewProcessRegistry.shared.finish(reviewKey)

            if let lease = prepared.lease, let localClone {
                await ReviewWorktreePool.shared.release(lease, clonePath: localClone.path.path)
            }
            if let tempDirectory = prepared.tempDirectory {
                try? FileManager.default.removeItem(at: tempDirectory)
            }

            delivery.finish()
            await delivered
            await { @MainActor in
                progress.isRunning = false
                progress.finishedAt = Date()
                progress.wasStopped = wasStopped
                for id in investigationIDs { center.bundleLeaders[id] = nil }
                switch outcome {
                case .failure(let error):
                    progress.error = error.localizedDescription
                    progress.appendActivity("Verification failed", kind: .failure)
                    persistVerificationRun(progress, review: review, store: store)
                case .success(let output):
                    let actualModel = output.model ?? freshModel
                    progress.modelLabel = "\(provider.name) · \(actualModel.isEmpty ? "CLI default" : actualModel)"
                    if selectedFindings != nil {
                        let payloads = InvestigationParser.parseBundle(from: output.text, expectedIDs: Set(investigationIDs))
                        var saved: [FindingInvestigation] = []
                        for (index, item) in findings.enumerated() {
                            let payload = payloads[item.id]
                            let investigation = FindingInvestigation(
                                recommendationId: item.id,
                                verdict: payload?.verdict ?? .needsHuman,
                                summary: payload?.summary ?? "The verification session did not return a valid verdict for this finding. It remains unverified.",
                                evidence: payload?.evidence ?? "No attributable structured result was returned.",
                                fix: payload?.verdict == .confirmed ? payload?.fix : nil,
                                // Count a shared invocation once, rather than multiplying its cost by the bundle size.
                                usage: index == 0 ? progress.usage : nil,
                                sessionId: output.sessionId, model: actualModel, resumedSession: false,
                                createdAt: Date(), contextWarning: progress.warning
                            )
                            saved.append(investigation)
                            center.results[item.id] = investigation
                        }
                        do { try await store.saveInvestigations(saved, for: review) }
                        catch { progress.historySaveError = "Could not save verification results. They remain available in this session." }
                        progress.status = payloads.count == findings.count ? "Verification complete" : "Finished; some findings remain unverified"
                        progress.appendActivity(progress.status, kind: .agentFinished)
                        progress.savedResults = saved
                        progress.sessionID = output.sessionId
                        persistVerificationRun(progress, review: review, store: store)
                        return
                    }
                    let payload = InvestigationParser.parse(from: output.text)
                    let investigation = FindingInvestigation(
                        recommendationId: investigationID,
                        externalCommentId: externalComment?.id,
                        verdict: payload?.verdict ?? .needsHuman,
                        summary: payload?.summary ?? String(InvestigationParser.strip(from: output.text).prefix(600)),
                        evidence: payload?.evidence ?? "",
                        fix: payload?.verdict == .confirmed ? payload?.fix : nil,
                        usage: progress.usage,
                        sessionId: output.sessionId ?? resumeAgent?.sessionId,
                        model: actualModel,
                        resumedSession: resuming,
                        createdAt: Date(),
                        contextWarning: progress.warning
                    )
                    do { try await store.saveInvestigation(investigation, for: review) }
                    catch { progress.historySaveError = "Could not save verification results. They remain available in this session." }
                    center.results[investigationID] = investigation
                    progress.status = payload == nil ? "Finished without a structured verdict" : "Done"
                    progress.savedResults = [investigation]
                    progress.sessionID = investigation.sessionId
                    progress.appendActivity(progress.status, kind: .agentFinished)
                    persistVerificationRun(progress, review: review, store: store)
                }
            }()
        }
    }

    @MainActor
    private static func persistVerificationRun(_ progress: InvestigationProgress, review: ReviewedPR, store: ReviewedPRStore) {
        VerificationCheckpointWriter.shared.enqueue(progress, review: review, store: store)
    }

    /// Stop a running investigation
    @MainActor
    static func stopInvestigation(finding: PRRecommendation, review: ReviewedPR) {
        ReviewProcessRegistry.shared.cancel(
            prNumber: InvestigationCenter.processNumber(prNumber: review.prNumber,
                                                       recommendationId: InvestigationCenter.shared.bundleLeaders[finding.id] ?? finding.id),
            repoPath: review.repoPath
        )
    }

    static func stopInvestigation(externalCommentID: String, prNumber: String, repoPath: String) {
        ReviewProcessRegistry.shared.cancel(
            prNumber: InvestigationCenter.processNumber(
                prNumber: prNumber,
                recommendationId: FindingInvestigation.identity(forExternalCommentID: externalCommentID)
            ),
            repoPath: repoPath
        )
    }

    /// Informational alert on the main thread
    @MainActor
    private static func informUser(title: String, message: String) async {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")
        _ = await presentReviewAlert(alert)
    }

    /// Present review prompts as a non-blocking sheet. `runModal()` entered a nested AppKit
    /// event loop while a context menu was still tracking a re-review click, leaving both the
    /// menu and the alert onscreen but unresponsive.
    @MainActor
    private static func presentReviewAlert(_ alert: NSAlert) async -> NSApplication.ModalResponse {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.title == "Verdi" })
            ?? NSApp.mainWindow else {
            // Without an app window there is nowhere safe to attach a sheet. Never start a
            // paid review just because a prompt could not be shown.
            return .abort
        }
        return await withCheckedContinuation { continuation in
            // A context menu can temporarily own keyWindow; attach to the actual app window.
            alert.beginSheetModal(for: window) { response in
                continuation.resume(returning: response)
            }
        }
    }

    @MainActor
    private static func confirmOversizedReview(prNumber: String, prTitle: String, lines: Int, limit: Int) async -> Bool {
        let alert = NSAlert()
        alert.messageText = "Review a \(lines)-line PR?"
        alert.informativeText = "PR #\(prNumber) \"\(prTitle)\" changes \(lines) lines, above the \(limit)-line guideline. Large PRs cost more to review and should normally be split. Review it anyway?"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Review Anyway")
        alert.addButton(withTitle: "Cancel")
        return await presentReviewAlert(alert) == .alertFirstButtonReturn
    }

    /// What the person chose when told the PR is unfinished
    enum ReadinessDecision { case proceed, cancel }

    /// Modal for a PR that is not ready. Lists what is unfinished and offers the note to the
    /// author, the same text the watcher writes. Runs on the main thread.
    @MainActor
    private static func confirmNotReadyReview(
        prNumber: String, prTitle: String, author: String, prURL: URL, report: PRReadinessReport
    ) async -> ReadinessDecision {
        let alert = NSAlert()
        alert.messageText = "PR #\(prNumber) is not ready for review"
        let optional = report.nonBlockingFailureList
        alert.informativeText = report.bulletList
            + (optional.isEmpty ? "" : "\n\nAlso failing, but not required to merge:\n" + optional)
            + "\n\nReviewing now costs a full review, and findings may be obsolete once the author finishes."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Review Anyway")
        alert.addButton(withTitle: "Copy Note to Author")
        alert.addButton(withTitle: "Cancel")

        switch await presentReviewAlert(alert) {
        case .alertFirstButtonReturn:
            return .proceed
        case .alertSecondButtonReturn:
            let note = PRReadinessReport.ownerMessage(
                prNumber: prNumber, prTitle: prTitle, author: author.isEmpty ? nil : author,
                prURL: prURL, issues: report.issues.map(\.detail)
            )
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(note, forType: .string)
            return .cancel
        default:
            return .cancel
        }
    }

    /// Review a PR using the selected provider in headless mode
    /// - Parameters:
    ///   - prURL: The GitHub PR URL
    ///   - prNumber: The PR number
    ///   - prTitle: The PR title
    ///   - author: The PR author
    ///   - repoPath: The GitHub repo path (e.g., "owner/repo-name")
    ///   - store: The ReviewedPRStore to save the result
    ///   - onComplete: Callback when review completes (success or failure)
    @MainActor
    static func reviewPR(
        prURL: URL,
        prNumber: String,
        prTitle: String,
        author: String,
        repoPath: String,
        store: ReviewedPRStore,
        incrementalFrom previous: ReviewedPR? = nil,
        oversizedPolicy: OversizedPolicy = .ask,
        /// Whether to stop and say the PR is unfinished. The watcher and the batch queue check for
        /// themselves or deliberately do not, so they pass `.allow`.
        readinessPolicy: ReadinessPolicy = .ask,
        tierOverride: ReviewTier? = nil,
        /// Effort chosen for this one review, from the menu that started it. nil follows the
        /// repository's setting, then the preset's, then the app's table.
        effortOverride: String? = nil,
        /// Preset chosen for this one review. nil follows the repository's default, then the
        /// preset selected in Settings.
        presetId: UUID? = nil,
        notifyPerReview: Bool = true,
        metadata: MetadataSource = .live,
        onComplete: (@MainActor (Result<ReviewedPR, Error>) -> Void)? = nil
    ) {
        // The head lookup is a gh call that used to block the main thread for about a second;
        // run it in the background, then continue on the main actor
        let preparationKey = ReviewProcessRegistry.key(prNumber: prNumber, repoPath: repoPath)
        // A second run would reset the live review's progress and share its process key
        guard !ReviewProcessRegistry.shared.isRunning(prNumber: prNumber, repoPath: repoPath) else {
            onComplete?(.failure(ReviewGateError.alreadyRunning))
            return
        }
        // Nothing runs for this PR, so a Stop marker is left over from an earlier run that
        // exited early. Kept, it would end this review as "Stopped by user".
        ReviewProcessRegistry.shared.finish(preparationKey)
        let started = ReviewSessionTasks.shared.start(key: "prepare-\(preparationKey)",
                                                      processKey: preparationKey) { @MainActor in
            guard !Task.isCancelled else {
                onComplete?(.failure(CancellationError()))
                return
            }
            let prHead = await metadata.head(prNumber, repoPath)

            guard !Task.isCancelled else {
                onComplete?(.failure(CancellationError()))
                return
            }

            // Readiness gate: the watcher refuses a PR that is not at 100%, so a review you click
            // should at least say what is unfinished before it spends anything.
            // `.ask` is a review someone clicked, and the switch can turn the dialog off.
            // `.skip` is a queue: check, then refuse quietly so the queue can report it.
            if readinessPolicy != .allow, readinessPolicy == .skip || PRReadinessSettings.warnBeforeManualReview {
                let login = GitHubIdentityStore.current(repoPath: repoPath)?.login
                // A check that could not run is unknown, not a reason to stop
                if let report = await metadata.readiness(repoPath, prNumber, login),
                   !report.isReady {
                    let declined: Bool
                    if readinessPolicy == .skip {
                        declined = true
                    } else {
                        declined = await confirmNotReadyReview(
                            prNumber: prNumber, prTitle: prTitle, author: author, prURL: prURL, report: report
                        ) == .cancel
                    }
                    if declined {
                        onComplete?(.failure(ReviewGateError.notReady(issues: report.issues.map(\.detail))))
                        return
                    }
                }
            }

            await startReview(
                prURL: prURL, prNumber: prNumber, prTitle: prTitle, author: author, repoPath: repoPath, store: store,
                previous: previous, oversizedPolicy: oversizedPolicy, tierOverride: tierOverride,
                effortOverride: effortOverride, presetId: presetId,
                notifyPerReview: notifyPerReview, prHead: prHead, onComplete: onComplete
            )
        }
        if !started { onComplete?(.failure(ReviewGateError.alreadyRunning)) }
    }

    /// The review proper, once the PR head is known
    @MainActor
    private static func startReview(
        prURL: URL,
        prNumber: String,
        prTitle: String,
        author: String,
        repoPath: String,
        store: ReviewedPRStore,
        previous: ReviewedPR?,
        oversizedPolicy: OversizedPolicy,
        tierOverride: ReviewTier?,
        effortOverride: String?,
        presetId: UUID?,
        notifyPerReview: Bool,
        prHead: PRHead?,
        onComplete: (@MainActor (Result<ReviewedPR, Error>) -> Void)?
    ) async {
        // Get the selected provider
        let providerManager = PRReviewProviderManager.shared
        let provider = providerManager.provider(forRepoPath: repoPath)
        let guidance = ConfigurationStore.shared.repositories.first {
            $0.repoPath.lowercased() == repoPath.lowercased()
        }?.reviewGuidance
        let resolution = provider.resolvedAgentContext(ReviewAgentContextSettings.configuration(for: guidance))
        let agentContext = resolution.configuration
        let instructionScopeWarning = resolution.warning

        // Generate the output filename
        let filename = store.generateReviewFilename(prNumber: prNumber, repoPath: repoPath)
        let outputPath = store.reviewsDirectory.appendingPathComponent(filename)

        // Log AI review start
        Task {
            await SessionRecorder.shared.recordAIStart(
                provider: provider.name,
                operation: "reviewPR"
            )
        }

        let startTime = Date()
        let commitSha = prHead?.headRefOid
        let configuredRepository = ConfigurationStore.shared.repository(forPath: repoPath)
        let automaticallyRevalidate = FindingVerificationSettings.load(for: provider.type, repository: configuredRepository).automaticallyRevalidate
        let useLocalWorktrees = ReviewWorktreeSettings.useWorktrees
        let prSize = prHead.flatMap { head -> PRSize? in
            guard let additions = head.additions, let deletions = head.deletions else { return nil }
            return PRSize(additions: additions, deletions: deletions)
        }

        // Incremental re-review: needs the reviewed commit, and stops early when nothing is new
        var incrementalSeed: IncrementalSeed?
        var previousPack: ReviewContextPack?
        if let previous, let previousSha = previous.commitSha, !previousSha.isEmpty {
            if let headSha = prHead?.headRefOid, headSha == previousSha {
                if oversizedPolicy == .ask {
                    await informUser(title: "Nothing new to review", message: "PR #\(prNumber) is still at commit \(previousSha.prefix(7)), the one already reviewed.")
                }
                onComplete?(.failure(ReviewGateError.noNewCommits(sha: previousSha)))
                return
            }
            let previousContent = (try? String(contentsOf: store.reviewFilePath(for: previous), encoding: .utf8)) ?? ""
            previousPack = store.contextPack(for: previous)
            incrementalSeed = IncrementalSeed(
                previousSha: previousSha,
                priorFindings: RecommendationParser.parse(from: previousContent),
                postedIds: Set(previous.postedRecommendationIds),
                previousSummary: previousPack?.combinedSummary ?? "",
                previousVerdicts: store.investigations(for: previous)
            )
        }

        let preset = ReviewPresetStore.shared.preset(chosen: presetId, repoPath: repoPath)
        let tierThresholds = preset.resolvedTierThresholds

        // Size gate: past this configuration's split line, nothing is spent without a yes.
        // A re-review only spends on the delta, so the gate is skipped.
        let changedLines = prSize?.totalChangedLines
        var oversizedNote: String?
        if incrementalSeed == nil, let changedLines,
           ReviewTiering.requiresConfirmation(lines: changedLines, thresholds: tierThresholds) {
            let limit = tierThresholds.confirmAboveLines
            switch oversizedPolicy {
            case .skip:
                onComplete?(.failure(ReviewGateError.oversized(lines: changedLines, limit: limit)))
                return
            case .ask:
                guard await confirmOversizedReview(prNumber: prNumber, prTitle: prTitle, lines: changedLines, limit: limit) else {
                    onComplete?(.failure(ReviewGateError.declined(lines: changedLines)))
                    return
                }
            case .allow:
                break
            }
            oversizedNote = "> **Size notice:** this PR changes \(changedLines) lines, above the \(limit)-line guideline. Consider splitting it before merge.\n\n"
        }

        // Per-review notifications; the watcher turns them off and sends one summary per check instead
        if notifyPerReview {
            await MainActor.run {
                NotificationManagerFactory.makeShared().sendPRReviewStartedNotification(prNumber: prNumber, prTitle: prTitle)
            }
        }

        // A session can start for this PR while this one prepared (a resumed interrupted
        // review). No suspension follows before the session starts below.
        let reviewKey = ReviewProcessRegistry.key(prNumber: prNumber, repoPath: repoPath)
        guard !ReviewSessionTasks.shared.isActive(key: reviewKey) else {
            onComplete?(.failure(ReviewGateError.alreadyRunning))
            return
        }

        // Resolve this before tracking starts so the live screen — and its saved counterpart —
        // state the actual effort selected after all override precedence is applied.
        // Track review in progress
        store.startReview(
            prNumber: prNumber, prTitle: prTitle, prURL: prURL, repoPath: repoPath, author: author,
            configuredEffort: "CLI default", effortOverride: effortOverride, presetId: presetId
        )

        if let issue = (provider as? any CLIReviewProvider)?.agentContextValidationIssue(for: agentContext) {
            store.failReview(
                prNumber: prNumber,
                repoPath: repoPath,
                error: issue.localizedDescription,
                canReviewWithBroaderInstructions: issue.supportsOneRunInstructionScopeOverride
            )
            onComplete?(.failure(issue))
            return
        }
        if let instructionScopeWarning {
            store.applyProgress(
                prNumber: prNumber,
                repoPath: repoPath,
                event: .log("Warning: \(instructionScopeWarning) Continuing with Codex's project + global AGENTS.md scope for this review. The saved instruction-scope setting is unchanged.")
            )
        }

        // Find the provider's executable before starting background thread
        let executablePath = provider.cliExecutablePath
        guard provider.transport == .api || executablePath != nil else {
            let errorMsg = "\(provider.name) not found. Install it or add to PATH."
            Task {
                await SessionRecorder.shared.recordAIResult(
                    provider: provider.name,
                    operation: "reviewPR",
                    success: false,
                    summary: "Provider not found",
                    duration: Date().timeIntervalSince(startTime),
                    errorMessage: errorMsg
                )
            }
            store.failReview(prNumber: prNumber, repoPath: repoPath, error: errorMsg)
            if notifyPerReview {
                await MainActor.run {
                    NotificationManagerFactory.makeShared().sendPRReviewFailedNotification(prNumber: prNumber, error: errorMsg)
                }
            }
            onComplete?(.failure(NSError(domain: "HeadlessPRReview", code: 1, userInfo: [NSLocalizedDescriptionKey: errorMsg])))
            return
        }

        // Run review via MultiAgentReviewOrchestrator (handles single-pass and parallel)
        let feedbackStore = FeedbackStore.shared
        let acceptedFeedback = feedbackStore.acceptedRecommendations
        let rejectedFeedback = feedbackStore.rejectedRecommendations
        let reviewsForMemory = store.reviewedPRs
        let preparedIncrementalSeed = incrementalSeed
        let preparedOversizedNote = oversizedNote
        let preparedPreviousPack = previousPack

        guard !Task.isCancelled else {
            store.failReview(prNumber: prNumber, repoPath: repoPath, error: "Review stopped.", wasStopped: true)
            onComplete?(.failure(CancellationError()))
            return
        }
        let started = ReviewSessionTasks.shared.start(key: reviewKey) {
            let feedbackSection = FeedbackStore.promptSection(
                repoPath: repoPath, previousRepoPaths: configuredRepository?.previousRepoPaths ?? [],
                accepted: acceptedFeedback, rejected: rejectedFeedback,
                outcomes: PostedFindingOutcomeIndex.outcomes(in: reviewsForMemory, store: store)
            )
            let localClone = useLocalWorktrees
                ? configuredRepository.flatMap { LocalCloneLocator.resolve(for: $0) }
                : nil
            let delivery = ReviewEventDelivery()
            defer { delivery.finish() }
            async let delivered: Void = delivery.consume { event in
                store.applyProgress(prNumber: prNumber, repoPath: repoPath, event: event)
            }
            let onEvent: @Sendable (ReviewProgressEvent) -> Void = { delivery.send($0) }

            // Start the GitHub conversation fetch alongside code preparation. The resulting
            // snapshot is both prompt evidence and a durable record of what this review saw.
            async let conversationFetch = ReviewConversationService.fetch(repoPath: repoPath, prNumber: prNumber)

            // Worktree + pre-fetched diff so agents don't hunt for code or refetch it
            var prepared = await ReviewContextPreparation.prepare(
                prNumber: prNumber, repoPath: repoPath, prURL: prURL, prTitle: prTitle,
                head: prHead, localClone: localClone, incremental: preparedIncrementalSeed, onEvent: onEvent
            )
            // A re-review that fell back to a full review (rebase) spends on the whole PR again,
            // so the size gate it skipped up front applies now
            var runOversizedNote = preparedOversizedNote
            if preparedIncrementalSeed != nil, prepared.context?.incremental == nil, !Task.isCancelled,
               let changedLines, ReviewTiering.requiresConfirmation(lines: changedLines, thresholds: tierThresholds) {
                let limit = tierThresholds.confirmAboveLines
                let refusal: ReviewGateError?
                switch oversizedPolicy {
                case .skip:
                    refusal = .oversized(lines: changedLines, limit: limit)
                case .ask:
                    let confirmed = await confirmOversizedReview(
                        prNumber: prNumber, prTitle: prTitle, lines: changedLines, limit: limit
                    )
                    refusal = confirmed ? nil : .declined(lines: changedLines)
                case .allow:
                    refusal = nil
                }
                if let refusal {
                    if let lease = prepared.lease, let localClone {
                        await ReviewWorktreePool.shared.release(lease, clonePath: localClone.path.path)
                    }
                    if let tempDirectory = prepared.tempDirectory {
                        try? FileManager.default.removeItem(at: tempDirectory)
                    }
                    delivery.finish()
                    await delivered
                    await MainActor.run {
                        store.dismissReview(prNumber: prNumber, repoPath: repoPath)
                        ReviewProcessRegistry.shared.finish(reviewKey)
                        onComplete?(.failure(refusal))
                    }
                    return
                }
                runOversizedNote = "> **Size notice:** this PR changes \(changedLines) lines, above the "
                    + "\(limit)-line guideline. Consider splitting it before merge.\n\n"
            }
            // Other open PRs on the same files, known from the last listing
            let overlaps = await PROverlapIndex.shared.overlaps(repoPath: repoPath, prNumber: prNumber)
            if !overlaps.isEmpty {
                prepared.context?.overlappingPRs = overlaps
                onEvent(.log("Overlaps with " + overlaps.map(\.shortSummary).joined(separator: ", ")))
            }
            // Optional checks that failed are named in the review, never held against the PR
            var failedOptional = PRReadinessChecker.failedNonBlockingChecks(in: prHead?.statusCheckRollup ?? [])
            if !failedOptional.isEmpty {
                let bitriseOn = await MainActor.run { FeatureFlags.shared.bitriseEnabled }
                if bitriseOn, !Task.isCancelled {
                    let outcome = await BitriseFailureLookup.attachFailures(
                        to: failedOptional, isEnabled: true, token: CredentialStoreProvider.shared.bitriseToken
                    )
                    failedOptional = outcome.checks
                    outcome.logLines.forEach { onEvent(.log($0)) }
                }
                if prepared.context == nil { prepared.context = ReviewCodeContext() }
                prepared.context?.failedNonBlockingChecks = failedOptional
                onEvent(.log("Optional checks failing: " + failedOptional.map(\.name).joined(separator: ", ")))
            }
            // A reused worktree slot may hold the previous PR's media, whatever the setting is now
            if let directory = prepared.context?.contextDirectory {
                PRDescriptionEvidenceStager.clear(in: directory)
            }
            if ReviewContextSettings.readsDescription(for: guidance), !Task.isCancelled,
               let evidence = await PRDescriptionEvidenceStager.stage(
                   prNumber: prNumber, repoPath: repoPath, into: prepared.context?.contextDirectory,
                   readsImages: provider.capabilities.contains(.imageInput)
               ) {
                if prepared.context == nil { prepared.context = ReviewCodeContext() }
                prepared.context?.descriptionEvidence = evidence
                onEvent(.log(evidence.summary.notice))
            }
            if let directory = prepared.context?.contextDirectory {
                PRStackStager.clear(in: directory)
            }
            if ReviewContextSettings.readsStackedPRs(for: guidance), !Task.isCancelled,
               let headBranch = prepared.context?.headBranch ?? prHead?.headRefName,
               let baseBranch = prepared.context?.baseBranch ?? prHead?.baseRefName,
               let stack = await PRStackStager.stage(
                   prNumber: prNumber, repoPath: repoPath, headBranch: headBranch, baseBranch: baseBranch,
                   into: prepared.context?.contextDirectory
               ) {
                if prepared.context == nil { prepared.context = ReviewCodeContext() }
                prepared.context?.stack = stack
                onEvent(.log(stack.pullRequests.stackNotice))
            }
            let conversation = await conversationFetch
            if let conversation {
                if prepared.context == nil { prepared.context = ReviewCodeContext() }
                prepared.context?.conversation = conversation
                let bots = conversation.threads.flatMap(\.comments).filter { $0.authorKind == .bot }.count
                onEvent(.log("Captured GitHub conversation: \(conversation.commentCount) comments, \(conversation.openThreadCount) open inline threads\(bots == 0 ? "" : ", \(bots) bot comments")"))
            } else {
                onEvent(.log("GitHub conversation was unavailable; continuing without a snapshot"))
            }

            // Repository settings live on the main actor; the review itself runs off it
            let severityScheme = await MainActor.run { SeveritySchemeSettings.scheme(forRepoPath: repoPath) }
            if let snapshot = await ReviewGuidanceLoader.load(guidance, context: prepared.context, repoPath: repoPath) {
                prepared.context?.guidance = snapshot
                onEvent(.log("Repository guidance: \(snapshot.summary)"))
            }
            let guarded = await ReviewContextPreparation.guardingInstructions(
                agentContext, context: prepared.context, provider: provider
            )
            let agentContext = guarded.configuration
            if let note = guarded.note { onEvent(.log(note)) }
            let instructionWarning = guarded.loadsChangedInstructions ? guarded.note : nil
            onEvent(.log("Review basis: preset \"\(preset.name)\" · severity words \(severityScheme.promptWordList) · \(agentContext.summary) · review memory \((feedbackSection ?? "").isEmpty ? "none" : "on")"))
            // Sessions start only after preparation, so the record can carry the merge base
            let baseBranch = prepared.context?.baseBranch ?? prHead?.baseRefName
            let mergeBaseSha = prepared.context?.mergeBaseSha
            // The orchestrator reports its phase before any agent session starts. A resumed
            // session holds one agent's output only, so the record keeps the agent count.
            let agentCount = OSAllocatedUnfairLock<Int?>(initialState: nil)
            let onReviewEvent: @Sendable (ReviewProgressEvent) -> Void = { event in
                switch event {
                case .phase(.singlePass):
                    agentCount.withLock { $0 = 1 }
                case .phase(.runningAgents(let total)):
                    agentCount.withLock { $0 = total }
                case let .session(id, workingDirectory):
                    if provider.type == .claudeCode, let workingDirectory {
                        InterruptedReviewStore.save(InterruptedReviewRecord(
                            sessionId: id, prNumber: prNumber, prTitle: prTitle, author: author,
                            repoPath: repoPath, prURL: prURL, providerType: provider.type,
                            workingDirectory: workingDirectory, headSha: commitSha, createdAt: Date(),
                            baseBranch: baseBranch, mergeBaseSha: mergeBaseSha,
                            agentCount: agentCount.withLock { $0 }
                        ))
                    }
                default:
                    break
                }
                onEvent(event)
            }
            var result = await MultiAgentReviewOrchestrator.execute(
                prURL: prURL,
                prNumber: prNumber,
                repoPath: repoPath,
                preset: preset,
                feedbackSection: feedbackSection,
                provider: provider,
                executablePath: executablePath,
                codeContext: prepared.context,
                prSize: prepared.context?.incremental.map { DeltaDiff.size(of: $0.deltaDiff) } ?? prSize,
                tierOverride: tierOverride,
                severityScheme: severityScheme,
                agentContext: agentContext,
                effortOverride: effortOverride,
                riskPaths: guidance?.riskPaths ?? [],
                onEvent: onReviewEvent
            )

            // Check each finding's line against the file at the reviewed commit, while the slot
            // still holds that commit: once released it can move to another PR
            if case .success(let run) = result {
                let checked = FindingLineResolver.resolveBlock(
                    in: run.output,
                    scheme: severityScheme,
                    fileText: FindingLineResolver.fileTextSource(for: prepared.context),
                    changedLines: FindingLineResolver.changedLines(from: prepared.context?.diff)
                )
                if !checked.summary.isEmpty {
                    onEvent(.log(checked.summary.logLine))
                    result = .success(ReviewRunResult(output: checked.output, agentContexts: run.agentContexts, plan: run.plan))
                }
            }

            // Give the slot back and drop the staged files whatever happened
            if let lease = prepared.lease, let localClone {
                await ReviewWorktreePool.shared.release(lease, clonePath: localClone.path.path)
            }
            if let tempDirectory = prepared.tempDirectory {
                try? FileManager.default.removeItem(at: tempDirectory)
            }

            // The run ended here, whatever the outcome; only a run cut off by a quit or crash
            // leaves a record to offer at the next launch.
            await ReviewSessionTasks.shared.start(key: "cleanup-\(reviewKey)") {
                InterruptedReviewStore.removeAll(prNumber: prNumber, repoPath: repoPath)
            }

            // The thread verdicts are saved on the review entry, not shown in its text
            var threadStatuses: [FindingStatusEntry]?
            if case .success(let run) = result {
                let tags = (FindingStatusParser.threadOpenTag, FindingStatusParser.threadCloseTag)
                threadStatuses = FindingStatusParser.parse(from: run.output, openTag: tags.0, closeTag: tags.1)
                if let statuses = threadStatuses {
                    let open = statuses.filter { $0.status == .open }.count
                    onEvent(.log("Unresolved threads: \(open) still apply, \(statuses.count - open) fixed or gone"))
                    let output = FindingStatusParser.strip(from: run.output, openTag: tags.0, closeTag: tags.1)
                    result = .success(ReviewRunResult(output: output, agentContexts: run.agentContexts, plan: run.plan))
                }
            }

            switch result {
            case .success(let run):
                // Before the review text, so the written summary, and a post that includes it, says so
                let stackNote = prepared.context?.stack?.pullRequests.stackNote ?? ""
                var accumulatedOutput = (runOversizedNote ?? "") + stackNote + run.output
                var carriedPostedIds: [String] = []
                var outcomes: FindingOutcomes?
                var carriedIds: [String]?
                var copiedVerdicts: [FindingInvestigation] = []
                var recheckCarried: [PRRecommendation] = []
                if let incremental = prepared.context?.incremental {
                    // Fold the previous findings' statuses and the new findings into one review
                    let composed = IncrementalReviewComposer.compose(
                        runOutput: run.output, context: incremental,
                        statuses: FindingStatusParser.parse(from: run.output),
                        scheme: severityScheme
                    )
                    accumulatedOutput = stackNote + composed.markdown
                    carriedPostedIds = composed.keptPostedIds
                    carriedIds = composed.carriedIds
                    (copiedVerdicts, recheckCarried) = CarriedVerdicts.plan(
                        carried: composed.recommendations.filter { composed.carriedIds.contains($0.id.uuidString) },
                        touchedIds: Set(composed.touchedCarriedIds),
                        previous: preparedIncrementalSeed?.previousVerdicts ?? [:], previousSha: incremental.previousSha
                    )
                    if !composed.carriedIds.isEmpty {
                        onEvent(.log("Carried findings: \(copiedVerdicts.count) keep their verdict from "
                            + "\(incremental.shortPrevious), \(recheckCarried.count) to check again"))
                    }
                    outcomes = FindingOutcomes(
                        sinceSha: incremental.previousSha, addressed: composed.addressed, stillOpen: composed.stillOpen,
                        obsolete: composed.obsolete, newFindings: composed.newFindings, resolved: composed.resolved
                    )
                    onEvent(.log("Previous findings: \(composed.addressed) addressed, \(composed.stillOpen) still open, \(composed.obsolete) obsolete; \(composed.newFindings) new"))
                    if composed.statusUnavailable > 0 {
                        let count = composed.statusUnavailable
                        let noun = count == 1 ? "finding" : "findings"
                        onEvent(.log("Status unavailable for \(count) previous \(noun); kept as still open"))
                    }
                } else if let seed = preparedIncrementalSeed {
                    // Full-review fallback: a finding reported again verbatim keeps its posted state,
                    // so it is not offered for posting a second time
                    let reported = RecommendationParser.parse(from: accumulatedOutput, scheme: severityScheme)
                    let ids = Set(reported.map(\.id.uuidString))
                    carriedPostedIds = seed.postedIds.filter { ids.contains($0) }.sorted()
                }
                let findingCount = RecommendationParser.parse(from: accumulatedOutput).count
                let automaticVerificationCandidates = automaticallyRevalidate
                    ? FindingVerificationPolicy.automaticCandidates(
                        in: RecommendationParser.parse(from: run.output) + recheckCarried
                    ) : []

                // Stop can land while the provider is finishing or while results are composed.
                // The registry marker stays active through finalization; a stopped review is
                // never persisted or marked complete.
                var stoppedDuringFinalization = ReviewProcessRegistry.shared.isCancelled(reviewKey)
                if !stoppedDuringFinalization {
                    await MainActor.run {
                        store.applyProgress(prNumber: prNumber, repoPath: repoPath, event: .phase(.saving))
                    }
                }
                // Save the review content to file (token shapes masked so a review echoing an
                // agent env var is not stored verbatim)
                var savedToDisk = false
                if !stoppedDuringFinalization {
                    do {
                        let persistedReview = ReviewProviderOutputText.persistedReviewContent(
                            LogRedactor.maskSecrets(accumulatedOutput)
                        )
                        try persistedReview.write(to: outputPath, atomically: true, encoding: .utf8)
                        savedToDisk = true
                        // Context pack beside it: what the agents learned, for re-reviews and investigations
                        let pack = ReviewContextPack(
                            prNumber: prNumber,
                            repoPath: repoPath,
                            prURL: prURL,
                            prTitle: prTitle,
                            providerType: provider.type,
                            headSha: prepared.context?.headSha ?? commitSha,
                            baseBranch: prepared.context?.baseBranch ?? prHead?.baseRefName,
                            mergeBaseSha: prepared.context?.mergeBaseSha,
                            changedFiles: prepared.context?.changedFiles ?? [],
                            tier: run.plan.tier.rawValue,
                            planSummary: run.plan.summary,
                            agents: run.agentContexts + (preparedPreviousPack?.agents.prefix(6).map { agent in
                                var carried = agent
                                if !carried.label.hasPrefix("Previous · ") { carried.label = "Previous · " + carried.label }
                                return carried
                            } ?? []),
                            createdAt: Date(),
                            workingDirectory: prepared.context?.workingDirectory?.path,
                            reviewedWithoutLocalClone: prepared.context?.reviewedWithoutLocalClone == true ? true : nil,
                            descriptionEvidence: prepared.context?.descriptionEvidence?.summary,
                            stackedPRs: prepared.context?.stack?.pullRequests,
                            instructionWarning: instructionWarning
                        )
                        if let data = try? pack.encoded() {
                            try? data.write(to: ReviewContextPack.url(forReviewFile: outputPath), options: .atomic)
                            let summaries = run.agentContexts.filter { !$0.summary.isEmpty }.count
                            onEvent(.log("Saved context pack: \(summaries) agent summar\(summaries == 1 ? "y" : "ies"), \(pack.changedFiles.count) files"))
                        }
                        if !copiedVerdicts.isEmpty {
                            try? await InvestigationArchive.shared.save(
                                copiedVerdicts, to: FindingInvestigation.url(forReviewFile: outputPath)
                            )
                        }
                    } catch {
                        try? FileManager.default.removeItem(at: outputPath)
                        try? FileManager.default.removeItem(at: ReviewContextPack.url(forReviewFile: outputPath))
                        delivery.finish()
                        await delivered
                        let errorMsg = "Failed to save review file: \(error.localizedDescription)"
                        await MainActor.run {
                            let wasStopped = Task.isCancelled
                                || ReviewProcessRegistry.shared.isCancelled(reviewKey)
                            Task {
                                await SessionRecorder.shared.recordAIResult(
                                    provider: provider.name,
                                    operation: "reviewPR",
                                    success: false,
                                    summary: "Failed to save review file",
                                    duration: Date().timeIntervalSince(startTime),
                                    errorMessage: errorMsg
                                )
                            }
                            store.failReview(prNumber: prNumber, repoPath: repoPath, error: errorMsg, wasStopped: wasStopped)
                            ReviewProcessRegistry.shared.finish(reviewKey)
                            if notifyPerReview && !wasStopped {
                                NotificationManagerFactory.makeShared().sendPRReviewFailedNotification(prNumber: prNumber, error: errorMsg)
                            }
                            onComplete?(.failure(error))
                        }
                        return
                    }
                    // Stop can also land while the file is being written. The files are then on
                    // disk but the review must not be marked complete, so remove them.
                    stoppedDuringFinalization = ReviewProcessRegistry.shared.isCancelled(reviewKey)
                    if stoppedDuringFinalization, savedToDisk {
                        try? FileManager.default.removeItem(at: outputPath)
                        try? FileManager.default.removeItem(at: ReviewContextPack.url(forReviewFile: outputPath))
                        try? FileManager.default.removeItem(at: FindingInvestigation.url(forReviewFile: outputPath))
                    }
                }

                delivery.finish()
                await delivered

                // Re-read after draining progress delivery: Stop may have arrived while the
                // stream was winding down. The completion transition and finish are synchronous
                // on the main actor, so a UI Stop cannot slip between the final check and save.
                stoppedDuringFinalization = stoppedDuringFinalization
                    || ReviewProcessRegistry.shared.isCancelled(reviewKey)
                    || Task.isCancelled

                await MainActor.run {
                    // Recheck inside the synchronous state transition. A Stop queued while this
                    // task was hopping to the main actor must win before the review is completed.
                    let wasStopped = stoppedDuringFinalization
                        || ReviewProcessRegistry.shared.isCancelled(reviewKey)
                        || Task.isCancelled
                    if wasStopped {
                        if savedToDisk {
                            try? FileManager.default.removeItem(at: outputPath)
                            try? FileManager.default.removeItem(at: ReviewContextPack.url(forReviewFile: outputPath))
                            try? FileManager.default.removeItem(at: FindingInvestigation.url(forReviewFile: outputPath))
                        }
                        store.failReview(
                            prNumber: prNumber, repoPath: repoPath,
                            error: OrchestratorError.cancelled.localizedDescription, wasStopped: true
                        )
                        ReviewProcessRegistry.shared.finish(reviewKey)
                        onComplete?(.failure(OrchestratorError.cancelled))
                        return
                    }
                    let completedAt = Date()
                    let effort = store.getReviewInProgress(prNumber: prNumber, repoPath: repoPath)?
                        .effortRecord(completedAt: completedAt)
                    // Create and save the ReviewedPR entry, carrying the usage the provider reported
                    let reviewedPR = ReviewedPR(
                        prNumber: prNumber,
                        prTitle: prTitle,
                        prURL: prURL,
                        repoPath: repoPath,
                        author: author,
                        reviewedAt: completedAt,
                        reviewFilePath: filename,
                        commitSha: commitSha,
                        postedRecommendationIds: carriedPostedIds,
                        ledgerFindingCount: findingCount,
                        reviewTier: run.plan.tier.rawValue,
                        providerType: provider.type,
                        usage: store.getReviewInProgress(prNumber: prNumber, repoPath: repoPath)?.totalUsage,
                        effort: effort,
                        findingOutcomes: outcomes,
                        carriedRecommendationIds: carriedIds,
                        conversation: conversation,
                        threadStatuses: threadStatuses
                    )
                    store.completeReview(prNumber: prNumber, repoPath: repoPath)
                    store.add(reviewedPR)
                    // Approve must not rest on a thread nobody checked: one the agents skipped,
                    // or one past the prompt's limit, gets its own check
                    ThreadVerdictCheck.shared.start(reviewedPR, store: store)
                    ReviewProcessRegistry.shared.finish(reviewKey)
                    Task {
                        await SessionRecorder.shared.recordAIResult(
                            provider: provider.name,
                            operation: "reviewPR",
                            success: true,
                            summary: "Review completed for PR #\(prNumber)",
                            duration: Date().timeIntervalSince(startTime)
                        )
                    }
                    if notifyPerReview {
                        NotificationManagerFactory.makeShared().sendPRReviewCompletedNotification(prNumber: prNumber, prTitle: prTitle, repoPath: repoPath)
                    }
                    if !automaticVerificationCandidates.isEmpty {
                        HeadlessPRReview.investigateSelected(findings: automaticVerificationCandidates, review: reviewedPR, store: store)
                    }
                    onComplete?(.success(reviewedPR))
                }

            case .failure(let error):
                // Read the Stop marker before finish clears it: a provider error can win the race
                // against Stop, and the UI still needs to report the review as stopped.
                delivery.finish()
                await delivered
                let errorMsg = error.localizedDescription
                await MainActor.run {
                    let wasStopped = Task.isCancelled || error is CancellationError
                        || ReviewProcessRegistry.shared.isCancelled(reviewKey)
                    Task {
                        await SessionRecorder.shared.recordAIResult(
                            provider: provider.name,
                            operation: "reviewPR",
                            success: false,
                            summary: "Review failed",
                            duration: Date().timeIntervalSince(startTime),
                            errorMessage: errorMsg
                        )
                    }
                    store.failReview(prNumber: prNumber, repoPath: repoPath, error: errorMsg, wasStopped: wasStopped)
                    ReviewProcessRegistry.shared.finish(reviewKey)
                    if notifyPerReview && !wasStopped {
                        NotificationManagerFactory.makeShared().sendPRReviewFailedNotification(prNumber: prNumber, error: errorMsg)
                    }
                    onComplete?(.failure(error))
                }
            }
        }
        if !started { onComplete?(.failure(ReviewGateError.alreadyRunning)) }
    }
}

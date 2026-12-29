import Foundation

/// Orchestrates single-pass or parallel multi-agent PR review execution.
///
/// For single-pass: runs one Process with the full prompt (existing behavior).
/// For parallel: spawns one Process per enabled focus area via TaskGroup, then merges results.
enum MultiAgentReviewOrchestrator {

    /// Execute a PR review, choosing single-pass or parallel based on strategy + PR size.
    ///
    /// - Parameters:
    ///   - prURL: The GitHub PR URL
    ///   - prNumber: The PR number
    ///   - repoPath: The GitHub repo path (e.g., "owner/repo-name")
    ///   - preset: The review preset to use
    ///   - feedbackSection: Optional feedback from past rejected recommendations
    ///   - provider: The review provider (Claude Code, Codex, etc.)
    ///   - executablePath: Path to the provider's CLI executable
    ///   - codeContext: Local checkout and pre-fetched diff; agents run inside the checkout when present
    ///   - onEvent: Callback for structured progress events (called on arbitrary threads)
    /// - Returns: The merged review output string, or an error
    static func execute(
        prURL: URL,
        prNumber: String,
        repoPath: String,
        preset: ReviewPreset,
        feedbackSection: String?,
        provider: PRReviewProvider,
        executablePath: URL?,
        codeContext: ReviewCodeContext? = nil,
        prSize: PRSize? = nil,
        tierOverride: ReviewTier? = nil,
        severityScheme: SeverityScheme = .standard,
        agentContext: ReviewAgentContextConfiguration = ReviewAgentContextSettings.configuration(),
        /// Effort chosen when this review was started, outranking the repository and the tier
        effortOverride: String? = nil,
        /// The repository's risk globs; a PR that touches one is never reviewed below the risk minimum
        riskPaths: [String] = [],
        onEvent: @Sendable @escaping (ReviewProgressEvent) -> Void
    ) async -> Result<ReviewRunResult, Error> {
        var preset = preset
        var tierOverride = tierOverride
        var effortOverride = effortOverride

        // Size decides the tier; the caller usually already has it from the PR head
        let fetchedSize = prSize == nil ? await PRSizeFetcher.fetchSize(prNumber: prNumber, repoPath: repoPath) : nil
        let size = prSize ?? fetchedSize
        func makePlan() -> ReviewPlan {
            ReviewTiering.plan(
                strategy: preset.reviewStrategy,
                lines: size?.totalChangedLines,
                files: codeContext?.changedFiles.count ?? 0,
                enabledAreas: preset.enabledFocusAreas,
                thresholds: preset.resolvedTierThresholds,
                model: { preset.model(for: $0, provider: provider.type) },
                forcedTier: tierOverride
            )
        }
        var plan = makePlan()
        // A risk path outranks the chosen configuration, the watcher's Quick included, and says so.
        // The log names the glob from Settings, not the file that matched it.
        var riskNote: String?
        if let pattern = ReviewTiering.riskPattern(changedFiles: codeContext?.changedFiles ?? [], patterns: riskPaths) {
            preset.enabledFocusAreas.insert(.security)
            if let raised = ReviewTiering.tierRaisedForRisk(plan.tier) { tierOverride = raised }
            plan = makePlan()
            let effort = ReviewEffortSettings.effort(
                for: plan.tier, repoPath: repoPath, reviewOverride: effortOverride, presetEffort: preset.effort
            )
            if let raised = ReviewTiering.effortRaisedForRisk(effort) { effortOverride = raised }
            riskNote = "Risk path \(pattern) is touched: reviewed at \(ReviewTiering.riskMinimumTier.displayName) or above, "
                + "\(ReviewEffortSettings.label(for: ReviewTiering.riskMinimumEffort)) effort or above, security on"
        }
        onEvent(.log(plan.summary + (tierOverride == nil ? "" : " (tier forced)")))
        if let riskNote { onEvent(.log(riskNote)) }
        provider.reviewEnvironmentSummaries(repoPath: repoPath, agentContext: agentContext)
            .forEach { onEvent(.log($0)) }

#if FIXTURE_RUNTIME
        // Fixture binary only (compiled out of production): canned review output
        // through the normal event channel. Tier/model/budget planning above stays
        // real; no process is spawned.
        if fixtureContext?.isActive == true,
           let fakeResult = FixtureReviewEngine.runFakeReview(
               prNumber: prNumber,
               repoPath: repoPath,
               plan: plan,
               model: preset.resolvedSinglePassModel(for: provider.type),
               onEvent: onEvent
           ) {
            return .success(fakeResult)
        }
#endif

        let reviewKey = ReviewProcessRegistry.key(prNumber: prNumber, repoPath: repoPath)
        // Do NOT defer finish here. The caller (HeadlessPRReview) owns the full lifecycle
        // through saving/finalization. It will call finish after the save completes.

        if plan.groups.count > 1 {
            return await executeParallel(
                prURL: prURL,
                repoPath: repoPath,
                effortOverride: effortOverride,
                preset: preset,
                feedbackSection: feedbackSection,
                provider: provider,
                executablePath: executablePath,
                codeContext: codeContext,
                plan: plan,
                reviewKey: reviewKey,
                severityScheme: severityScheme,
                agentContext: agentContext,
                onEvent: onEvent
            )
        } else {
            return await executeSinglePass(
                prURL: prURL,
                repoPath: repoPath,
                effortOverride: effortOverride,
                preset: preset,
                feedbackSection: feedbackSection,
                provider: provider,
                executablePath: executablePath,
                codeContext: codeContext,
                plan: plan,
                reviewKey: reviewKey,
                severityScheme: severityScheme,
                agentContext: agentContext,
                onEvent: onEvent
            )
        }
    }

    // MARK: - Single-Pass

    /// Run one agent with the full prompt (existing behavior)
    private static func executeSinglePass(
        prURL: URL,
        repoPath: String,
        effortOverride: String?,
        preset: ReviewPreset,
        feedbackSection: String?,
        provider: PRReviewProvider,
        executablePath: URL?,
        codeContext: ReviewCodeContext?,
        plan: ReviewPlan,
        reviewKey: String,
        severityScheme: SeverityScheme,
        agentContext: ReviewAgentContextConfiguration,
        onEvent: @Sendable @escaping (ReviewProgressEvent) -> Void
    ) async -> Result<ReviewRunResult, Error> {
        onEvent(.phase(.singlePass))

        let prompt = PRReviewPromptBuilder.buildPrompt(prURL: prURL, preset: preset, feedbackSection: feedbackSection, codeContext: codeContext, toolBudget: plan.toolBudget, severityScheme: severityScheme)
        let model = preset.resolvedSinglePassModel(for: provider.type)
        if let flag = ReviewModelSettings.flagValue(model) {
            onEvent(.log("Model: \(ReviewModelSettings.label(for: flag, provider: provider.type))"))
        }
        let effort = ReviewEffortSettings.effort(for: plan.tier, repoPath: repoPath, reviewOverride: effortOverride, presetEffort: preset.effort)
        onEvent(.effort(ReviewEffortSettings.label(for: effort)))
        if let flag = ReviewEffortSettings.flagValue(effort) {
            onEvent(.log("Effort: \(ReviewEffortSettings.label(for: flag))"))
        }
        let request = ReviewProviderRequest(
            operation: .review,
            prURL: prURL,
            prompt: prompt,
            model: ReviewModelSettings.flagValue(model),
            effort: ReviewEffortSettings.flagValue(effort),
            agentContext: agentContext
        )

        var outcome = await ReviewProviderFunctionality.run(
            provider: provider,
            request: request,
            executablePath: executablePath,
            workingDirectory: codeContext?.workingDirectory,
            repoPath: repoPath,
            reviewKey: reviewKey,
            onOutput: { text in onEvent(.output(text)) },
            onToolCall: { call in onEvent(.toolCall(nil, call)) },
            onUsage: { usage in onEvent(.usage(nil, usage)) },
            onSession: { id in onEvent(.session(id: id, workingDirectory: codeContext?.workingDirectory)) }
        )
        // One retry for a server-side hiccup; never for a Stop or a hard CLI error
        if case .failure(let error) = outcome,
           ReviewRetryPolicy.shouldRetry(after: error, isCancelled: ReviewProcessRegistry.shared.isCancelled(reviewKey)) {
            onEvent(.log("Retrying after a transient API error: \(error.localizedDescription)"))
            outcome = await ReviewProviderFunctionality.run(
                provider: provider,
                request: request,
                executablePath: executablePath,
                workingDirectory: codeContext?.workingDirectory,
                repoPath: repoPath,
                reviewKey: reviewKey,
                onOutput: { text in onEvent(.output(text)) },
                onToolCall: { call in onEvent(.toolCall(nil, call)) },
                onUsage: { usage in onEvent(.usage(nil, usage)) },
                onSession: { id in onEvent(.session(id: id, workingDirectory: codeContext?.workingDirectory)) }
            )
        }
        switch outcome {
        case .failure(let error):
            return .failure(error)
        case .success(let output):
            // The agent's own summary is kept for later passes and removed from the review text
            let summary = ContextSummaryParser.extract(from: output.text)
            let context = ReviewAgentContext(label: "Single agent", leadArea: nil, model: model, sessionId: output.sessionId, summary: summary ?? "")
            let text = ReviewMerger.keepingUnreadableFindings(
                in: ContextSummaryParser.strip(from: output.text), heading: "The review's", scheme: severityScheme)
            return .success(ReviewRunResult(
                output: text,
                agentContexts: [context],
                plan: plan
            ))
        }
    }

    // MARK: - Parallel

    /// Spawn one agent per group, collect results, merge
    private static func executeParallel(
        prURL: URL,
        repoPath: String,
        effortOverride: String?,
        preset: ReviewPreset,
        feedbackSection: String?,
        provider: PRReviewProvider,
        executablePath: URL?,
        codeContext: ReviewCodeContext?,
        plan: ReviewPlan,
        reviewKey: String,
        severityScheme: SeverityScheme,
        agentContext: ReviewAgentContextConfiguration,
        onEvent: @Sendable @escaping (ReviewProgressEvent) -> Void
    ) async -> Result<ReviewRunResult, Error> {
        let groups = plan.groups
        let toolBudget = plan.toolBudget
        guard !groups.isEmpty else {
            return .failure(OrchestratorError.noFocusAreas)
        }
        let focusAreas = groups.map(\.lead)

        onEvent(.phase(.runningAgents(total: groups.count)))
        let modelSummary = groups
            .map { "\($0.displayName) → \(ReviewModelSettings.label(for: $0.model, provider: provider.type))" }
            .joined(separator: "; ")
        onEvent(.log("Agents: \(modelSummary)"))
        let effort = ReviewEffortSettings.effort(for: plan.tier, repoPath: repoPath, reviewOverride: effortOverride, presetEffort: preset.effort)
        onEvent(.effort(ReviewEffortSettings.label(for: effort)))
        if let flag = ReviewEffortSettings.flagValue(effort) {
            onEvent(.log("Effort: \(ReviewEffortSettings.label(for: flag))"))
        }

        // Run all agents in parallel; each is identified by its lead area
        let results = await withTaskGroup(of: FocusAreaAgentResult.self, returning: [FocusAreaAgentResult].self) { taskGroup in
            for agent in groups {
                let area = agent.lead
                taskGroup.addTask {
                    onEvent(.agentStarted(area))

                    let prompt = PRReviewPromptBuilder.buildGroupPrompt(
                        prURL: prURL,
                        group: agent,
                        preset: preset,
                        feedbackSection: feedbackSection,
                        codeContext: codeContext,
                        toolBudget: toolBudget,
                        severityScheme: severityScheme
                    )
                    let request = ReviewProviderRequest(
                        operation: .review,
                        prURL: prURL,
                        prompt: prompt,
                        model: ReviewModelSettings.flagValue(agent.model),
                        effort: ReviewEffortSettings.flagValue(effort),
                        agentContext: agentContext
                    )

                    var processResult = await ReviewProviderFunctionality.run(
                        provider: provider,
                        request: request,
                        executablePath: executablePath,
                        workingDirectory: codeContext?.workingDirectory,
                        repoPath: repoPath,
                        reviewKey: reviewKey,
                        onOutput: { text in onEvent(.agentOutput(area, text)) },
                        onToolCall: { call in onEvent(.toolCall(area, call)) },
                        onUsage: { usage in onEvent(.usage(area, usage)) },
                        onSession: { id in onEvent(.session(id: id, workingDirectory: codeContext?.workingDirectory)) }
                    )
                    // One retry for a server-side hiccup; never for a Stop or a hard CLI error
                    if case .failure(let error) = processResult,
                       ReviewRetryPolicy.shouldRetry(after: error, isCancelled: ReviewProcessRegistry.shared.isCancelled(reviewKey)) {
                        onEvent(.log("Retrying \(agent.displayName) after a transient API error: \(error.localizedDescription)"))
                        processResult = await ReviewProviderFunctionality.run(
                            provider: provider,
                            request: request,
                            executablePath: executablePath,
                            workingDirectory: codeContext?.workingDirectory,
                            repoPath: repoPath,
                            reviewKey: reviewKey,
                            onOutput: { text in onEvent(.agentOutput(area, text)) },
                            onToolCall: { call in onEvent(.toolCall(area, call)) },
                            onUsage: { usage in onEvent(.usage(area, usage)) },
                            onSession: { id in onEvent(.session(id: id, workingDirectory: codeContext?.workingDirectory)) }
                        )
                    }

                    switch processResult {
                    case .success(let output):
                        let outcome = RecommendationParser.parseDetailed(from: output.text, scheme: severityScheme)
                        onEvent(.agentFinished(area, recommendations: outcome.recommendations.count))
                        var result = FocusAreaAgentResult(
                            focusArea: area,
                            output: output.text,
                            recommendations: outcome.recommendations,
                            error: nil,
                            sectionTitle: agent.displayName,
                            sessionId: output.sessionId
                        )
                        if let diagnostic = outcome.diagnostic, diagnostic.isDataLossRisk {
                            result.malformedRecommendationsBlock = diagnostic
                            let reason = diagnostic.debugDescription
                            onEvent(.log("\(agent.displayName): <recommendations> block was not fully readable; "
                                         + "keeping its raw text: \(reason)"))
                        }
                        return result
                    case .failure(let error):
                        onEvent(.agentFailed(area, message: error.localizedDescription))
                        return FocusAreaAgentResult(
                            focusArea: area,
                            output: nil,
                            recommendations: [],
                            error: error,
                            sectionTitle: agent.displayName
                        )
                    }
                }
            }

            var collected: [FocusAreaAgentResult] = []
            for await result in taskGroup {
                collected.append(result)
            }
            // Return in stable focus area order
            return collected.sorted { a, b in
                let aIndex = focusAreas.firstIndex(of: a.focusArea) ?? Int.max
                let bIndex = focusAreas.firstIndex(of: b.focusArea) ?? Int.max
                return aIndex < bIndex
            }
        }

        if ReviewProcessRegistry.shared.isCancelled(reviewKey) {
            return .failure(OrchestratorError.cancelled)
        }

        onEvent(.phase(.merging))
        onEvent(.log("Merging results from \(results.filter(\.succeeded).count) agents"))

        let mergePlan: ReviewMergePlan
        switch ReviewMerger.prepare(results) {
        case .failure(let error): return .failure(error)
        case .success(let prepared): mergePlan = prepared
        }

        var recommendations = mergePlan.recommendations
        // Final pass: the configured provider spots duplicates the word-overlap heuristics miss.
        // It is read-only and only runs when two findings share a file.
        if provider.capabilities.contains(.duplicateCheck),
           ReviewDedupSettings.useModelPass,
           !SemanticDeduplicator.candidateGroups(recommendations).isEmpty {
            onEvent(.phase(.deduplicating))
            let dedupModel = ReviewDedupSettings.model(for: provider.type)
            onEvent(.log("Checking \(recommendations.count) findings for duplicates with \(provider.name) · \(ReviewModelSettings.label(for: dedupModel, provider: provider.type))"))
            let outcome = await SemanticDeduplicator.run(
                recommendations,
                provider: provider,
                executablePath: executablePath,
                reviewKey: reviewKey,
                repoPath: repoPath,
                model: dedupModel
            )
            if ReviewProcessRegistry.shared.isCancelled(reviewKey) {
                return .failure(OrchestratorError.cancelled)
            }
            if let usage = outcome.usage { onEvent(.usage(nil, usage)) }
            if let note = outcome.note {
                onEvent(.log("Duplicate check kept the heuristic result: \(note)"))
            } else {
                onEvent(.log("Duplicate check merged \(outcome.mergedCount) finding\(outcome.mergedCount == 1 ? "" : "s"); \(outcome.recommendations.count) remain"))
            }
            recommendations = outcome.recommendations
        }

        // Each agent's context summary, for the pack saved next to the review
        let agentContexts = results.compactMap { result -> ReviewAgentContext? in
            guard result.succeeded, let output = result.output else { return nil }
            return ReviewAgentContext(
                label: result.heading,
                leadArea: result.focusArea,
                model: groups.first { $0.lead == result.focusArea }?.model ?? "",
                sessionId: result.sessionId,
                summary: ContextSummaryParser.extract(from: output) ?? ""
            )
        }

        return .success(ReviewRunResult(
            output: ReviewMerger.assemble(mergePlan, recommendations: recommendations),
            agentContexts: agentContexts,
            plan: plan
        ))
    }

}

// MARK: - Process Registry

/// Tracks the CLI processes of running reviews so they can be stopped from the UI.
/// Keyed by "\(prNumber)-\(repoPath)", the same key the store uses.
final class ReviewProcessRegistry: @unchecked Sendable {
    static let shared = ReviewProcessRegistry()

    private let lock = NSLock()
    private var processes: [String: [Process]] = [:]
    private var apiTasks: [String: [UUID: URLSessionTask]] = [:]
    private var cancelled: Set<String> = []
    private var ownedTasks: [String: [UUID: Task<Void, Never>]] = [:]

    func registerOwnedTask(_ task: Task<Void, Never>, id: UUID, for key: String) {
        lock.withLock { ownedTasks[key, default: [:]][id] = task }
    }

    func unregisterOwnedTask(id: UUID, for key: String) {
        lock.withLock {
            ownedTasks[key]?[id] = nil
            if ownedTasks[key]?.isEmpty == true { ownedTasks[key] = nil }
        }
    }

    static func key(prNumber: String, repoPath: String) -> String {
        "\(prNumber)-\(repoPath)"
    }

    /// Remember a process for a review; the review must call `unregister` when it exits
    func register(_ process: Process, for key: String) {
        lock.lock(); defer { lock.unlock() }
        processes[key, default: []].append(process)
    }

    func unregister(_ process: Process, for key: String) {
        lock.lock(); defer { lock.unlock() }
        processes[key]?.removeAll { $0 === process }
        if processes[key]?.isEmpty == true { processes.removeValue(forKey: key) }
    }

    /// Register API work so Stop and watcher de-duplication cover non-CLI providers too.
    func register(_ task: URLSessionTask, id: UUID, for key: String) {
        lock.lock()
        let shouldCancel = cancelled.contains(key)
        if !shouldCancel { apiTasks[key, default: [:]][id] = task }
        lock.unlock()
        if shouldCancel { task.cancel() }
    }

    func unregister(_ id: UUID, for key: String) {
        lock.lock(); defer { lock.unlock() }
        apiTasks[key]?.removeValue(forKey: id)
        if apiTasks[key]?.isEmpty == true { apiTasks.removeValue(forKey: key) }
    }

    /// Whether the review has been asked to stop; cleared by `finish`
    func isCancelled(_ key: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled.contains(key)
    }

    /// Forget the cancelled flag once the review has fully wound down
    func finish(_ key: String) {
        lock.lock(); defer { lock.unlock() }
        cancelled.remove(key)
        processes.removeValue(forKey: key)
    }

    /// Whether the review has a process, API request or app-owned task, which covers
    /// preparation before any provider process starts
    func isRunning(prNumber: String, repoPath: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let key = Self.key(prNumber: prNumber, repoPath: repoPath)
        return !(processes[key]?.isEmpty ?? true) || !(apiTasks[key]?.isEmpty ?? true)
            || !(ownedTasks[key]?.isEmpty ?? true)
    }

    /// Stop every process of a review: SIGTERM now, SIGKILL for anything still alive after a grace period
    func cancel(prNumber: String, repoPath: String) {
        let key = Self.key(prNumber: prNumber, repoPath: repoPath)
        lock.lock()
        cancelled.insert(key)
        let running = processes[key] ?? []
        let runningAPITasks = Array(apiTasks[key]?.values ?? Dictionary<UUID, URLSessionTask>().values)
        let runningTasks = Array(ownedTasks[key]?.values ?? Dictionary<UUID, Task<Void, Never>>().values)
        lock.unlock()

        runningTasks.forEach { $0.cancel() }
        runningAPITasks.forEach { $0.cancel() }

        let signalled = running.filter(\.isRunning)
        signalled.forEach { $0.terminateGroup() }
        // Escalate for processes that ignore SIGTERM (the Claude CLI sometimes does), and for
        // children of a process that exited but still hold its output pipes
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            signalled.forEach { $0.killGroup() }
        }
    }
}

// MARK: - Results

/// A finished review: the markdown to save plus what each agent learned, for the context pack
struct ReviewRunResult: Sendable {
    let output: String
    let agentContexts: [ReviewAgentContext]
    let plan: ReviewPlan
}

// MARK: - Errors

extension OrchestratorError {
    /// Server-side failures worth one more attempt: API errors, overloads, 5xx. Stops, max turns,
    /// budget exhaustion and process exit codes are not.
    static func isTransient(_ error: Error) -> Bool {
        guard case .providerReportedError(let message)? = error as? OrchestratorError else { return false }
        let text = message.lowercased()
        if text.contains("max turns") || text.contains("budget") || text.contains("stopped by user") { return false }
        let markers = ["api error", "overloaded", "unexpected error", "internal server error", "rate limit",
                       "temporarily unavailable", "timed out", "timeout", "connection", " 500", " 502", " 503", " 504", " 529"]
        return markers.contains { text.contains($0) }
    }
}

/// Whether a failed provider run gets one more attempt. A transient server error is worth a single
/// retry; a Stop, a hard CLI error or a review the user cancelled is not. Kept apart from the call
/// site so the bound and the classification can be asserted without running a provider.
enum ReviewRetryPolicy {
    static func shouldRetry(after error: Error, isCancelled: Bool) -> Bool {
        !isCancelled && OrchestratorError.isTransient(error)
    }
}

enum OrchestratorError: LocalizedError {
    case noFocusAreas
    case processExitedWithStatus(Int)
    case emptyProviderResponse
    /// Stopped from the UI
    case cancelled
    /// The provider's final result event was flagged as an error
    case providerReportedError(String)

    var errorDescription: String? {
        switch self {
        case .noFocusAreas:
            return "No focus areas enabled in the preset"
        case .processExitedWithStatus(let code):
            return "Process exited with status \(code)"
        case .emptyProviderResponse:
            return "The provider finished without returning review notes. Progress output was not saved as review content."
        case .cancelled:
            return "Stopped by user"
        case .providerReportedError(let message):
            return message.isEmpty ? "The review provider reported an error" : message
        }
    }
}

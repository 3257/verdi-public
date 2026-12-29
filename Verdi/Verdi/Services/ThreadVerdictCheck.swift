import Foundation
import Observation

/// Gives a verdict to every unresolved inline thread a review left without one, so the approve
/// bar never rests on a thread nobody checked. One agent reads the reviewed commit, as an
/// investigation does, and answers with the review's own `<thread_status>` block. It runs after a
/// review that left threads unchecked, and on request for reviews saved before verdicts were asked.
@MainActor
@Observable
final class ThreadVerdictCheck {
    static let shared = ThreadVerdictCheck()

    private(set) var running: Set<UUID> = []
    private(set) var failures: [UUID: String] = [:]

    func isRunning(_ reviewId: UUID) -> Bool { running.contains(reviewId) }

    nonisolated static func processNumber(prNumber: String, reviewId: UUID) -> String {
        "\(prNumber)#threads-\(reviewId.uuidString.prefix(8))"
    }

    /// Unresolved threads in the review's snapshot that have no verdict yet
    nonisolated static func unchecked(in review: ReviewedPR) -> [ReviewConversationThread] {
        let checked = Set((review.threadStatuses ?? []).map(\.id))
        return (review.conversation?.unresolvedInlineThreads ?? []).filter { !checked.contains($0.id) }
    }

    /// Three calls per thread up to a ceiling, like a verification bundle
    nonisolated static func toolBudget(threadCount: Int) -> Int {
        min(30, max(1, threadCount) * 3)
    }

    /// Verdicts for the threads asked about only; an id the agent made up is dropped
    nonisolated static func verdicts(in output: String,
                                     for threads: [ReviewConversationThread]) -> [FindingStatusEntry]? {
        let asked = Set(threads.map(\.id))
        return FindingStatusParser.parse(
            from: output, openTag: FindingStatusParser.threadOpenTag, closeTag: FindingStatusParser.threadCloseTag
        )?.filter { asked.contains($0.id) }
    }

    func stop(_ review: ReviewedPR) {
        ReviewProcessRegistry.shared.cancel(
            prNumber: Self.processNumber(prNumber: review.prNumber, reviewId: review.id), repoPath: review.repoPath
        )
    }

    func start(_ review: ReviewedPR, store: ReviewedPRStore) {
        let threads = Self.unchecked(in: review)
        guard !threads.isEmpty, !running.contains(review.id) else { return }
        let provider = PRReviewProviderManager.shared.provider(forRepoPath: review.repoPath)
        guard provider.transport == .api || provider.cliExecutablePath != nil else {
            failures[review.id] = "\(provider.name) not found. Install it or add it to PATH."
            return
        }
        let pack = store.contextPack(for: review)
        guard let reviewedSha = review.commitSha ?? pack?.headSha, let mergeBase = pack?.mergeBaseSha,
              !reviewedSha.isEmpty, !mergeBase.isEmpty else {
            failures[review.id] = "This review has no saved commit comparison. Run a new review to check its threads."
            return
        }
        let repository = ConfigurationStore.shared.repository(forPath: review.repoPath)
        let job = Job(
            review: review, threads: threads, provider: provider, repository: repository,
            settings: FindingVerificationSettings.load(for: provider.type, repository: repository),
            agentContext: provider.resolvedAgentContext(
                ReviewAgentContextSettings.configuration(for: repository?.reviewGuidance)
            ).configuration,
            useWorktrees: ReviewWorktreeSettings.useWorktrees,
            reviewKey: ReviewProcessRegistry.key(
                prNumber: Self.processNumber(prNumber: review.prNumber, reviewId: review.id), repoPath: review.repoPath
            ),
            head: HeadlessPRReview.PRHead(
                headRefOid: reviewedSha, headRefName: "reviewed-\(reviewedSha.prefix(7))",
                baseRefName: pack?.baseBranch ?? "", title: review.prTitle, url: review.prURL.absoluteString,
                additions: nil, deletions: nil
            ),
            mergeBase: mergeBase
        )
        running.insert(review.id)
        failures[review.id] = nil
        ReviewSessionTasks.shared.start(key: job.reviewKey) {
            let outcome = await job.run()
            await MainActor.run { self.finish(job, outcome: outcome, store: store) }
        }
    }

    private struct JobOutcome: Sendable {
        var result: Result<ProviderExecutionOutput, Error>?
        var loadedCommit: Bool
        var wasStopped: Bool
    }

    /// Everything one check needs, captured on the main actor before it leaves it
    private struct Job: Sendable {
        let review: ReviewedPR
        let threads: [ReviewConversationThread]
        let provider: PRReviewProvider
        let repository: ConfiguredRepository?
        let settings: FindingVerificationSettings
        let agentContext: ReviewAgentContextConfiguration
        let useWorktrees: Bool
        let reviewKey: String
        let head: HeadlessPRReview.PRHead
        let mergeBase: String

        /// Checks out the reviewed commit, runs one agent, and gives the checkout back
        func run() async -> JobOutcome {
            let localClone = useWorktrees ? repository.flatMap { LocalCloneLocator.resolve(for: $0) } : nil
            var prepared = await ReviewContextPreparation.prepare(
                prNumber: review.prNumber, repoPath: review.repoPath, prURL: review.prURL, prTitle: review.prTitle,
                head: head, localClone: localClone, pinnedMergeBase: mergeBase, preferredPath: nil, onEvent: { _ in }
            )
            var result: Result<ProviderExecutionOutput, Error>?
            if prepared.context != nil, !ReviewProcessRegistry.shared.isCancelled(reviewKey) {
                let guidance = await ReviewGuidanceLoader.load(
                    repository?.reviewGuidance, context: prepared.context, repoPath: review.repoPath
                )
                prepared.context?.guidance = guidance
                let guarded = await ReviewContextPreparation.guardingInstructions(
                    agentContext, context: prepared.context, provider: provider
                )
                let prompt = PRReviewPromptBuilder.buildThreadCheckPrompt(
                    threads: threads, codeContext: prepared.context,
                    toolBudget: ThreadVerdictCheck.toolBudget(threadCount: threads.count)
                )
                result = await ReviewProviderFunctionality.run(
                    provider: provider,
                    request: FindingVerificationPolicy.request(
                        operation: .review, prURL: review.prURL, prompt: prompt, settings: settings,
                        agentContext: guarded.configuration
                    ),
                    executablePath: provider.cliExecutablePath, workingDirectory: prepared.context?.workingDirectory,
                    repoPath: review.repoPath, reviewKey: reviewKey,
                    onOutput: { _ in }, onToolCall: { _ in }, onUsage: { _ in }, allowModelFallback: true
                )
            }
            let wasStopped = ReviewProcessRegistry.shared.isCancelled(reviewKey)
            ReviewProcessRegistry.shared.finish(reviewKey)
            if let lease = prepared.lease, let localClone {
                await ReviewWorktreePool.shared.release(lease, clonePath: localClone.path.path)
            }
            if let tempDirectory = prepared.tempDirectory {
                try? FileManager.default.removeItem(at: tempDirectory)
            }
            return JobOutcome(result: result, loadedCommit: prepared.context != nil, wasStopped: wasStopped)
        }
    }

    private func finish(_ job: Job, outcome: JobOutcome, store: ReviewedPRStore) {
        let review = job.review, threads = job.threads
        running.remove(review.id)
        guard !outcome.wasStopped else { return }
        switch outcome.result {
        case nil:
            failures[review.id] = outcome.loadedCommit ? "The thread check did not start."
                : "Could not load the reviewed commit. Check repository access and try again."
        case .failure(let error):
            failures[review.id] = "The thread check failed: \(error.localizedDescription)"
        case .success(let output):
            guard let verdicts = Self.verdicts(in: output.text, for: threads), !verdicts.isEmpty else {
                failures[review.id] = "The thread check returned no readable verdicts."
                return
            }
            store.addThreadStatuses(verdicts, reviewId: review.id)
            if verdicts.count < threads.count {
                failures[review.id] = "The thread check skipped \(threads.count - verdicts.count) of "
                    + "\(threads.count) threads. Check again to retry them."
            }
        }
    }
}

extension ReviewedPRStore {
    /// Verdicts from a thread check join the review's own; a thread already judged keeps its verdict
    func addThreadStatuses(_ statuses: [FindingStatusEntry], reviewId: UUID) {
        guard let index = reviewedPRs.firstIndex(where: { $0.id == reviewId }) else { return }
        var merged = reviewedPRs[index].threadStatuses ?? []
        let known = Set(merged.map(\.id))
        merged += statuses.filter { !known.contains($0.id) }
        guard merged.count != reviewedPRs[index].threadStatuses?.count else { return }
        reviewedPRs[index].threadStatuses = merged
        saveReviews()
    }
}

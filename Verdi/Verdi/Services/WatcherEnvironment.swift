import AppKit
import Foundation

/// Everything the watcher loop needs from the outside world. Production uses the system
/// environment; tests inject a controllable clock, calendar, waiter, foreground state, preference
/// suite, repository list, GitHub/readiness probes, review runner and storage, so scheduling and
/// queue orchestration can be asserted without sleeping, starting `gh` or a provider, using the
/// desktop session, or touching the developer's stores.
///
/// The watcher is `@MainActor`; implementations are too, so no synchronization is required.
@MainActor
protocol WatcherEnvironment: AnyObject {
    /// Current time, honouring the fixture clock in the fixture binary.
    var now: Date { get }
    /// Calendar and timezone used for duty-day and midnight decisions.
    var calendar: Calendar { get }
    /// Whether the app is frontmost, so a check can skip a banner the user would already see.
    var isAppActive: Bool { get }
    /// Cancellation-aware wait. Implementations must not busy-spin.
    func wait(for duration: TimeInterval) async
    /// Preference suite the watcher reads and writes (duty days, interval, pause, gates).
    var defaults: UserDefaults { get }
    /// The last-visit mark that separates "new since your last visit" items from old ones.
    var lastVisit: Date? { get set }

    /// Repositories currently eligible for a check: enabled, GitHub and watched.
    func watchedRepositories() -> [ConfiguredRepository]
    /// Whether a repository is still enabled and watched when its queued review comes up.
    func isRepositoryActive(id: UUID) -> Bool

    /// External operations used during a check. Defaults below preserve the production behavior;
    /// injected environments replace them with deterministic fixture responses.
    func currentIdentity(repoPath: String) async -> GitHubIdentity?
    func listPullRequests(repoPath: String, query: ParsedQuery) async throws -> [WorkItem]
    func readinessReport(repoPath: String, prNumber: String, ignoringThreadsBy login: String?) async -> PRReadinessReport?
    func isReviewRunning(prNumber: String, repoPath: String) -> Bool
    /// Whether the PR diff at `headSha` adds and removes the same lines as at `reviewedSha`.
    /// False when GitHub gave no answer, so the review runs.
    func prChangeIsSame(repoPath: String, prNumber: String, reviewedSha: String, headSha: String) async -> Bool
    /// Whether the account's approval still counts on GitHub; nil when GitHub gave no answer
    func approvalStands(repoPath: String, prNumber: String, login: String) async -> Bool?
    func runQueuedReview(item: WorkItem, repo: ConfiguredRepository, prNumber: String,
                         incrementalFrom: ReviewedPR?, store: ReviewedPRStore) async -> Result<ReviewedPR, Error>

    /// Automatic posting for watched authors. `verifyFindings` returns the verdict per finding
    /// (absent when revalidation gave none); `postAutomaticReview` writes to GitHub and records
    /// what GitHub took.
    func verifyFindings(_ findings: [PRRecommendation], review: ReviewedPR,
                        store: ReviewedPRStore) async -> [UUID: InvestigationVerdict]
    /// Checks findings that already have a verdict once more and returns the verdicts then saved
    func recheckFindings(_ findings: [PRRecommendation], review: ReviewedPR,
                         store: ReviewedPRStore) async -> [UUID: InvestigationVerdict]
    func postAutomaticReview(_ findings: [PRRecommendation], verdict: GitHubService.ReviewVerdict, summary: String,
                             review: ReviewedPR, store: ReviewedPRStore) async -> ReviewPostingCoordinator.Outcome

    /// Writes one comment on the PR; returns the error text when GitHub refused it
    func postNotReadyComment(repoPath: String, prNumber: String, body: String) async -> String?

    /// Persisted journal and queue. The system environment writes off the main actor.
    func loadJournal() -> [WatcherEvent]
    func saveJournal(_ events: [WatcherEvent]) async
    func loadQueue() -> [QueuedWatchReview]
    func saveQueue(_ queue: [QueuedWatchReview]) async
}

extension WatcherEnvironment {
    func currentIdentity(repoPath: String) async -> GitHubIdentity? {
        await GitHubIdentityStore.currentOrRefresh(repoPath: repoPath)
    }

    func listPullRequests(repoPath: String, query: ParsedQuery) async throws -> [WorkItem] {
        let service = GitHubService(credentialStore: CredentialStoreProvider.shared, repoPath: repoPath)
        return try await service.listPRs(query: query)
    }

    func readinessReport(repoPath: String, prNumber: String, ignoringThreadsBy login: String?) async -> PRReadinessReport? {
        await PRReadinessChecker.fetch(repoPath: repoPath, prNumber: prNumber, ignoringThreadsBy: login)
    }

    func isReviewRunning(prNumber: String, repoPath: String) -> Bool {
        ReviewProcessRegistry.shared.isRunning(prNumber: prNumber, repoPath: repoPath)
    }

    func prChangeIsSame(repoPath: String, prNumber: String, reviewedSha: String, headSha: String) async -> Bool {
#if FIXTURE_RUNTIME
        if FixtureContext.shared?.isActive == true { return false }
#endif
        guard let head = await HeadlessPRReview.MetadataSource.live.head(prNumber, repoPath),
              head.headRefOid == headSha, !head.baseRefName.isEmpty else { return false }
        // Both from the merge base with the base branch, so each is the PR diff GitHub showed then
        async let reviewed = try? DiffFetcher.fetchDiff(repoPath: repoPath, baseSha: head.baseRefName, headSha: reviewedSha)
        async let current = try? DiffFetcher.fetchDiff(repoPath: repoPath, baseSha: head.baseRefName, headSha: headSha)
        guard let reviewedDiff = await reviewed, let currentDiff = await current else { return false }
        return DeltaDiff.sameOwnChange(reviewedDiff, currentDiff)
    }

    func approvalStands(repoPath: String, prNumber: String, login: String) async -> Bool? {
        guard let reviews = try? await GitHubService.fetchPRReviewStates(prNumber: prNumber, repoPath: repoPath) else {
            return nil
        }
        return ReviewApproval.standingApproval(in: reviews, login: login) != nil
    }

    func postNotReadyComment(repoPath: String, prNumber: String, body: String) async -> String? {
        do {
            try await GitHubService.postPRComment(prNumber: prNumber, body: body, repoPath: repoPath)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func runQueuedReview(item: WorkItem, repo: ConfiguredRepository, prNumber: String,
                         incrementalFrom: ReviewedPR?, store: ReviewedPRStore) async -> Result<ReviewedPR, Error> {
        let arguments = PRWatchSettings.reviewConfiguration(in: defaults).reviewArguments
        // A watched author's PR is reviewed whatever the size unless that is turned off; the usual
        // rule skips an oversized PR
        let unlimited = PRWatchSettings.authorsSkipSizeLimit(in: defaults)
            && PRWatchSettings.isWatchedAuthor(item.author, in: PRWatchSettings.watchedAuthors(in: defaults))
        let oversized: OversizedPolicy = unlimited ? .allow : .skip
        return await withCheckedContinuation { continuation in
            HeadlessPRReview.reviewPR(
                prURL: item.url, prNumber: prNumber, prTitle: item.title, author: item.author, repoPath: repo.repoPath,
                store: store, incrementalFrom: incrementalFrom, oversizedPolicy: oversized, readinessPolicy: .allow,
                tierOverride: arguments.tierOverride, effortOverride: arguments.effortOverride,
                presetId: arguments.presetId, notifyPerReview: false
            ) { result in
                continuation.resume(returning: result)
            }
        }
    }

    func verifyFindings(_ findings: [PRRecommendation], review: ReviewedPR,
                        store: ReviewedPRStore) async -> [UUID: InvestigationVerdict] {
        // A re-review carries verdicts over, and automatic revalidation may be running already
        let saved = savedVerdicts(of: findings, review: review, store: store)
        return await investigate(findings.filter { saved[$0.id] == nil }, awaiting: findings, review: review, store: store)
    }

    func recheckFindings(_ findings: [PRRecommendation], review: ReviewedPR,
                         store: ReviewedPRStore) async -> [UUID: InvestigationVerdict] {
        await investigate(findings, awaiting: findings, review: review, store: store)
    }

    private func savedVerdicts(of findings: [PRRecommendation], review: ReviewedPR,
                               store: ReviewedPRStore) -> [UUID: InvestigationVerdict] {
        let all = store.investigations(for: review)
        return Dictionary(uniqueKeysWithValues: findings.compactMap { finding in
            all[finding.id].map { (finding.id, $0.verdict) }
        })
    }

    private func investigate(_ toCheck: [PRRecommendation], awaiting findings: [PRRecommendation], review: ReviewedPR,
                             store: ReviewedPRStore) async -> [UUID: InvestigationVerdict] {
        let center = InvestigationCenter.shared
        let idle = toCheck.filter { !center.isRunning($0.id) }
        if !idle.isEmpty {
            HeadlessPRReview.investigateSelected(findings: idle, review: review, store: store)
        }
        // The check has no completion callback. Bounded, so a stuck run cannot hold the watcher.
        let deadline = Date(timeIntervalSinceNow: 30 * 60)
        while findings.contains(where: { center.isRunning($0.id) }), Date() < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
        }
        return savedVerdicts(of: findings, review: review, store: store)
    }

    func postAutomaticReview(_ findings: [PRRecommendation], verdict: GitHubService.ReviewVerdict, summary: String,
                             review: ReviewedPR, store: ReviewedPRStore) async -> ReviewPostingCoordinator.Outcome {
        await ReviewPostingCoordinator.live(for: review)
            .postAndRecord(findings, verdict: verdict, summary: summary, review: review, store: store)
    }
}

/// The real environment: system clock, current calendar, AppKit foreground state, real sleeps and
/// the shared configuration and stores. This is the only implementation the production target
/// compiles.
@MainActor
final class SystemWatcherEnvironment: WatcherEnvironment {
    var now: Date { FixedClock.now }
    var calendar: Calendar { .current }
    var isAppActive: Bool { NSApp.isActive }

    func wait(for duration: TimeInterval) async {
        try? await Task.sleep(for: .seconds(max(0, duration)))
    }

    var defaults: UserDefaults { .standard }

    var lastVisit: Date? {
        get { WatcherJournal.lastVisit }
        set { WatcherJournal.lastVisit = newValue }
    }

    func watchedRepositories() -> [ConfiguredRepository] {
        ConfigurationStore.shared.enabledRepositories.filter { $0.serviceType == .github && $0.isWatched }
    }

    func isRepositoryActive(id: UUID) -> Bool {
        ConfigurationStore.shared.repositories.contains { $0.id == id && $0.isEnabled && $0.isWatched }
    }

    func loadJournal() -> [WatcherEvent] { WatcherJournal.load() }
    func saveJournal(_ events: [WatcherEvent]) async {
        await Task.detached(priority: .utility) { WatcherJournal.save(events) }.value
    }
    func loadQueue() -> [QueuedWatchReview] { WatcherQueueStore.load() }
    func saveQueue(_ queue: [QueuedWatchReview]) async {
        await Task.detached(priority: .utility) { WatcherQueueStore.save(queue) }.value
    }
}

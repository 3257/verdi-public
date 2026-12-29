import Foundation

/// Status of a queued review
enum BatchReviewStatus: Equatable {
    case pending
    case inProgress
    case completed
    case failed(String)
    /// The app chose not to review it: too large, or not ready. Not a failure.
    case skipped(String)

    var isPending: Bool {
        if case .pending = self { return true }
        return false
    }

    var isInProgress: Bool {
        if case .inProgress = self { return true }
        return false
    }

    var isCompleted: Bool {
        if case .completed = self { return true }
        return false
    }

    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    var isSkipped: Bool {
        if case .skipped = self { return true }
        return false
    }

    /// Why the review did not run, for a row that shows a reason
    var reason: String? {
        switch self {
        case .failed(let message), .skipped(let message): message
        case .pending, .inProgress, .completed: nil
        }
    }

    var isFinished: Bool {
        isCompleted || isFailed || isSkipped
    }
}

/// A PR queued for batch review
struct QueuedReview: Identifiable, Equatable {
    let id: String  // prNumber-repoPath combination
    let prNumber: String
    let prTitle: String
    let prURL: URL
    let repoPath: String
    let author: String
    var status: BatchReviewStatus = .pending
    /// What the readiness check found, when that is why the review was skipped. Feeds the note
    /// to the author, the same text the watcher and the manual dialog offer.
    var readinessIssues: [String] = []
    /// The preset picked when the batch was started. Nil means the repository's default, or the
    /// one selected in Settings, exactly as a single review resolves it.
    var presetId: UUID?
    /// Whether an unready PR is skipped. A batch from a PR list checks; PRs the person ticked
    /// one by one, as from the clipboard, are reviewed whatever their readiness.
    var readinessPolicy: ReadinessPolicy = .skip
    /// The review started and then failed, so the store lists the failure. Without this the
    /// queue showed the same failure a second time once the store's row was dismissed.
    var failureShownByStore = false

    init(from workItem: WorkItem, presetId: UUID? = nil) {
        self.presetId = presetId
        self.prNumber = workItem.id.replacingOccurrences(of: "#", with: "")
        self.prTitle = workItem.title
        self.prURL = workItem.url
        // `enqueue` keeps only items that have one; this is the type being honest
        self.repoPath = workItem.repoPath ?? ""
        self.author = workItem.author
        self.id = "\(prNumber)-\(repoPath)"
    }

    init(prNumber: String, prTitle: String, prURL: URL, repoPath: String, author: String,
         readinessPolicy: ReadinessPolicy = .skip) {
        self.readinessPolicy = readinessPolicy
        self.prNumber = prNumber
        self.prTitle = prTitle
        self.prURL = prURL
        self.repoPath = repoPath
        self.author = author
        self.id = "\(prNumber)-\(repoPath)"
    }
}

/// What a waiting batch review keeps across a relaunch: enough to queue it again as it was asked
struct SavedBatchReview: Codable, Equatable, Sendable {
    let prNumber: String
    let prTitle: String
    let prURL: URL
    let repoPath: String
    let author: String
    let presetId: UUID?
    /// False for PRs ticked one by one, which are reviewed whatever their readiness
    let checksReadiness: Bool

    init(_ review: QueuedReview) {
        prNumber = review.prNumber
        prTitle = review.prTitle
        prURL = review.prURL
        repoPath = review.repoPath
        author = review.author
        presetId = review.presetId
        checksReadiness = review.readinessPolicy == .skip
    }

    var queued: QueuedReview {
        var review = QueuedReview(prNumber: prNumber, prTitle: prTitle, prURL: prURL, repoPath: repoPath,
                                  author: author, readinessPolicy: checksReadiness ? .skip : .allow)
        review.presetId = presetId
        return review
    }
}

/// Manages a queue of PR reviews to be executed sequentially
@MainActor
@Observable
final class BatchReviewQueue {
    /// The app's queue, shared by every window: reviews belong to the app, and one queue means
    /// one saved file. Its waiting reviews are saved so a quit or crash does not drop them.
    static let shared = BatchReviewQueue(
        storage: fixtureAwareStorage(subdirectory: "Verdi", filename: "batchReviewQueue.json"))
    static let schemaVersion: StorageSchema.Version = 1

    /// All reviews in the queue
    private(set) var queue: [QueuedReview] = [] {
        didSet { if queue.map(\.status) != oldValue.map(\.status) || queue.count != oldValue.count { persist() } }
    }

    /// Whether the queue is currently processing
    private(set) var isProcessing: Bool = false

    /// Flag to signal cancellation
    private var shouldCancel: Bool = false

    /// Runs one queued review. Injected so tests can drive scheduling, Stop and skip reasons
    /// without spawning a provider; production uses `defaultReviewRunner`.
    typealias ReviewRunner = @MainActor @Sendable (QueuedReview, ReviewedPRStore) async -> Result<Void, Error>

    private let reviewRunner: ReviewRunner
    /// App-wide ceiling override. Nil reads `BatchReviewSettings.concurrency` when processing
    /// starts, so a settings change between enqueue and run is still honoured.
    private let concurrencyOverride: Int?
    /// Per-repository ceiling override. Nil falls back to the repository's configured cap.
    private let repositoryConcurrencyOverride: ((String) -> Int)?
    /// Where waiting reviews are saved; nil keeps the queue in memory only
    private let storage: StorageProvider?
    private var didRestore = false

    init(
        reviewRunner: ReviewRunner? = nil,
        concurrencyLimit: Int? = nil,
        repositoryConcurrencyLimit: ((String) -> Int)? = nil,
        storage: StorageProvider? = nil
    ) {
        self.reviewRunner = reviewRunner ?? BatchReviewQueue.defaultReviewRunner
        self.concurrencyOverride = concurrencyLimit
        self.repositoryConcurrencyOverride = repositoryConcurrencyLimit
        self.storage = storage
    }

    /// Queue again the reviews that were waiting when the app last quit, once per launch.
    /// Only waiting ones are saved: a running review comes back through the interrupted-review
    /// offer, and queuing it here as well would start a second, fresh review of the same PR.
    func restore(store: ReviewedPRStore) {
        guard !didRestore, let storage else { return }
        didRestore = true
        guard let data = try? storage.load(),
              let saved = try? StorageSchema.decode([SavedBatchReview].self, from: data, version: Self.schemaVersion),
              !saved.isEmpty
        else { return }
        enqueue(reviews: saved.map(\.queued), store: store)
    }

    /// Small and written only when a review is added or changes state, so on the main actor
    private func persist() {
        guard let storage else { return }
        let waiting = queue.filter(\.status.isPending).map(SavedBatchReview.init)
        do {
            try storage.save(try StorageSchema.encode(waiting, version: Self.schemaVersion))
        } catch {
            Logger.error("BatchReview", "Could not save the waiting reviews",
                         context: ["detail": error.localizedDescription])
        }
    }

    /// Count of pending reviews
    var pendingCount: Int {
        queue.filter { $0.status.isPending }.count
    }

    /// Count of in-progress reviews
    var inProgressCount: Int {
        queue.filter { $0.status.isInProgress }.count
    }

    /// Count of completed reviews
    var completedCount: Int {
        queue.filter { $0.status.isCompleted }.count
    }

    /// Count of failed reviews
    var failedCount: Int {
        queue.filter { $0.status.isFailed }.count
    }

    /// Count of reviews the app chose not to run
    var skippedCount: Int {
        queue.filter { $0.status.isSkipped }.count
    }

    /// "3 reviewed · 2 skipped · 1 failed", omitting what did not happen
    var outcomeSummary: String {
        var parts = ["\(completedCount) reviewed"]
        if skippedCount > 0 { parts.append("\(skippedCount) skipped") }
        if failedCount > 0 { parts.append("\(failedCount) failed") }
        return parts.joined(separator: " · ")
    }

    /// Count of finished reviews (completed + failed)
    var finishedCount: Int {
        queue.filter { $0.status.isFinished }.count
    }

    /// Total count of reviews in queue
    var totalCount: Int {
        queue.count
    }

    /// Whether the queue is empty
    var isEmpty: Bool {
        queue.isEmpty
    }

    /// Whether all reviews are finished
    var isFinished: Bool {
        !isEmpty && finishedCount == totalCount
    }

    /// The one-line status the batch progress panel shows.
    var progressStatusText: String {
        if isFinished {
            if failedCount == 0 && skippedCount == 0 { return "All \(completedCount) reviews completed" }
            return outcomeSummary
        }
        if isProcessing { return "Reviewing \(finishedCount + 1) of \(totalCount)" }
        return "\(pendingCount) reviews pending"
    }

    /// The currently processing review
    var currentReview: QueuedReview? {
        queue.first { $0.status.isInProgress }
    }

    // MARK: Testing seams

    /// Replace the queue outright. Tests only: the queue is otherwise filled by `enqueue`.
    func replaceForTesting(_ reviews: [QueuedReview]) {
        queue = reviews
    }

    /// Set one entry's status without running a review. Tests only.
    func setStatusForTesting(at index: Int, _ status: BatchReviewStatus) {
        guard queue.indices.contains(index) else { return }
        queue[index].status = status
    }

    /// Set the processing flag without starting work. Tests only.
    func setProcessingForTesting(_ value: Bool) {
        isProcessing = value
    }

    /// Add work items to the queue and start processing
    /// - Parameters:
    ///   - items: Work items to review (must be GitHub PRs)
    ///   - store: The ReviewedPRStore to save completed reviews
    func enqueue(_ items: [WorkItem], store: ReviewedPRStore, presetId: UUID? = nil) {
        // Filter to only GitHub PRs with valid repo
        let validItems = items.filter { $0.source == .github && $0.repoPath != nil }
        enqueue(reviews: validItems.map { QueuedReview(from: $0, presetId: presetId) }, store: store)
    }

    /// Add reviews that did not come from a PR list, such as links pasted from the clipboard.
    /// A PR waiting or running in the queue is not added twice; processing starts if it is not running.
    func enqueue(reviews: [QueuedReview], store: ReviewedPRStore) {
        for review in reviews {
            if let index = queue.firstIndex(where: { $0.id == review.id }) {
                // A finished entry is history. Kept, it blocked the PR for the rest of the
                // session: asking again for a skipped or failed PR did nothing at all.
                guard queue[index].status.isFinished else { continue }
                queue.remove(at: index)
            }
            queue.append(review)
        }
        if !isProcessing && !queue.isEmpty {
            startProcessing(store: store)
        }
    }

    /// Cancel remaining reviews (current review will complete)
    /// Stop starting new reviews and terminate the ones running
    func cancel() {
        shouldCancel = true
        // Left pending, they would run with the next PR anyone queues
        for index in queue.indices where queue[index].status.isPending {
            queue[index].status = .skipped("Cancelled before it started")
        }
        for review in queue where review.status.isInProgress {
            ReviewProcessRegistry.shared.cancel(prNumber: review.prNumber, repoPath: review.repoPath)
        }
    }

    /// Stop a single running review; it is marked failed as "Stopped by user"
    func stop(reviewId: String) {
        guard let review = queue.first(where: { $0.id == reviewId }), review.status.isInProgress else { return }
        ReviewProcessRegistry.shared.cancel(prNumber: review.prNumber, repoPath: review.repoPath)
    }

    /// Takes one waiting review out of the run. It stays listed as skipped until dismissed,
    /// so the user sees what was removed.
    func removeWaiting(reviewId: String) {
        guard let index = queue.firstIndex(where: { $0.id == reviewId && $0.status.isPending }) else { return }
        queue[index].status = .skipped("Removed from the queue")
    }

    /// Takes every waiting review out of the run and leaves the running ones alone
    func removeAllWaiting() {
        for index in queue.indices where queue[index].status.isPending {
            queue[index].status = .skipped("Removed from the queue")
        }
    }

    /// Clear the queue (only if not processing)
    func clear() {
        guard !isProcessing else { return }
        queue.removeAll()
    }

    /// Remove one finished review, once the person has read why it did not run
    func dismiss(reviewId: String) {
        queue.removeAll { $0.id == reviewId && $0.status.isFinished }
    }

    /// Remove every review the app skipped or that failed
    func dismissNotReviewed() {
        queue.removeAll { $0.status.isSkipped || $0.status.isFailed }
    }

    /// Clear only finished reviews from the queue
    func clearFinished() {
        queue.removeAll { $0.status.isFinished }
    }

    /// Start processing the queue
    private func startProcessing(store: ReviewedPRStore) {
        guard !isProcessing else { return }

        isProcessing = true
        shouldCancel = false

        Task {
            await processQueueInParallel(store: store)
        }
    }

    /// Process reviews in parallel with configurable concurrency.
    /// A slot is filled again as soon as its review ends. Run in waves, one long review held
    /// the other slots idle until it ended, and a PR added meanwhile waited for the whole wave.
    private func processQueueInParallel(store: ReviewedPRStore) async {
        let maxConcurrent = concurrencyOverride ?? BatchReviewSettings.concurrency

        await withTaskGroup(of: (String, Result<Void, Error>).self) { group in
            var running = 0
            while true {
                if !shouldCancel {
                    for review in startableReviews(maxConcurrent: maxConcurrent) {
                        running += 1
                        group.addTask {
                            let result = await self.executeReview(review, store: store)
                            return (review.id, result)
                        }
                    }
                }
                guard running > 0, let (reviewId, result) = await group.next() else { break }
                running -= 1
                guard let index = queue.firstIndex(where: { $0.id == reviewId }) else { continue }
                switch result {
                case .success:
                    queue[index].status = .completed
                case .failure(let error):
                    queue[index].failureShownByStore = store.getReviewInProgress(
                        prNumber: queue[index].prNumber, repoPath: queue[index].repoPath)?.error != nil
                    queue[index].status = Self.status(for: error)
                    if case ReviewGateError.notReady(let issues) = error {
                        queue[index].readinessIssues = issues
                    }
                }
            }
        }

        let stoppedByCancel = shouldCancel
        isProcessing = false
        shouldCancel = false
        // A PR queued after Stop, while the stopped reviews were still ending, found the queue
        // busy and was left waiting with no worker.
        if stoppedByCancel && queue.contains(where: \.status.isPending) {
            startProcessing(store: store)
        }
    }

    /// Marks as in progress, and returns, the waiting reviews that fit the free slots: the
    /// app-wide ceiling and each repository's optional lower cap.
    private func startableReviews(maxConcurrent: Int) -> [QueuedReview] {
        let availableSlots = maxConcurrent - inProgressCount
        guard availableSlots > 0 else { return [] }
        var activeByRepository = Dictionary(
            grouping: queue.filter { $0.status.isInProgress },
            by: \.repoPath
        ).mapValues(\.count)
        var indices: [Int] = []
        for (index, review) in queue.enumerated() where review.status.isPending {
            let repositoryLimit = repositoryConcurrencyOverride?(review.repoPath)
                ?? BatchReviewSettings.concurrency(for: ConfigurationStore.shared.repository(forPath: review.repoPath))
            guard activeByRepository[review.repoPath, default: 0] < repositoryLimit else { continue }
            indices.append(index)
            activeByRepository[review.repoPath, default: 0] += 1
            if indices.count == availableSlots { break }
        }
        for index in indices { queue[index].status = .inProgress }
        return indices.map { queue[$0] }
    }

    /// A gate the app decided is a skip, anything else is a failure
    static func status(for error: Error) -> BatchReviewStatus {
        switch error {
        case ReviewGateError.oversized(let lines, let limit):
            .skipped("\(lines) changed lines, above the \(limit)-line limit. Review it on its own to confirm.")
        case ReviewGateError.notReady(let issues):
            .skipped("Not ready: \(issues.joined(separator: " · "))")
        case ReviewGateError.noNewCommits(let sha):
            .skipped("No new commits since the last review (\(sha.prefix(7))).")
        case ReviewGateError.alreadyRunning:
            .skipped("A review of this PR is already running.")
        case is CancellationError:
            // Stopped while it prepared, before the review had progress of its own to show
            .failed("Stopped by user")
        default:
            .failed(error.localizedDescription)
        }
    }

    /// Execute a single review through the injected runner (production: `HeadlessPRReview`)
    private func executeReview(_ review: QueuedReview, store: ReviewedPRStore) async -> Result<Void, Error> {
        await reviewRunner(review, store)
    }

    /// The production runner: one headless review, skipping when oversized, or when not ready
    /// unless the queued review says the person chose it.
    private static func defaultReviewRunner(_ review: QueuedReview, store: ReviewedPRStore) async -> Result<Void, Error> {
        await withCheckedContinuation { continuation in
            HeadlessPRReview.reviewPR(
                prURL: review.prURL,
                prNumber: review.prNumber,
                prTitle: review.prTitle,
                author: review.author,
                repoPath: review.repoPath,
                store: store,
                oversizedPolicy: .skip,
                readinessPolicy: review.readinessPolicy,
                presetId: review.presetId
            ) { result in
                switch result {
                case .success:
                    continuation.resume(returning: .success(()))
                case .failure(let error):
                    continuation.resume(returning: .failure(error))
                }
            }
        }
    }
}

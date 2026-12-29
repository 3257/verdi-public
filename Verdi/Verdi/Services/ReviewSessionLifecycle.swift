import Foundation

/// Ongoing reviews belong to the app, not the sheet that happens to display progress.
/// Each key has one retained task. Completion removes only that task, never a replacement.
@MainActor
final class ReviewSessionTasks {
    static let shared = ReviewSessionTasks()
    private var tasks: [String: (UUID, Task<Void, Never>)] = [:]
    var count: Int { tasks.count }

    /// Returns false, without running `operation` or `onComplete`, when the key already has a
    /// task. A caller whose completion must always fire reports the refusal itself.
    @discardableResult
    func start(key: String, processKey: String? = nil,
               onComplete: @escaping @MainActor @Sendable () -> Void = {},
               operation: @escaping @Sendable () async -> Void) -> Bool {
        guard tasks[key] == nil else { return false }
        let id = UUID()
        let registryKey = processKey ?? key
        let task = Task {
            await operation()
            ReviewProcessRegistry.shared.unregisterOwnedTask(id: id, for: registryKey)
            if tasks[key]?.0 == id { tasks[key] = nil }
            onComplete()
        }
        tasks[key] = (id, task)
        ReviewProcessRegistry.shared.registerOwnedTask(task, id: id, for: registryKey)
        return true
    }

    func isActive(key: String) -> Bool { tasks[key] != nil }

    func cancel(key: String) { tasks[key]?.1.cancel() }
}

/// Checkpoints share one app-owned writer per run and coalesce changes arriving during a save.
/// The final checkpoint is retained; no task is launched for each tool event.
@MainActor
final class VerificationCheckpointWriter {
    static let shared = VerificationCheckpointWriter()
    private struct Request {
        let progress: InvestigationProgress
        let record: VerificationRunRecord
        let review: ReviewedPR
        let store: ReviewedPRStore
        let previous: [FindingInvestigation]
    }
    private var pending: [UUID: Request] = [:]

    func enqueue(_ progress: InvestigationProgress, review: ReviewedPR, store: ReviewedPRStore) {
        let id = progress.id
        pending[id] = Request(progress: progress, record: progress.record(for: review), review: review,
                              store: store, previous: Array(store.investigations(for: review).values))
        startWriter(id)
    }

    private func startWriter(_ id: UUID) {
        ReviewSessionTasks.shared.start(key: "checkpoint-\(id)", onComplete: { [self] in
            // An enqueue can arrive after drain returns but before its owner removes the task.
            if pending[id] != nil { startWriter(id) }
        }) { [self] in await drain(id) }
    }

    private func drain(_ id: UUID) async {
        while let request = pending.removeValue(forKey: id) {
            do {
                try await request.store.saveVerificationRun(request.record, for: request.review,
                                                            previousResults: request.previous)
                if request.progress.historySaveError?.hasPrefix("Could not save verification history") == true {
                    request.progress.historySaveError = nil
                }
                InvestigationCenter.shared.historyRevisionByReview[request.review.id, default: 0] += 1
            } catch {
                request.progress.historySaveError = "Could not save verification history. Check available storage and folder permissions."
            }
        }
    }
}

/// One ordered consumer per session. The operation finishes the stream and joins the consumer
/// before completion is published, so a late progress event cannot overwrite the final state.
struct ReviewEventDelivery: Sendable {
    let stream: AsyncStream<ReviewProgressEvent>
    let continuation: AsyncStream<ReviewProgressEvent>.Continuation
    init() {
        (stream, continuation) = AsyncStream.makeStream(of: ReviewProgressEvent.self)
    }
    func send(_ event: ReviewProgressEvent) { continuation.yield(event) }
    func finish() { continuation.finish() }
    func consume(_ handler: @escaping @MainActor @Sendable (ReviewProgressEvent) -> Void) async {
        // Drain already-produced events on cancellation too; the producer always calls finish.
        for await event in stream { await handler(event) }
    }
}

/// The serial read/merge/write transaction has no suspension point. Atomic replacement alone
/// would not prevent two investigations from each replacing the other's finding.
actor InvestigationArchive {
    static let shared = InvestigationArchive()
    func save(_ incoming: [FindingInvestigation], to url: URL) throws {
        var all: [UUID: FindingInvestigation] = [:]
        if FileManager.default.fileExists(atPath: url.path) {
            let existing = try FindingInvestigation.loadList(from: Data(contentsOf: url))
            all = Dictionary(existing.map { ($0.recommendationId, $0) }, uniquingKeysWith: { _, latest in latest })
        }
        for item in incoming {
            if let existing = all[item.recommendationId], existing.createdAt > item.createdAt { continue }
            all[item.recommendationId] = item
        }
        let data = try FindingInvestigation.encodeList(all.values.sorted { $0.createdAt < $1.createdAt })
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}

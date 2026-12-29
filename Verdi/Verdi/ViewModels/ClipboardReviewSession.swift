import Foundation

/// The title lookups behind one clipboard review sheet. The window's sheet value owns this, not
/// the sheet view: SwiftUI recreates a sheet's view when one sheet replaces another (Quick
/// Actions closing as this one opens), which cancelled a view-owned `.task` after its first
/// lookup and left every other row loading with Review disabled. Only Cancel, closing the sheet
/// or starting the reviews ends the lookups, and loading always ends, whatever stopped it.
@MainActor
@Observable
final class ClipboardReviewSession: Identifiable {
    typealias Fetch = @Sendable (_ prNumber: String, _ repoPath: String) async throws -> GitHubService.PRSummary

    let id = UUID()
    private(set) var candidates: [ClipboardReviewCandidate]
    private(set) var isLoading = true
    /// Pull request links on the clipboard that Verdi cannot review, because their host is
    /// not github.com
    var ignoredLinkCount = 0

    /// Lookups at a time; each is one `gh pr view`
    let width: Int
    /// A lookup that has not answered by then marks its PR unavailable instead of holding the sheet
    let timeout: Duration
    @ObservationIgnored private let fetch: Fetch
    @ObservationIgnored private var task: Task<Void, Never>?

    init(candidates: [ClipboardReviewCandidate], width: Int = 4, timeout: Duration = .seconds(30),
         fetch: @escaping Fetch = { try await GitHubService.fetchPRSummary(prNumber: $0, repoPath: $1) }) {
        self.candidates = candidates
        self.width = max(width, 1)
        self.timeout = timeout
        self.fetch = fetch
    }

    var selected: [QueuedReview] { candidates.compactMap(\.queuedReview) }

    func setIncluded(_ included: Bool, for id: String) {
        guard let index = candidates.firstIndex(where: { $0.id == id }), candidates[index].canInclude else { return }
        candidates[index].isIncluded = included
    }

    /// Starts the lookups once; later calls, from a recreated sheet view, do nothing
    func start() {
        guard task == nil else { return }
        task = Task { await load() }
    }

    func cancel() {
        task?.cancel()
    }

    /// Finishes when every lookup answered, timed out or was cancelled
    func waitUntilLoaded() async {
        start()
        await task?.value
    }

    private func load() async {
        defer { isLoading = false }
        let wanted = candidates.indices.filter {
            switch candidates[$0].status {
            case .new, .reviewed, .upToDate: true
            case .running, .queued, .unavailable: false
            }
        }
        let fetch = fetch, timeout = timeout
        let jobs = wanted.map { (index: $0, number: candidates[$0].link.number, repoPath: candidates[$0].repoPath) }
        await withTaskGroup(of: (Int, Result<GitHubService.PRSummary, Error>).self) { group in
            var pending = jobs[...]
            func addNext() {
                guard let job = pending.popFirst() else { return }
                group.addTask {
                    (job.index, await Self.lookup(job.number, job.repoPath, timeout: timeout, fetch: fetch))
                }
            }
            for _ in 0..<width { addNext() }
            while let (index, result) = await group.next() {
                candidates[index] = ClipboardReviewPlan.resolved(candidates[index], with: result)
                if !Task.isCancelled { addNext() }
            }
        }
        // Rows never asked about, because the lookups were cancelled, cannot be queued blind
        for index in candidates.indices where candidates[index].title == nil && candidates[index].canIncludeOnceLoaded {
            candidates[index] = ClipboardReviewPlan.resolved(candidates[index], with: .failure(Stopped()))
        }
    }

    private struct Stopped: LocalizedError {
        var errorDescription: String? { "The lookup was stopped before GitHub answered" }
    }

    private struct TimedOut: LocalizedError {
        var errorDescription: String? { "GitHub did not answer in time" }
    }

    /// One lookup, raced against the timeout; the loser is cancelled, which stops its `gh`
    nonisolated private static func lookup(_ number: String, _ repoPath: String, timeout: Duration,
                                           fetch: @escaping Fetch) async -> Result<GitHubService.PRSummary, Error> {
        await withTaskGroup(of: Result<GitHubService.PRSummary, Error>?.self) { race in
            race.addTask {
                do { return .success(try await fetch(number, repoPath)) } catch { return .failure(error) }
            }
            race.addTask {
                try? await Task.sleep(for: timeout)
                return Task.isCancelled ? nil : .failure(TimedOut())
            }
            defer { race.cancelAll() }
            while let result = await race.next() {
                if let result { return result }
            }
            return .failure(CancellationError())
        }
    }
}

extension ClipboardReviewCandidate {
    /// Running and queued PRs need no title: they are listed but never queued
    var canIncludeOnceLoaded: Bool {
        switch status {
        case .new, .reviewed, .upToDate: true
        case .running, .queued, .unavailable: false
        }
    }
}

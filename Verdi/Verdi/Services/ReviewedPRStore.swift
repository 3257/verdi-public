import AppKit
import Foundation
import Observation

/// File-backed data needed by the review screen. Loading happens on this actor so opening a
/// review does not synchronously read or parse its saved files on the main actor.
struct ReviewScreenSnapshot: Sendable {
    var markdown: String
    /// The written review, parsed here so the screen does not parse it on the main actor
    var proseBlocks: [ReviewMarkdownBlock]
    var recommendations: [PRRecommendation]
    var resolvedFindings: [ResolvedFinding]
    var contextPack: ReviewContextPack?
    var investigations: [UUID: FindingInvestigation]
}

actor ReviewScreenDataLoader {
    static let shared = ReviewScreenDataLoader()

    func load(reviewFileURL: URL, recoverLegacyResolvedFindings: Bool = true) -> ReviewScreenSnapshot {
        let storedMarkdown = (try? String(contentsOf: reviewFileURL, encoding: .utf8)) ?? ""
        let markdown = ReviewProviderOutputText.persistedReviewContent(storedMarkdown)
        let recommendations = RecommendationParser.parse(from: markdown)
        let resolvedFindings = recoverLegacyResolvedFindings
            ? IncrementalReviewComposer.parseResolved(markdown: markdown)
            : []

        let packURL = ReviewContextPack.url(forReviewFile: reviewFileURL)
        let contextPack = (try? Data(contentsOf: packURL)).flatMap { try? ReviewContextPack.load(from: $0) }

        let investigationsURL = FindingInvestigation.url(forReviewFile: reviewFileURL)
        let saved = (try? Data(contentsOf: investigationsURL))
            .flatMap { try? FindingInvestigation.loadList(from: $0) } ?? []
        let investigations = Dictionary(
            saved.map { ($0.recommendationId, $0) },
            uniquingKeysWith: { _, latest in latest }
        )

        return ReviewScreenSnapshot(
            markdown: markdown,
            proseBlocks: ReviewMarkdownParser.parseProse(markdown),
            recommendations: recommendations,
            resolvedFindings: resolvedFindings,
            contextPack: contextPack,
            investigations: investigations
        )
    }
}

// MARK: - Review Progress Model

/// Where a review currently is in its pipeline
enum ReviewPhase: Equatable, Sendable {
    /// Fetching PR metadata and locating the provider executable
    case preparing
    /// One agent reviewing with the full prompt
    case singlePass
    /// Parallel focus-area agents running
    case runningAgents(total: Int)
    /// Consolidating agent results
    case merging
    /// Small-model pass removing duplicate findings
    case deduplicating
    /// Writing the review file and updating the store
    case saving
    /// Done, successfully or not
    case finished

    /// Short label for the UI
    var label: String {
        switch self {
        case .preparing: return "Preparing"
        case .singlePass: return "Reviewing"
        case .runningAgents(let total): return "Running \(total) agents"
        case .merging: return "Merging results"
        case .deduplicating: return "Checking duplicates"
        case .saving: return "Saving review"
        case .finished: return "Finished"
        }
    }
}

/// State of one focus-area agent inside a parallel review
enum ReviewAgentState: Equatable, Sendable {
    case waiting
    case running
    case finished(recommendations: Int)
    case failed(String)

    /// Whether the agent has stopped, successfully or not
    var isDone: Bool {
        switch self {
        case .finished, .failed: return true
        case .waiting, .running: return false
        }
    }
}

/// Progress event emitted by the review orchestrator while a review runs
enum ReviewProgressEvent: Equatable, Sendable {
    case phase(ReviewPhase)
    case agentStarted(ReviewFocusArea)
    case agentOutput(ReviewFocusArea, String)
    case agentFinished(ReviewFocusArea, recommendations: Int)
    case agentFailed(ReviewFocusArea, message: String)
    /// A tool the reviewer invoked; the focus area is nil for single-pass reviews
    case toolCall(ReviewFocusArea?, ReviewToolCall)
    /// Cost and tokens reported when a process finished; nil area for single-pass
    case usage(ReviewFocusArea?, ReviewUsage)
    /// The resolved provider effort after review, repository, preset and tier precedence.
    case effort(String)
    /// Streamed output from a single-pass review
    case output(String)
    /// The provider session becomes resumable before the review finishes
    case session(id: String, workingDirectory: URL?)
    /// Free-text status line
    case log(String)
    /// The repository has no local clone; agents see only the changed files
    case withoutLocalClone
}

/// One line of the review log, typed so the UI can colour it
struct ReviewLogEntry: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// Pipeline phase separator
        case phase
        /// Model narration
        case narration
        /// A tool the reviewer invoked; carries the tool name
        case toolCall(String)
        /// An agent started
        case agentStarted
        /// An agent finished successfully
        case agentFinished
        /// An agent or the review failed
        case failure
        /// Free-text status line
        case status
    }

    let id: Int
    let kind: Kind
    /// Focus area the line belongs to; nil for single-pass or pipeline-level lines
    let area: ReviewFocusArea?
    let text: String
}

/// Represents a PR review that is currently in progress
struct ReviewInProgress: Identifiable {
    /// Keep the log bounded so long reviews don't grow the store without limit
    static let maxOutputLength = 40_000
    /// Cap on structured entries kept for rendering
    static let maxLogEntries = 400

    let id: String  // prNumber-repoPath combination
    let prNumber: String
    let prTitle: String
    let prURL: URL
    let repoPath: String
    let author: String
    let startedAt: Date
    /// The configured effort level for this run. Kept separately from provider-reported usage:
    /// it is the intent, while usage is the observed cost.
    var configuredEffort: String
    /// Appended log of everything the review reported, trimmed from the front past `maxOutputLength`
    var output: String = ""
    var isComplete: Bool = false
    var wasStopped = false
    var error: String?
    /// A failed Codex run can be retried once with its native, broader AGENTS.md scope.
    var canReviewWithBroaderInstructions = false
    var effortOverride: String? = nil
    var presetId: UUID? = nil

    /// Current pipeline phase
    var phase: ReviewPhase = .preparing
    /// Focus areas in the order the orchestrator runs them
    var agentOrder: [ReviewFocusArea] = []
    /// Per-agent state, keyed by focus area
    var agentStates: [ReviewFocusArea: ReviewAgentState] = [:]
    /// Most recent tool call per agent, for chip tooltips
    var agentLastActivity: [ReviewFocusArea: String] = [:]

    /// Number of tool calls the reviewer made so far
    var toolCallCount = 0
    /// Number of file reads among those tool calls
    var filesReadCount = 0
    /// Most recent tool call across all agents
    var lastActivity: String?

    /// Cost and tokens summed over every process that reported them
    var totalUsage: ReviewUsage?
    /// Per-agent usage, for chip tooltips
    var agentUsage: [ReviewFocusArea: ReviewUsage] = [:]
    /// Agents see only the changed files because the repository has no local clone
    var reviewedWithoutLocalClone = false

    /// Structured log for coloured rendering; mirrors `output`
    var entries: [ReviewLogEntry] = []
    private(set) var nextEntryId = 0

    /// Agents that have stopped
    var agentsDone: Int {
        agentStates.values.filter(\.isDone).count
    }

    /// Agents the orchestrator started
    var agentsTotal: Int {
        agentOrder.count
    }

    /// Estimated completion in 0...1, weighted so agent work dominates the bar
    var fraction: Double {
        if isComplete { return 1 }
        switch phase {
        case .preparing: return 0.03
        case .singlePass: return 0.5
        case .runningAgents(let total):
            guard total > 0 else { return 0.1 }
            return 0.1 + 0.8 * Double(agentsDone) / Double(total)
        case .merging: return 0.92
        case .deduplicating: return 0.94
        case .saving: return 0.97
        case .finished: return 1
        }
    }

    /// One-line activity summary, e.g. "14 tool calls · 6 files read · gh pr diff 9863"
    var activityLine: String? {
        guard toolCallCount > 0 else { return nil }
        var parts = ["\(toolCallCount) tool call\(toolCallCount == 1 ? "" : "s")"]
        if filesReadCount > 0 {
            parts.append("\(filesReadCount) file\(filesReadCount == 1 ? "" : "s") read")
        }
        if let lastActivity, !isComplete {
            parts.append(lastActivity)
        }
        return parts.joined(separator: " · ")
    }

    /// One-line status for the UI, e.g. "Running 8 agents · 3 done"
    var statusLine: String {
        if let error { return "Failed: \(error)" }
        if isComplete { return "Complete" }
        if case .runningAgents = phase {
            return "\(phase.label) · \(agentsDone) of \(agentsTotal) done"
        }
        return phase.label
    }

    /// Freeze the useful parts of live progress into a compact, Codable record for the saved PR.
    func effortRecord(completedAt: Date = Date()) -> ReviewEffortRecord {
        let agents = agentOrder.map { area -> ReviewEffortRecord.Agent in
            let state = agentStates[area] ?? .waiting
            switch state {
            case .finished(let recommendations):
                return .init(area: area, outcome: .completed, recommendationCount: recommendations,
                             failureMessage: nil, usage: agentUsage[area])
            case .failed(let message):
                return .init(area: area, outcome: .failed, recommendationCount: nil,
                             failureMessage: message, usage: agentUsage[area])
            case .waiting, .running:
                return .init(area: area, outcome: .incomplete, recommendationCount: nil,
                             failureMessage: nil, usage: agentUsage[area])
            }
        }
        return ReviewEffortRecord(
            startedAt: startedAt,
            completedAt: completedAt,
            configuredEffort: configuredEffort,
            toolCallCount: toolCallCount,
            filesReadCount: filesReadCount,
            agents: agents,
            logEntries: entries.map { entry in
                .init(id: entry.id, kind: Self.savedKind(for: entry.kind), area: entry.area, text: entry.text)
            }
        )
    }

    private static func savedKind(for kind: ReviewLogEntry.Kind) -> ReviewEffortRecord.LogEntry.Kind {
        switch kind {
        case .phase: .phase
        case .narration: .narration
        case .toolCall: .toolCall
        case .agentStarted: .agentStarted
        case .agentFinished: .agentFinished
        case .failure: .failure
        case .status: .status
        }
    }

    /// Apply one orchestrator event to the tracked state
    mutating func apply(_ event: ReviewProgressEvent) {
        switch event {
        case .phase(let newPhase):
            phase = newPhase
            record(.phase, area: nil, text: newPhase.label)
        case .agentStarted(let area):
            if !agentOrder.contains(area) { agentOrder.append(area) }
            agentStates[area] = .running
            record(.agentStarted, area: area, text: "Starting")
        case .agentOutput(let area, let text):
            record(.narration, area: area, text: text)
        case .agentFinished(let area, let count):
            agentStates[area] = .finished(recommendations: count)
            record(.agentFinished, area: area, text: "Complete (\(count) recommendations)")
        case .agentFailed(let area, let message):
            agentStates[area] = .failed(message)
            record(.failure, area: area, text: "Failed: \(message)")
        case .toolCall(let area, let call):
            toolCallCount += 1
            if call.isFileRead { filesReadCount += 1 }
            lastActivity = call.summary
            if let area { agentLastActivity[area] = call.summary }
            record(.toolCall(call.name), area: area, text: call.summary)
        case .usage(let area, let usage):
            totalUsage = totalUsage.map { $0 + usage } ?? usage
            if let area { agentUsage[area] = agentUsage[area].map { $0 + usage } ?? usage }
            record(.status, area: area, text: "Cost \(usage.summary)")
        case .effort(let effort):
            configuredEffort = effort
            record(.status, area: nil, text: "Effort: \(effort)")
        case .output(let text):
            record(.narration, area: nil, text: text)
        case .session:
            break
        case .log(let line):
            record(.status, area: nil, text: line)
        case .withoutLocalClone:
            reviewedWithoutLocalClone = true
            record(.status, area: nil, text: ReviewCodeContext.withoutLocalCloneNotice)
        }
    }

    /// Add a structured entry and its plain-text rendering
    private mutating func record(_ kind: ReviewLogEntry.Kind, area: ReviewFocusArea?, text: String) {
        let trimmed = text.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty else { return }

        entries.append(ReviewLogEntry(id: nextEntryId, kind: kind, area: area, text: trimmed))
        nextEntryId += 1
        if entries.count > Self.maxLogEntries {
            entries.removeFirst(entries.count - Self.maxLogEntries)
        }

        // Plain-text mirror keeps the old `output` contract
        let prefix = area.map { "[\($0.displayName)] " } ?? ""
        switch kind {
        case .phase: appendOutput("— \(trimmed) —\n")
        case .toolCall: appendOutput("\(prefix)▸ \(trimmed)\n")
        case .agentStarted: appendOutput("\(prefix)Starting...\n")
        default: appendOutput("\(prefix)\(trimmed)\n")
        }
    }

    /// Append to the log, dropping the oldest text once over the cap
    mutating func appendOutput(_ text: String) {
        output += text
        // The UTF-8 length is stored, while `count` walks every character; it is never smaller,
        // so under the cap the walk is skipped on each of a review's events
        guard output.utf8.count > Self.maxOutputLength else { return }
        let overflow = output.count - Self.maxOutputLength
        if overflow > 0 {
            output.removeFirst(overflow)
        }
    }
}

/// Manages persistence of reviewed PRs and their review markdown files
@MainActor
@Observable
final class ReviewedPRStore {
    private nonisolated static let defaultSubdirectory = "Verdi"
    private static let defaultFilename = "reviewedPRs.json"
    /// Envelope version of reviewedPRs.json; bump with a StorageSchema migration when ReviewedPR changes shape
    static let schemaVersion: StorageSchema.Version = 1
    private nonisolated static let reviewsFolder = "reviews"

    private let storage: StorageProvider
    /// The saved index exists but could not be decoded; saving is refused so it is never replaced
    private(set) var readFailed = false
    /// Changes in this session that are not on disk
    private(set) var hasUnsavedChanges = false
    /// Encodes and writes the index off the main actor; see `ReviewIndexWriter`
    private let writer: ReviewIndexWriter
    /// Numbers each save request so an older write finishing late cannot clear `hasUnsavedChanges`
    private var saveSequence = 0
    var reviewedPRs: [ReviewedPR] = [] {
        didSet { revision &+= 1 }
    }
    /// Changes whenever `reviewedPRs` does, so a view can cache what it derives from 600 reviews
    /// instead of rebuilding it on every update
    @ObservationIgnored private(set) var revision = 0

    /// Reviews currently in progress (keyed by prNumber-repo). Every tool call and log line of a
    /// review writes here, so a view that only needs to know which reviews run reads
    /// `reviewActivity` instead.
    var reviewsInProgress: [String: ReviewInProgress] = [:]

    /// The same keys as `reviewsInProgress`, changed only when a review starts, finishes or is
    /// dismissed
    private(set) var reviewActivity: [String: ReviewActivity] = [:]

    struct ReviewActivity: Equatable, Sendable {
        var isComplete = false
        var failed = false
        /// Running, or finished with an error the user has not dismissed yet
        var needsAttention: Bool { !isComplete || failed }
    }

    /// Check if a PR is currently being reviewed
    func isReviewInProgress(prNumber: String, repoPath: String) -> Bool {
        reviewActivity["\(prNumber)-\(repoPath)"] != nil
    }

    /// Get in-progress review for a PR
    func getReviewInProgress(prNumber: String, repoPath: String) -> ReviewInProgress? {
        let key = "\(prNumber)-\(repoPath)"
        return reviewsInProgress[key]
    }

    /// Start tracking a review in progress
    func startReview(prNumber: String, prTitle: String, prURL: URL, repoPath: String, author: String,
                     configuredEffort: String = "Default", effortOverride: String? = nil, presetId: UUID? = nil) {
        let key = "\(prNumber)-\(repoPath)"
        reviewsInProgress[key] = ReviewInProgress(
            id: key,
            prNumber: prNumber,
            prTitle: prTitle,
            prURL: prURL,
            repoPath: repoPath,
            author: author,
            startedAt: Date(),
            configuredEffort: configuredEffort,
            effortOverride: effortOverride,
            presetId: presetId
        )
        reviewActivity[key] = ReviewActivity()
    }

    /// Update the output for an in-progress review
    func updateReviewOutput(prNumber: String, repoPath: String, output: String) {
        let key = "\(prNumber)-\(repoPath)"
        reviewsInProgress[key]?.output = output
    }

    /// Append to the output for an in-progress review
    func appendReviewOutput(prNumber: String, repoPath: String, text: String) {
        let key = "\(prNumber)-\(repoPath)"
        reviewsInProgress[key]?.output += text
    }

    /// Apply an orchestrator progress event to an in-progress review
    func applyProgress(prNumber: String, repoPath: String, event: ReviewProgressEvent) {
        let key = "\(prNumber)-\(repoPath)"
        reviewsInProgress[key]?.apply(event)
    }

    /// Mark a review as complete (keeps in list until dismissed)
    func completeReview(prNumber: String, repoPath: String) {
        let key = "\(prNumber)-\(repoPath)"
        reviewsInProgress[key]?.isComplete = true
        reviewsInProgress[key]?.phase = .finished
        if reviewsInProgress[key] != nil { reviewActivity[key] = ReviewActivity(isComplete: true) }
    }

    /// Mark a review as failed
    func failReview(prNumber: String, repoPath: String, error: String, canReviewWithBroaderInstructions: Bool = false, wasStopped: Bool = false) {
        let key = "\(prNumber)-\(repoPath)"
        reviewsInProgress[key]?.error = error
        reviewsInProgress[key]?.wasStopped = wasStopped
        reviewsInProgress[key]?.canReviewWithBroaderInstructions = canReviewWithBroaderInstructions
        reviewsInProgress[key]?.isComplete = true
        reviewsInProgress[key]?.phase = .finished
        if reviewsInProgress[key] != nil { reviewActivity[key] = ReviewActivity(isComplete: true, failed: true) }
    }

    /// Dismiss a review from in-progress (removes from tracking)
    func dismissReview(prNumber: String, repoPath: String) {
        let key = "\(prNumber)-\(repoPath)"
        reviewsInProgress.removeValue(forKey: key)
        reviewActivity.removeValue(forKey: key)
    }

    /// Directory where review markdown files are stored. Set explicitly at initialization:
    /// injected stores must pass a disposable directory so tests and fixtures never resolve
    /// to (or create) the developer's real Application Support reviews folder.
    nonisolated let reviewsDirectory: URL

    /// The production reviews directory inside Application Support
    nonisolated static func productionReviewsDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport
            .appendingPathComponent(AppIdentity.storageDirectory(for: Self.defaultSubdirectory))
            .appendingPathComponent(Self.reviewsFolder)
    }

    /// Initialize with default Application Support storage
    /// The app's single store; views and services share it instead of each loading the JSON
    static let shared = ReviewedPRStore()

    convenience init() {
        let storage = fixtureAwareStorage(
            subdirectory: Self.defaultSubdirectory,
            filename: Self.defaultFilename
        )
        self.init(
            storage: storage,
            reviewsDirectory: fixtureReviewsDirectory() ?? Self.productionReviewsDirectory(),
            automaticMirroring: true
        )
    }

    private let automaticMirroring: Bool

    /// Injected store. `reviewsDirectory` is required so test and fixture stores cannot
    /// silently fall back to the real Application Support reviews folder.
    /// `saveDelay` is how long a save waits to absorb later saves before it writes.
    init(storage: StorageProvider, reviewsDirectory: URL, automaticMirroring: Bool = false,
         saveDelay: TimeInterval = 0.4) {
        self.storage = storage
        self.reviewsDirectory = reviewsDirectory
        self.automaticMirroring = automaticMirroring
        self.writer = ReviewIndexWriter(storage: storage, delay: saveDelay)
        loadReviews()
        ensureReviewsDirectoryExists()
    }

    // MARK: - CRUD Operations

    /// Add a reviewed PR
    func add(_ review: ReviewedPR) {
        reviewedPRs.insert(review, at: 0) // Most recent first
        saveReviews()
        mirrorLedgerAfterChange()
        mirrorDocumentsAfterChange()
    }

    /// Delete a reviewed PR, its markdown file and the files saved beside it
    func delete(_ review: ReviewedPR) {
        deleteReviewFiles(review)
        reviewedPRs.removeAll { $0.id == review.id }
        saveReviews()
        mirrorLedgerAfterChange()
    }

    func delete(at offsets: IndexSet) {
        for index in offsets {
            deleteReviewFiles(reviewedPRs[index])
        }
        reviewedPRs.remove(atOffsets: offsets)
        saveReviews()
        mirrorLedgerAfterChange()
    }

    // MARK: - Lookup

    /// Find a reviewed PR by its ID
    func review(withId id: UUID) -> ReviewedPR? {
        reviewedPRs.first { $0.id == id }
    }

    /// Check if a PR URL has been reviewed
    func isReviewed(prURL: URL) -> ReviewedPR? {
        reviewedPRs.first { $0.prURL == prURL }
    }

    /// Check if a PR number has been reviewed for a given repo (returns most recent review)
    func isReviewed(prNumber: String, repoPath: String) -> ReviewedPR? {
        // Reviews are sorted newest-first, so first match is most recent
        reviewedPRs.first { $0.prNumber == prNumber && $0.repoPath == repoPath }
    }

    /// Get all reviews for a specific PR (newest first)
    func allReviews(prNumber: String, repoPath: String) -> [ReviewedPR] {
        reviewedPRs.filter { $0.prNumber == prNumber && $0.repoPath == repoPath }
    }

    /// Add a recommendation ID to the posted list for a review
    func markRecommendationPosted(reviewId: UUID, recommendationId: String) {
        guard let index = reviewedPRs.firstIndex(where: { $0.id == reviewId }) else { return }
        if !reviewedPRs[index].postedRecommendationIds.contains(recommendationId) {
            reviewedPRs[index].postedRecommendationIds.append(recommendationId)
            reviewedPRs[index].lastUpdatedAt = Date()
            saveReviews()
            mirrorLedgerAfterChange()
        }
    }

    /// Add multiple recommendation IDs to the posted list for a review
    func markRecommendationsPosted(reviewId: UUID, recommendationIds: [String], verdict: String? = nil,
                                   commentIds: [UUID: Int] = [:]) {
        guard let index = reviewedPRs.firstIndex(where: { $0.id == reviewId }) else { return }
        var updated = false
        if !commentIds.isEmpty {
            var saved = reviewedPRs[index].postedCommentIds ?? [:]
            for (findingId, commentId) in commentIds { saved[findingId.uuidString] = commentId }
            if saved != reviewedPRs[index].postedCommentIds {
                reviewedPRs[index].postedCommentIds = saved
                updated = true
            }
        }
        for id in recommendationIds {
            if !reviewedPRs[index].postedRecommendationIds.contains(id) {
                reviewedPRs[index].postedRecommendationIds.append(id)
                updated = true
            }
        }
        // A finding skipped with a reason and posted later is posted, not rejected
        if let rejected = reviewedPRs[index].rejectedRecommendationIds,
           !Set(rejected).isDisjoint(with: recommendationIds) {
            reviewedPRs[index].rejectedRecommendationIds = rejected.filter { !recommendationIds.contains($0) }
            updated = true
        }
        if let verdict, reviewedPRs[index].postedVerdict != verdict {
            reviewedPRs[index].postedVerdict = verdict
            updated = true
        }
        if updated {
            reviewedPRs[index].lastUpdatedAt = Date()
            saveReviews()
            mirrorLedgerAfterChange()
        }
    }

    /// Records that the PR's own change at `headSha` equals the one this review read
    func markSameChange(reviewId: UUID, through headSha: String) {
        guard let index = reviewedPRs.firstIndex(where: { $0.id == reviewId }),
              reviewedPRs[index].sameChangeThroughSha != headSha else { return }
        reviewedPRs[index].sameChangeThroughSha = headSha
        saveReviews()
    }

    /// Records what the approval lookup found; an unchanged answer writes nothing
    func updateGitHubApproval(reviewId: UUID, approved: Bool) {
        guard let index = reviewedPRs.firstIndex(where: { $0.id == reviewId }),
              reviewedPRs[index].approvedOnGitHub != approved else { return }
        reviewedPRs[index].approvedOnGitHub = approved
        saveReviews()
    }

    /// Keep rejections with the review they came from so the compact mirror needs no finding text.
    func markRecommendationRejected(reviewId: UUID, recommendationId: String) {
        guard let index = reviewedPRs.firstIndex(where: { $0.id == reviewId }) else { return }
        var ids = reviewedPRs[index].rejectedRecommendationIds ?? []
        guard !ids.contains(recommendationId) else { return }
        ids.append(recommendationId)
        reviewedPRs[index].rejectedRecommendationIds = ids
        reviewedPRs[index].lastUpdatedAt = Date()
        saveReviews()
        mirrorLedgerAfterChange()
    }

    /// Get posted recommendation IDs for a review
    func postedRecommendationIds(for reviewId: UUID) -> Set<String> {
        guard let review = reviewedPRs.first(where: { $0.id == reviewId }) else { return [] }
        return Set(review.postedRecommendationIds)
    }

    /// Record a PR's fetched fate (open/merged/closed), replacing any earlier value
    func updateFate(reviewId: UUID, fate: PRFate) {
        guard let index = reviewedPRs.firstIndex(where: { $0.id == reviewId }) else { return }
        reviewedPRs[index].fate = fate
        saveReviews()
    }

    /// Records several fetched fates and writes the reviewed-PR file once for the whole batch.
    /// A refresh often updates multiple historical reviews of the same pull request, so saving
    /// each replacement separately turns one network refresh into repeated full-file encodes.
    func updateFates(_ updates: [(reviewId: UUID, fate: PRFate)]) {
        guard !updates.isEmpty else { return }
        let fatesByReviewID = Dictionary(updates, uniquingKeysWith: { _, latest in latest })
        var changed = false

        for index in reviewedPRs.indices {
            guard let fate = fatesByReviewID[reviewedPRs[index].id] else { continue }
            reviewedPRs[index].fate = fate
            changed = true
        }

        if changed {
            saveReviews()
        }
    }

    // MARK: - Review File Operations

    /// Generate a unique filename for a review
    nonisolated func generateReviewFilename(prNumber: String, repoPath: String) -> String {
        let timestamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        // Extract repo name from path (e.g., "owner/repo-name" -> "repo-name")
        let repoName = repoPath.components(separatedBy: "/").last ?? repoPath
        return "pr-\(prNumber)-\(repoName)-\(timestamp).md"
    }

    /// Get the full path to a review file
    nonisolated func reviewFilePath(for review: ReviewedPR) -> URL {
        reviewsDirectory.appendingPathComponent(review.reviewFilePath)
    }

    /// Where the review's context pack lives (may not exist for older reviews)
    nonisolated func contextPackURL(for review: ReviewedPR) -> URL {
        ReviewContextPack.url(forReviewFile: reviewFilePath(for: review))
    }

    /// The saved context pack, nil when the review predates packs or the file is unreadable
    nonisolated func contextPack(for review: ReviewedPR) -> ReviewContextPack? {
        guard let data = try? Data(contentsOf: contextPackURL(for: review)) else { return nil }
        return try? ReviewContextPack.load(from: data)
    }

    /// Saved investigations for a review, keyed by recommendation id
    nonisolated func investigations(for review: ReviewedPR) -> [UUID: FindingInvestigation] {
        let url = FindingInvestigation.url(forReviewFile: reviewFilePath(for: review))
        guard let data = try? Data(contentsOf: url),
              let list = try? FindingInvestigation.loadList(from: data) else { return [:] }
        return Dictionary(list.map { ($0.recommendationId, $0) }, uniquingKeysWith: { _, latest in latest })
    }

    /// Persist one investigation, replacing any earlier one for the same recommendation
    nonisolated func saveInvestigation(_ investigation: FindingInvestigation, for review: ReviewedPR) async throws {
        try await saveInvestigations([investigation], for: review)
    }

    /// Persist a bundle together, preserving other investigations in the same review.
    nonisolated func saveInvestigations(_ investigationsToSave: [FindingInvestigation], for review: ReviewedPR) async throws {
        let url = FindingInvestigation.url(forReviewFile: reviewFilePath(for: review))
        try await InvestigationArchive.shared.save(investigationsToSave, to: url)
    }

    /// Chats about the review's findings, by finding. A synchronous disk read: call it off the render path.
    nonisolated func findingChats(for review: ReviewedPR) -> [UUID: FindingChat] {
        let url = FindingChat.url(forReviewFile: reviewFilePath(for: review))
        guard let data = try? Data(contentsOf: url),
              let list = try? FindingChat.loadList(from: data) else { return [:] }
        return Dictionary(list.map { ($0.recommendationId, $0) }, uniquingKeysWith: { _, latest in latest })
    }

    nonisolated func saveFindingChat(_ chat: FindingChat, for review: ReviewedPR) async throws {
        try await FindingChatArchive.shared.save(chat, to: FindingChat.url(forReviewFile: reviewFilePath(for: review)))
    }

    nonisolated func verificationRuns(for review: ReviewedPR) -> [VerificationRunRecord] {
        VerificationRunRecord.readAll(in: VerificationRunRecord.directory(forReviewFile: reviewFilePath(for: review)))
    }

    func saveVerificationRun(_ run: VerificationRunRecord, for review: ReviewedPR,
                             previousResults: [FindingInvestigation]) async throws {
        try await VerificationRunArchive.shared.save(
            run, in: VerificationRunRecord.directory(forReviewFile: reviewFilePath(for: review)),
            previousResults: previousResults
        )
        if run.outcome != .running { mirrorLedgerAfterChange() }
    }

    /// Read the content of a review file
    func readReviewContent(_ review: ReviewedPR) -> String? {
        let url = reviewFilePath(for: review)
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// Delete the review markdown file with its context pack, investigations, chats and verification runs
    private func deleteReviewFiles(_ review: ReviewedPR) {
        let markdown = reviewFilePath(for: review)
        for url in [markdown,
                    ReviewContextPack.url(forReviewFile: markdown),
                    FindingInvestigation.url(forReviewFile: markdown),
                    FindingChat.url(forReviewFile: markdown),
                    PostedFindingOutcomes.url(forReviewFile: markdown),
                    VerificationRunRecord.directory(forReviewFile: markdown)] {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Ensure the reviews directory exists
    private func ensureReviewsDirectoryExists() {
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: reviewsDirectory.path) {
            try? fileManager.createDirectory(at: reviewsDirectory, withIntermediateDirectories: true)
        }
    }

    // MARK: - Persistence

    private func loadReviews() {
        do {
            guard let data = try storage.load() else {
                reviewedPRs = []
                readFailed = false
                return
            }

            reviewedPRs = try StorageSchema.decode([ReviewedPR].self, from: data, version: Self.schemaVersion)
            readFailed = false
            // Ensure reviews are sorted newest-first
            reviewedPRs.sort { $0.reviewedAt > $1.reviewedAt }
        } catch {
            Logger.error("ReviewedPRStore", "Failed to load reviewed PRs", error: error)
            // Keep the unreadable bytes beside the file rather than let the next save overwrite them
            storage.preserveUnreadableData()
            reviewedPRs = []
            readFailed = true
        }
    }

    func saveReviews() {
        // A file this version cannot read (corrupt, or written by a newer Verdi) stays untouched;
        // reviews made meanwhile live in memory, and their Markdown files are still written.
        guard !readFailed else {
            hasUnsavedChanges = true
            Logger.warning("ReviewedPRStore", "Not saving reviewed PRs: the saved file could not be read")
            return
        }
        saveSequence += 1
        hasUnsavedChanges = true
        let sequence = saveSequence
        let snapshot = reviewedPRs
        let version = Self.schemaVersion
        writer.enqueue {
            try StorageSchema.encode(snapshot, version: version)
        } completion: { [weak self] error in
            Task { @MainActor in self?.finishSave(sequence: sequence, error: error) }
        }
    }

    private func finishSave(sequence: Int, error: (any Error)?) {
        if let error {
            Logger.error("ReviewedPRStore", "Failed to save reviewed PRs", error: error)
            hasUnsavedChanges = true
        } else if sequence == saveSequence {
            hasUnsavedChanges = false
        }
    }

    /// Writes any save still waiting out its delay. Blocks until the file is written.
    func flushPendingWrites() {
        writer.flush()
    }

    private func mirrorLedgerAfterChange() {
        guard automaticMirroring, ReviewNotesSyncSettings.enabled,
              ReviewNotesSyncSettings.ledgerEnabled,
              ReviewNotesSyncSettings.exportOnChange else { return }
        AutomaticReviewExports.shared.enqueue("ledger") {
            _ = await ReviewLedgerSync.export(store: self, repositories: ConfigurationStore.shared.repositories, includeLegacyFileCounts: false)
        }
    }

    private func mirrorDocumentsAfterChange() {
        guard automaticMirroring, ReviewNotesSyncSettings.enabled,
              ReviewNotesSyncSettings.documentsEnabled,
              ReviewNotesSyncSettings.exportOnChange else { return }
        AutomaticReviewExports.shared.enqueue("documents") {
            _ = await ReviewDocumentSync.export(store: self, repositories: ConfigurationStore.shared.repositories,
                                                onlyChanged: true)
        }
    }

    /// After a failed read: save from now on, starting with the reviews made since. The unreadable
    /// file was copied beside itself when it failed to load.
    func saveDespiteUnreadableFile() {
        guard readFailed else { return }
        readFailed = false
        saveReviews()
    }

    /// Read the file again, as after restoring it, keeping the reviews made while it was unreadable
    func retryUnreadableFile() {
        guard readFailed else { return }
        let madeMeanwhile = reviewedPRs
        loadReviews()
        guard !readFailed else {
            reviewedPRs = madeMeanwhile
            return
        }
        let known = Set(reviewedPRs.map(\.id))
        let missing = madeMeanwhile.filter { !known.contains($0.id) }
        guard !missing.isEmpty else { return }
        reviewedPRs = (reviewedPRs + missing).sorted { $0.reviewedAt > $1.reviewedAt }
        saveReviews()
    }

    /// Reload from disk
    func reload() {
        flushPendingWrites()
        loadReviews()
    }
}

/// Writes reviewedPRs.json on a serial background queue so encoding several megabytes of reviews
/// never stalls the main actor. Saves that arrive while one waits out `delay` replace its
/// snapshot, so a burst of mutations becomes one write of the latest state. Snapshots are written
/// in request order, each with an atomic replacement. Pending data is flushed synchronously when
/// the app terminates, because a task started from `willTerminate` would not get to run.
///
/// `@unchecked Sendable`: `pending` and `isScheduled` are only read or written on `queue`.
final class ReviewIndexWriter: @unchecked Sendable {
    typealias Completion = @Sendable ((any Error)?) -> Void

    private let storage: StorageProvider
    private let delay: TimeInterval
    private let queue = DispatchQueue(label: "com.verdi.reviewed-prs-writer", qos: .utility)
    private var pending: (encode: @Sendable () throws -> Data, completion: Completion)?
    private var isScheduled = false
    private var terminationObserver: (any NSObjectProtocol)?

    init(storage: StorageProvider, delay: TimeInterval) {
        self.storage = storage
        self.delay = delay
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil
        ) { [weak self] _ in
            self?.flush()
        }
    }

    deinit {
        if let terminationObserver { NotificationCenter.default.removeObserver(terminationObserver) }
    }

    func enqueue(_ encode: @escaping @Sendable () throws -> Data, completion: @escaping Completion) {
        queue.async { [self] in
            pending = (encode, completion)
            guard !isScheduled else { return }
            isScheduled = true
            queue.asyncAfter(deadline: .now() + delay) { [self] in writePending() }
        }
    }

    func flush() {
        queue.sync { writePending() }
    }

    private func writePending() {
        isScheduled = false
        guard let pending else { return }
        self.pending = nil
        do {
            try storage.save(pending.encode())
            pending.completion(nil)
        } catch {
            pending.completion(error)
        }
    }
}

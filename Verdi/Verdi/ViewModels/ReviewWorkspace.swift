import Foundation
import Observation

/// Where the diff window should scroll, set by the review screen before it opens the window
struct DiffNavigationTarget: Equatable {
    let file: String
    let line: Int?
    /// Changes on every request, so asking for the same line twice scrolls twice
    let id = UUID()
}

/// One review's findings and saved context, shared by its review screen and its diff window.
///
/// Both surfaces read and change the same `findingState`, so a finding selected, edited or
/// posted in one is the same in the other, and nothing can be posted twice.
@MainActor
@Observable
final class ReviewWorkspace {
    let reviewId: UUID
    let findingState = ReviewFindingState()
    private(set) var reviewContent = ""
    private(set) var proseBlocks: [ReviewMarkdownBlock] = []
    private(set) var resolvedFindings: [ResolvedFinding] = []
    private(set) var contextPack: ReviewContextPack?
    private(set) var investigations: [UUID: FindingInvestigation] = [:]
    private(set) var severityScheme: SeverityScheme = .standard
    /// Current GitHub discussion for reviews saved before conversation snapshots
    private(set) var legacyConversation: ReviewConversationSnapshot?
    /// Current GitHub discussion, fetched when the diff window opens; nil until then or on failure
    private(set) var liveConversation: ReviewConversationSnapshot?
    private(set) var isLoaded = false
    /// The diff window's diff, kept so reopening the window shows it at once
    private(set) var diff: PRDiff?
    /// New-side lines GitHub can comment on, per file of `diff`, computed once for per-row checks
    private(set) var commentableLinesByFile: [String: Set<Int>] = [:]
    var diffTarget: DiffNavigationTarget?
    /// Findings the reader chose to post although an existing GitHub comment matched them
    var postAnywayFindingIds: Set<UUID> = []
    /// Findings the reader chose to add to the matching GitHub thread as a reply, with the REST
    /// id of that thread's first comment. Held here so the findings list and the diff window
    /// post them the same way.
    var threadReplyTargets: [UUID: Int] = [:]
    /// The short reply drafted for each of those findings
    var threadReplyDrafts: [UUID: ThreadReplyDraft] = [:]

    /// A reply still being drafted would post as the finding's full comment, so posting waits
    var isDraftingThreadReply: Bool { threadReplyDrafts.values.contains(.drafting) }

    /// What posting sends for the findings that join an existing thread
    var threadReplies: [UUID: ThreadReply] {
        threadReplyTargets.reduce(into: [:]) { replies, target in
            var body: String?
            // An emptied draft is no draft: GitHub refuses an empty reply
            if case .ready(let text) = threadReplyDrafts[target.key],
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { body = text }
            replies[target.key] = ThreadReply(rootCommentId: target.value, body: body)
        }
    }
    /// The external-comment check spends a model call. Its answer is kept for the discussion
    /// snapshot and the findings it compared, so reopening the review or saving an edited
    /// comment does not pay for it again.
    @ObservationIgnored
    private var externalCommentCheck: (key: ExternalCommentCheckKey, matches: [UUID: [ExternalCommentDuplicate]])?
    /// Reaches GitHub for the discussion; a hosted test supplies it offline instead
    @ObservationIgnored
    var fetchConversation: (_ repoPath: String, _ prNumber: String) async -> ReviewConversationSnapshot? = {
        await ReviewConversationService.fetch(repoPath: $0, prNumber: $1)
    }

    /// Reaches GitHub for the diff at the reviewed commit; a hosted test supplies it offline instead
    @ObservationIgnored
    var fetchDiff: (_ review: ReviewedPR) async -> PRDiff? = { review in
        try? await DiffFetcher.fetchCachedParsedDiff(
            prNumber: review.prNumber, repoPath: review.repoPath, commitSha: review.commitSha
        )
    }

    /// Loads the diff once for the review's rows and the triage deck; the diff window keeps its own
    func loadDiff(for review: ReviewedPR) async {
        guard diff == nil, let fetched = await fetchDiff(review), !Task.isCancelled else { return }
        rememberDiff(fetched)
    }

    init(reviewId: UUID) {
        self.reviewId = reviewId
    }

    /// Reads the saved review. The first load sets the findings; later loads refresh the saved
    /// context and posted marks but keep in-progress selections and edits.
    func load(_ review: ReviewedPR, store: ReviewedPRStore) async {
        let snapshot = await ReviewScreenDataLoader.shared.load(
            reviewFileURL: store.reviewFilePath(for: review),
            recoverLegacyResolvedFindings: review.findingOutcomes?.resolved == nil
        )
        guard !Task.isCancelled else { return }
        let postedIds = store.postedRecommendationIds(for: review.id)
        if isLoaded {
            for index in findingState.recommendations.indices
            where postedIds.contains(findingState.recommendations[index].id.uuidString) {
                findingState.recommendations[index].isApplied = true
                findingState.recommendations[index].isApproved = false
            }
        } else {
            var parsed = snapshot.recommendations
            for index in parsed.indices where postedIds.contains(parsed[index].id.uuidString) {
                parsed[index].isApplied = true
            }
            findingState.recommendations = parsed
        }
        reviewContent = snapshot.markdown
        proseBlocks = snapshot.proseBlocks
        resolvedFindings = snapshot.resolvedFindings
        contextPack = snapshot.contextPack
        investigations = snapshot.investigations
        severityScheme = SeveritySchemeSettings.scheme(forRepoPath: review.repoPath)
        isLoaded = true
    }

    func loadLegacyConversation(for review: ReviewedPR) async {
        guard review.conversation == nil, legacyConversation == nil else { return }
        legacyConversation = await fetchConversation(review.repoPath, review.prNumber)
    }

    func loadLiveConversation(for review: ReviewedPR) async {
        if let fetched = await fetchConversation(review.repoPath, review.prNumber) {
            liveConversation = fetched
        }
    }

    func rememberDiff(_ diff: PRDiff) {
        self.diff = diff
        commentableLinesByFile = Dictionary(
            diff.files.map { ($0.displayPath, PRRecommendation.commentableLines(in: $0)) },
            uniquingKeysWith: { $0.union($1) }
        )
    }

    /// Keeps a refresh made in the Discussion tab, so the diff shows the same comments
    func updateLiveConversation(_ snapshot: ReviewConversationSnapshot) {
        liveConversation = snapshot
    }

    func conversation(for review: ReviewedPR) -> ReviewConversationSnapshot? {
        review.conversation ?? legacyConversation
    }

    /// The kept answer, also for fewer findings than were checked: deleting or dropping a finding
    /// does not change what the others matched.
    func externalCommentMatches(for key: ExternalCommentCheckKey) -> [UUID: [ExternalCommentDuplicate]]? {
        guard let externalCommentCheck, externalCommentCheck.key.capturedAt == key.capturedAt,
              key.findingIds.isSubset(of: externalCommentCheck.key.findingIds) else { return nil }
        return externalCommentCheck.matches.filter { key.findingIds.contains($0.key) }
    }

    func rememberExternalCommentMatches(_ matches: [UUID: [ExternalCommentDuplicate]],
                                        for key: ExternalCommentCheckKey) {
        externalCommentCheck = (key, matches)
    }
}

/// What an external-comment check compared: one discussion snapshot and a set of findings.
/// Comment text is left out on purpose; editing a finding's comment does not ask again.
struct ExternalCommentCheckKey: Hashable {
    let capturedAt: Date
    let findingIds: Set<UUID>

    init(conversation: ReviewConversationSnapshot, recommendations: [PRRecommendation]) {
        capturedAt = conversation.capturedAt
        findingIds = Set(recommendations.map(\.id))
    }
}

/// App-owned workspaces, so a diff window and the review screen find the same one by review id.
///
/// Only the most recently used reviews are kept. A screen looks its workspace up on every render
/// rather than holding it, so after an eviction both surfaces load the same new workspace.
@MainActor
final class ReviewWorkspaceRegistry {
    static let shared = ReviewWorkspaceRegistry()

    private let capacity: Int
    private var workspaces: [UUID: ReviewWorkspace] = [:]
    private var recentIds: [UUID] = []
    private var pinCounts: [UUID: Int] = [:]

    init(capacity: Int = 24) {
        self.capacity = capacity
    }

    func workspace(for reviewId: UUID) -> ReviewWorkspace {
        recentIds.removeAll { $0 == reviewId }
        recentIds.append(reviewId)
        if let workspace = workspaces[reviewId] { return workspace }
        let workspace = ReviewWorkspace(reviewId: reviewId)
        workspaces[reviewId] = workspace
        while recentIds.count > capacity,
              let index = recentIds.firstIndex(where: { $0 != reviewId && pinCounts[$0] == nil }) {
            workspaces[recentIds.remove(at: index)] = nil
        }
        return workspace
    }

    /// The workspace of a review a window has loaded, without creating one or changing its
    /// place in the eviction order; nil when no window has it
    func loadedWorkspace(for reviewId: UUID) -> ReviewWorkspace? {
        guard let workspace = workspaces[reviewId], workspace.isLoaded else { return nil }
        return workspace
    }

    /// Keeps a review's workspace while a diff window shows it. The window does not re-read the
    /// registry until something it observes changes, so an eviction left it on a detached
    /// workspace and then handed it an empty one that never loaded, losing unposted edits.
    func pin(_ reviewId: UUID) {
        pinCounts[reviewId, default: 0] += 1
    }

    func unpin(_ reviewId: UUID) {
        guard let count = pinCounts[reviewId] else { return }
        pinCounts[reviewId] = count > 1 ? count - 1 : nil
    }
}

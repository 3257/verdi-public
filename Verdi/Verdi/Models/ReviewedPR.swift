import Foundation

/// Represents a PR that has been reviewed with a configured AI provider.
struct ReviewedPR: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var prNumber: String        // e.g., "5390"
    var prTitle: String         // PR title
    var prURL: URL              // Full GitHub URL
    var repoPath: String        // Repository path (e.g., "owner/repo-name")
    var author: String          // PR author
    var reviewedAt: Date        // When review was completed
    /// Most recent metadata change mirrored by the compact review ledger.
    var lastUpdatedAt: Date? = nil
    var reviewFilePath: String  // Relative path to markdown file in reviews folder
    var commitSha: String?      // The commit SHA that was reviewed (head ref at review time)
    /// A later head whose PR diff has the same added and removed lines as at `commitSha`: the
    /// base branch was merged in, or the PR was rebased, and the watcher kept this review.
    var sameChangeThroughSha: String? = nil
    var postedRecommendationIds: [String] = []  // UUIDs of recommendations posted to GitHub
    /// GitHub comment id per posted inline finding (finding UUID string), so its thread is found
    /// exactly when outcomes are read back; nil for older reviews, which fall back to the title.
    var postedCommentIds: [String: Int]?
    /// Count only: enough for the ledger, without retaining finding text there.
    var ledgerFindingCount: Int? = nil
    /// Selected size tier, kept here so the metadata-only ledger needs no context pack.
    var reviewTier: String? = nil
    /// Provider identity is separate from model aliases; nil means a legacy/unknown provider.
    var providerType: PRReviewProviderType? = nil
    /// UUIDs the user rejected from this review; optional for old records.
    var rejectedRecommendationIds: [String]? = nil
    /// GitHub review event the user posted, if the review had a submitted verdict.
    var postedVerdict: String? = nil
    /// Whether the posting account's approval on GitHub covers this review, as the approval bar
    /// last found it; nil until looked up. Saved so the list shows approvals without asking GitHub per row.
    var approvedOnGitHub: Bool?
    var usage: ReviewUsage?     // Cost and tokens reported by the provider, when it reports them
    /// A compact snapshot of the live review, retained after the In progress row disappears.
    /// Older reviews decode without it, as this field is optional.
    var effort: ReviewEffortRecord? = nil
    var findingOutcomes: FindingOutcomes?        // Set by incremental reviews: how the previous findings fared
    var carriedRecommendationIds: [String]?      // Still-open findings carried over from the previous review
    var fate: PRFate?            // What became of the PR: open, merged or closed, last checked when
    /// GitHub discussion as it existed when this review started. This is deliberately a snapshot:
    /// later replies belong to "since this review", not to the evidence the reviewer originally saw.
    var conversation: ReviewConversationSnapshot?
    /// The agents' verdict on each unresolved inline thread in `conversation`, keyed by thread id;
    /// nil on reviews saved before this was asked, or when no agent returned a readable block
    var threadStatuses: [FindingStatusEntry]?

    /// Display name for the sidebar
    var displayName: String {
        "#\(prNumber) - \(prTitle)"
    }

    /// Short display name
    var shortName: String {
        "#\(prNumber)"
    }

    /// Short commit SHA (first 7 chars)
    var shortCommitSha: String? {
        commitSha.map { String($0.prefix(7)) }
    }

    /// Includes verdict-only submissions and older reviews that recorded posted finding IDs.
    var hasPostedReview: Bool {
        !postedRecommendationIds.isEmpty || !(postedVerdict?.isEmpty ?? true)
    }

    /// Recover the follow-up's basis without accidentally borrowing another PR's posting state.
    func previousReview(in reviews: [ReviewedPR]) -> ReviewedPR? {
        guard let sinceSha = findingOutcomes?.sinceSha else { return nil }
        return reviews.filter {
            $0.id != id && $0.prNumber == prNumber && $0.repoPath.lowercased() == repoPath.lowercased()
                && $0.commitSha?.lowercased() == sinceSha.lowercased() && $0.reviewedAt <= reviewedAt
        }.max { $0.reviewedAt < $1.reviewedAt }
    }

    /// Approved from Verdi, or on GitHub as last looked up
    var hasApproval: Bool {
        ReviewApproval.approvedFromVerdi(self) || approvedOnGitHub == true
    }

    /// The seal is kept for an approval, so a finished review and an approved one read differently
    var icon: String {
        hasApproval ? "checkmark.seal.fill" : "doc.text.magnifyingglass"
    }
}

// MARK: - Saved Review Effort

/// Durable counterpart to the live In progress screen. This answers "what did this review
/// actually do?" without retaining a mutable, potentially very large running-review object.
struct ReviewEffortRecord: Codable, Hashable, Sendable {
    struct Agent: Codable, Hashable, Identifiable, Sendable {
        enum Outcome: String, Codable, Hashable, Sendable {
            case completed, failed, incomplete
        }

        var area: ReviewFocusArea
        var outcome: Outcome
        var recommendationCount: Int?
        var failureMessage: String?
        var usage: ReviewUsage?

        var id: ReviewFocusArea { area }
    }

    struct LogEntry: Codable, Hashable, Identifiable, Sendable {
        enum Kind: String, Codable, Hashable, Sendable {
            case phase, narration, toolCall, agentStarted, agentFinished, failure, status
        }

        var id: Int
        var kind: Kind
        var area: ReviewFocusArea?
        var text: String
    }

    var startedAt: Date
    var completedAt: Date
    /// The configured provider effort level (or "Default" if the provider chose its default).
    var configuredEffort: String
    var toolCallCount: Int
    var filesReadCount: Int
    var agents: [Agent]
    /// Bounded, structured progress history: at most the same 400 entries shown live.
    var logEntries: [LogEntry]

    var duration: TimeInterval { completedAt.timeIntervalSince(startedAt) }

    var activitySummary: String {
        var parts = ["\(toolCallCount) tool call\(toolCallCount == 1 ? "" : "s")"]
        if filesReadCount > 0 { parts.append("\(filesReadCount) file\(filesReadCount == 1 ? "" : "s") read") }
        if !agents.isEmpty { parts.append("\(agents.count) agent\(agents.count == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Review Conversation

/// An immutable record of the GitHub conversation that informed a review.
struct ReviewConversationSnapshot: Codable, Hashable, Sendable {
    var capturedAt: Date
    var threads: [ReviewConversationThread]
    var commits: [ReviewHistoryCommit] = []
    /// GitHub connections are currently fetched in one bounded page. Keep that limitation visible
    /// instead of silently presenting a partial snapshot as complete.
    var isTruncated: Bool = false

    private enum CodingKeys: String, CodingKey { case capturedAt, threads, commits, isTruncated }

    init(capturedAt: Date, threads: [ReviewConversationThread], commits: [ReviewHistoryCommit] = [], isTruncated: Bool = false) {
        self.capturedAt = capturedAt
        self.threads = threads
        self.commits = commits
        self.isTruncated = isTruncated
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        capturedAt = try container.decode(Date.self, forKey: .capturedAt)
        threads = try container.decode([ReviewConversationThread].self, forKey: .threads)
        commits = try container.decodeIfPresent([ReviewHistoryCommit].self, forKey: .commits) ?? []
        isTruncated = try container.decodeIfPresent(Bool.self, forKey: .isTruncated) ?? false
    }

    var openThreadCount: Int { threads.filter(\.isOpenInlineThread).count }
    /// Inline threads nobody resolved, outdated ones included: a push that moves a commented line
    /// makes its thread outdated whether or not it was fixed
    var unresolvedInlineThreads: [ReviewConversationThread] {
        threads.filter { $0.kind == .inline && !$0.isResolved && !$0.comments.isEmpty }
    }
    var commentCount: Int { threads.reduce(0) { $0 + $1.comments.count } }

    /// Line-addressable discussion that can be placed beside the reviewed diff. General comments
    /// and review summaries stay in the Discussion sheet because they have no honest code location.
    var diffThreads: [ReviewConversationThread] {
        threads.filter { thread in
            thread.kind == .inline && thread.filePath != nil && thread.line != nil && !thread.comments.isEmpty
        }
    }

    /// Comments in this later fetch that the earlier snapshot did not have, so the diff can
    /// mark what arrived after the review without hiding the thread it belongs to
    func commentIDs(newSince earlier: ReviewConversationSnapshot) -> Set<String> {
        let known = Set(earlier.threads.flatMap(\.comments).map(\.id))
        return Set(threads.flatMap(\.comments).map(\.id)).subtracting(known)
    }

    /// New comments and inline-thread state changes found in a later fetch. The original snapshot
    /// is never rewritten; a state-only change becomes a card with no repeated comment body.
    func changes(since earlier: ReviewConversationSnapshot) -> [ReviewConversationThread] {
        let known = Set(earlier.threads.flatMap(\.comments).map(\.id))
        let earlierThreads = Dictionary(uniqueKeysWithValues: earlier.threads.map { ($0.id, $0) })
        return threads.compactMap { thread in
            let additions = thread.comments.filter { !known.contains($0.id) }
            var copy = thread
            copy.comments = additions
            if let previous = earlierThreads[thread.id], thread.kind == .inline {
                if previous.isResolved != thread.isResolved {
                    copy.changeSummary = thread.isResolved ? "Resolved since review" : "Reopened since review"
                } else if previous.isOutdated != thread.isOutdated {
                    copy.changeSummary = thread.isOutdated ? "Became outdated since review" : "Current again since review"
                }
            }
            guard !copy.comments.isEmpty || copy.changeSummary != nil else { return nil }
            return copy
        }
    }
}

struct ReviewHistoryCommit: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var message: String
    var author: String
    var committedAt: Date
    var url: URL?
}

struct ReviewConversationThread: Identifiable, Codable, Hashable, Sendable {
    enum Kind: String, Codable, Hashable, Sendable {
        case general
        case reviewSummary
        case inline
    }

    var id: String
    var kind: Kind
    var filePath: String?
    var line: Int?
    var isResolved: Bool = false
    var isOutdated: Bool = false
    /// APPROVED, CHANGES_REQUESTED, COMMENTED, etc. Only present for review summaries.
    var reviewState: String?
    var comments: [ReviewConversationComment]
    /// Transient description used by the live "Since this review" lane.
    var changeSummary: String? = nil

    var isOpenInlineThread: Bool {
        kind == .inline && !isResolved && !isOutdated
    }
}

struct ReviewConversationComment: Identifiable, Codable, Hashable, Sendable {
    enum AuthorKind: String, Codable, Hashable, Sendable {
        case person
        case bot
    }

    var id: String
    /// REST API numeric id used by GitHub's reply endpoint; older snapshots may not have it.
    var databaseId: Int? = nil
    var author: String
    var authorKind: AuthorKind
    var body: String
    var createdAt: Date
    var url: URL?
    /// The parent review-comment id when this is a reply in an inline thread.
    var inReplyToId: String? = nil
}

// MARK: - PR Fate

/// What became of a reviewed PR, as `gh pr view` last reported it. Optional on `ReviewedPR` so
/// older saved reviews, which never recorded this, still decode with `fate == nil`.
struct PRFate: Codable, Hashable, Sendable {
    enum State: String, Codable, Sendable {
        case open, merged, closed

        /// Display label shared by the row badge, the filter and the tour
        var label: String {
            switch self {
            case .open: "Open"
            case .merged: "Merged"
            case .closed: "Closed"
            }
        }
    }

    var state: State
    var mergedAt: Date?
    var closedAt: Date?
    /// When this fate was last fetched from GitHub, so the refresher can throttle re-checks
    var checkedAt: Date

    /// Merged and closed are final: gh will never report a different state for the same PR again,
    /// so the fetcher can stop asking about it.
    var isSettled: Bool {
        state == .merged || state == .closed
    }
}

// MARK: - Review Usage

/// Cost and token usage for one review, as reported by the provider's final result.
/// Parallel reviews sum the usage of every agent.
struct ReviewUsage: Codable, Hashable, Sendable {
    var costUSD: Double = 0
    /// True when Verdi calculated the amount from provider token rates because the CLI did not
    /// report a billed dollar total. Codex ChatGPT-account usage is the main case.
    var costIsEstimated: Bool = false
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    /// Prompt tokens served from the prompt cache
    var cacheReadTokens: Int = 0
    /// Prompt tokens written to the prompt cache
    var cacheCreationTokens: Int = 0
    var durationMs: Int = 0
    /// Assistant turns (model round-trips)
    var turns: Int = 0
    /// Models that took part, e.g. ["claude-fable-5-1", "claude-haiku-4-5"]
    var models: [String] = []

    // MARK: - Codable migration

    /// `costIsEstimated` was added after reviews had already been saved. Decode every field with
    /// its default so one new usage detail can never make the entire review history disappear.
    private enum CodingKeys: String, CodingKey {
        case costUSD, costIsEstimated, inputTokens, outputTokens, cacheReadTokens
        case cacheCreationTokens, durationMs, turns, models
    }

    init(
        costUSD: Double = 0,
        costIsEstimated: Bool = false,
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        cacheReadTokens: Int = 0,
        cacheCreationTokens: Int = 0,
        durationMs: Int = 0,
        turns: Int = 0,
        models: [String] = []
    ) {
        self.costUSD = costUSD
        self.costIsEstimated = costIsEstimated
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheCreationTokens = cacheCreationTokens
        self.durationMs = durationMs
        self.turns = turns
        self.models = models
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        costUSD = try container.decodeIfPresent(Double.self, forKey: .costUSD) ?? 0
        costIsEstimated = try container.decodeIfPresent(Bool.self, forKey: .costIsEstimated) ?? false
        inputTokens = try container.decodeIfPresent(Int.self, forKey: .inputTokens) ?? 0
        outputTokens = try container.decodeIfPresent(Int.self, forKey: .outputTokens) ?? 0
        cacheReadTokens = try container.decodeIfPresent(Int.self, forKey: .cacheReadTokens) ?? 0
        cacheCreationTokens = try container.decodeIfPresent(Int.self, forKey: .cacheCreationTokens) ?? 0
        durationMs = try container.decodeIfPresent(Int.self, forKey: .durationMs) ?? 0
        turns = try container.decodeIfPresent(Int.self, forKey: .turns) ?? 0
        models = try container.decodeIfPresent([String].self, forKey: .models) ?? []
    }

    /// Everything the model read: fresh input plus both cache flavours
    var totalInputTokens: Int {
        inputTokens + cacheReadTokens + cacheCreationTokens
    }

    /// Input plus output
    var totalTokens: Int {
        totalInputTokens + outputTokens
    }

    /// Combine two usages, e.g. across parallel agents
    static func + (lhs: ReviewUsage, rhs: ReviewUsage) -> ReviewUsage {
        ReviewUsage(
            costUSD: lhs.costUSD + rhs.costUSD,
            costIsEstimated: lhs.costIsEstimated || rhs.costIsEstimated,
            inputTokens: lhs.inputTokens + rhs.inputTokens,
            outputTokens: lhs.outputTokens + rhs.outputTokens,
            cacheReadTokens: lhs.cacheReadTokens + rhs.cacheReadTokens,
            cacheCreationTokens: lhs.cacheCreationTokens + rhs.cacheCreationTokens,
            // Agents run concurrently, so wall time is the longest, not the sum
            durationMs: max(lhs.durationMs, rhs.durationMs),
            turns: lhs.turns + rhs.turns,
            models: Array(Set(lhs.models + rhs.models)).sorted()
        )
    }

    // MARK: Formatting

    /// Costs are US dollars; estimates are marked so they cannot be mistaken for a provider bill.
    private static let usLocale = Locale(identifier: "en_US")

    /// "$0.44"; sub-cent costs show three decimals so they don't read as zero
    var formattedCost: String {
        guard costUSD > 0 else { return "Cost unavailable" }
        let style = FloatingPointFormatStyle<Double>.Currency(code: "USD", locale: Self.usLocale)
        let amount = costUSD < 0.01
            ? costUSD.formatted(style.precision(.fractionLength(3)))
            : costUSD.formatted(style)
        return costIsEstimated ? "≈\(amount)" : amount
    }

    /// "41.8k" style token counts
    static func formatTokens(_ count: Int) -> String {
        let style = FloatingPointFormatStyle<Double>(locale: usLocale)
        switch count {
        case ..<1_000: return "\(count)"
        case ..<1_000_000: return (Double(count) / 1_000).formatted(style.precision(.fractionLength(0...1))) + "k"
        default: return (Double(count) / 1_000_000).formatted(style.precision(.fractionLength(1...2))) + "M"
        }
    }

    /// Compact one-liner: "$0.44 · 41.8k in (20.3k cached) · 86 out · 2 turns"
    var summary: String {
        var parts = [formattedCost, "\(Self.formatTokens(totalInputTokens)) in"]
        if cacheReadTokens > 0 {
            parts[1] += " (\(Self.formatTokens(cacheReadTokens)) cached)"
        }
        parts.append("\(Self.formatTokens(outputTokens)) out")
        if turns > 0 {
            parts.append("\(turns) turn\(turns == 1 ? "" : "s")")
        }
        return parts.joined(separator: " · ")
    }

    /// Shortest form for list rows: "$0.44 · 62k tokens"
    var shortSummary: String {
        "\(formattedCost) · \(Self.formatTokens(totalTokens)) tokens"
    }
}

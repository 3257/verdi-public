import Foundation

/// What the PR author did with one posted finding, read back from its GitHub review thread
struct PostedFindingOutcome: Codable, Equatable, Sendable {
    enum Label: String, Codable, CaseIterable, Sendable {
        case fixed
        case pushback
        case deferred
        case acknowledged
        case resolvedSilently = "resolved_silently"
        case repliedOther = "replied_other"
        case ignored
        /// Nobody has replied yet and the PR is still open
        case pending

        var title: String {
            switch self {
            case .fixed: "Fixed"
            case .pushback: "Pushback"
            case .deferred: "Deferred"
            case .acknowledged: "Acknowledged"
            case .resolvedSilently: "Resolved, no reply"
            case .repliedOther: "Other reply"
            case .ignored: "Ignored"
            case .pending: "Pending"
            }
        }
    }

    enum Match: String, Codable, Sendable {
        /// The thread starts with the comment id saved when Verdi posted the finding
        case commentId = "comment_id"
        /// Older reviews saved no id: the thread was started by the posting account and quotes the title
        case title
    }

    let findingId: UUID
    let label: Label
    /// The start of the author's replies, at most `PostedFindingOutcomeLabeler.replyLimit` characters
    let reply: String?
    let matchedBy: Match
}

/// One review's outcomes, as read when its PR was last checked. Saved beside the review as
/// `<review>.outcomes.json`; the git mirror does not export it, since replies are PR content.
struct PostedFindingOutcomes: Codable, Equatable, Sendable {
    var checkedAt: Date
    /// The PR's state when the threads were read
    var prState: PRFate.State
    var outcomes: [PostedFindingOutcome]
    /// GitHub had more threads or comments than one request reads, so some findings may be missing
    var isTruncated: Bool

    static let schemaVersion: StorageSchema.Version = 1

    static func url(forReviewFile reviewFile: URL) -> URL {
        reviewFile.deletingPathExtension().appendingPathExtension("outcomes.json")
    }

    static func load(from data: Data) throws -> PostedFindingOutcomes {
        try StorageSchema.decode(Self.self, from: data, version: schemaVersion, decoder: ReviewContextPack.decoder)
    }

    func encoded() throws -> Data {
        try StorageSchema.encode(self, version: Self.schemaVersion, encoder: ReviewContextPack.encoder)
    }
}

/// A GitHub review thread reduced to what labelling needs
struct ReviewThreadRecord: Equatable, Sendable {
    struct Comment: Equatable, Sendable {
        let databaseId: Int?
        let login: String?
        let isBot: Bool
        let body: String
    }

    let isResolved: Bool
    let isOutdated: Bool
    let comments: [Comment]
}

/// Labels a thread from what happened to it. The rules come from labelling 771 posted findings by
/// hand-checked keyword matching; "fixed" relies on GitHub marking the line outdated or on a
/// fix-like reply, and a line can change for other reasons, so it is an estimate.
enum PostedFindingOutcomeLabeler {
    static let replyLimit = 220

    private static let pushbackPattern = [
        #"not (a|an) (real )?(issue|problem|bug)"#, "intended", "intentional", "on purpose", "by design",
        "disagree", "false positive", #"not (needed|necessary|applicable|relevant)"#, "pre-?existing",
        "out of scope", "not part of", #"expected behaviou?r"#, "works as", "that's fine", "this is fine",
        "is ok", "is fine", "no need"
    ].joined(separator: "|")
    private static let deferredPattern = [
        #"follow[- ]?up"#, "later", #"separate (ticket|pr)"#, #"another (ticket|pr)"#,
        #"next (pr|ticket|iteration)"#, "defer", "future", "backlog", "tech debt", "todo", #"#\d{4,}"#
    ].joined(separator: "|")
    /// A ticket key such as ABC-123; case-sensitive, so ordinary hyphenated words do not count
    private static let ticketPattern = #"\b[A-Z][A-Z0-9]+-\d+\b"#
    private static let fixedPattern = [
        #"\b(fixed|done|addressed|updated|added|changed|removed|resolved|good catch|nice catch|pushed|applied)\b"#,
        #"\b[0-9a-f]{7,40}\b"#
    ].joined(separator: "|")
    private static let acknowledgedPattern =
        #"\b(thanks|thank you|agreed|agree|valid|right|good point|makes sense|will do|on it)\b"#

    /// Replies come from people other than the poster; bots do not count as the author acting
    static func label(
        _ thread: ReviewThreadRecord, poster: String?, prIsOpen: Bool
    ) -> (label: PostedFindingOutcome.Label, reply: String?) {
        let poster = poster?.lowercased()
        let replies = thread.comments.dropFirst()
            .filter { !$0.isBot && $0.login?.lowercased() != poster }
            .map(\.body)
        let text = replies.joined(separator: " ")
        let reply = replies.isEmpty ? nil : String(text.replacing("\n", with: " ").prefix(replyLimit))
        let hasReplies = !replies.isEmpty

        let label: PostedFindingOutcome.Label
        if hasReplies && matches(pushbackPattern, text) {
            label = .pushback
        } else if hasReplies && !matches(fixedPattern, text)
                    && (matches(deferredPattern, text) || matches(ticketPattern, text, caseSensitive: true)) {
            label = .deferred
        } else if thread.isOutdated || (hasReplies && matches(fixedPattern, text)) {
            label = .fixed
        } else if hasReplies && matches(acknowledgedPattern, text) {
            label = .acknowledged
        } else if thread.isResolved {
            label = .resolvedSilently
        } else if hasReplies {
            label = .repliedOther
        } else {
            label = prIsOpen ? .pending : .ignored
        }
        return (label, reply)
    }

    private static func matches(_ pattern: String, _ text: String, caseSensitive: Bool = false) -> Bool {
        var options: String.CompareOptions = [.regularExpression]
        if !caseSensitive { options.insert(.caseInsensitive) }
        return text.range(of: pattern, options: options) != nil
    }
}

/// Pairs a review's posted findings with GitHub threads: by the comment id saved at posting, then,
/// for findings that have none, by title among threads the posting account started.
enum PostedFindingOutcomeMatcher {
    static func outcomes(
        review: ReviewedPR,
        findings: [PRRecommendation],
        threads: [ReviewThreadRecord],
        poster: String?,
        prIsOpen: Bool
    ) -> [PostedFindingOutcome] {
        let posted = Set(review.postedRecommendationIds)
        let savedIds = review.postedCommentIds ?? [:]
        var findingByComment: [Int: UUID] = [:]
        for (finding, comment) in savedIds {
            if let id = UUID(uuidString: finding), posted.contains(finding) { findingByComment[comment] = id }
        }

        var results: [PostedFindingOutcome] = []
        var usedThreads = Set<Int>()
        var labelled = Set<UUID>()
        for (index, thread) in threads.enumerated() {
            guard let commentId = thread.comments.first?.databaseId,
                  let finding = findingByComment[commentId], labelled.insert(finding).inserted else { continue }
            usedThreads.insert(index)
            results.append(outcome(finding, thread, .commentId, poster: poster, prIsOpen: prIsOpen))
        }

        guard let poster = poster?.lowercased() else { return results }
        let fallback = findings.filter { posted.contains($0.id.uuidString) && savedIds[$0.id.uuidString] == nil }
        for finding in fallback where !labelled.contains(finding.id) {
            let title = String(normalized(finding.title).prefix(70))
            guard !title.isEmpty else { continue }
            let match = threads.indices.first { index in
                guard !usedThreads.contains(index), let first = threads[index].comments.first,
                      first.login?.lowercased() == poster else { return false }
                return String(normalized(first.body).prefix(600)).contains(title)
            }
            guard let match else { continue }
            usedThreads.insert(match)
            labelled.insert(finding.id)
            results.append(outcome(finding.id, threads[match], .title, poster: poster, prIsOpen: prIsOpen))
        }
        return results
    }

    private static func outcome(
        _ finding: UUID, _ thread: ReviewThreadRecord, _ match: PostedFindingOutcome.Match,
        poster: String?, prIsOpen: Bool
    ) -> PostedFindingOutcome {
        let result = PostedFindingOutcomeLabeler.label(thread, poster: poster, prIsOpen: prIsOpen)
        return PostedFindingOutcome(findingId: finding, label: result.label, reply: result.reply, matchedBy: match)
    }

    /// Lowercase words and digits only, so Markdown and the severity prefix of a posted comment do not matter
    static func normalized(_ text: String) -> String {
        text.lowercased()
            .replacing(/[^a-z0-9]+/, with: " ")
            .trimmingCharacters(in: .whitespaces)
    }
}

extension ReviewConversationThread {
    /// The review's own finding that this thread's first comment posted, so the diff can say the
    /// thread repeats the finding beside it. By the comment id saved at posting; without one, by
    /// the bold title a posted finding's comment starts with, in the finding's file.
    func postedFinding(savedCommentIds: [String: Int]?, findings: [PRRecommendation]) -> PRRecommendation? {
        guard kind == .inline, let first = comments.first else { return nil }
        let posted = findings.filter(\.isApplied)
        if let commentId = first.databaseId,
           let match = posted.first(where: { savedCommentIds?[$0.id.uuidString] == commentId }) {
            return match
        }
        return posted.first {
            savedCommentIds?[$0.id.uuidString] == nil && $0.file == filePath && first.body.hasPrefix($0.postedTitleHeading)
        }
    }
}

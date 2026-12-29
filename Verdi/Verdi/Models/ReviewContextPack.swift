import Foundation

// MARK: - Agent Context

/// What one agent learned about the PR, written by the agent itself at the end of its review
struct ReviewAgentContext: Codable, Equatable, Sendable {
    /// "Bugs & Logic", "Bugs & Logic · Security", or "Single agent"
    var label: String
    /// Lead focus area for parallel agents; nil for a single pass
    var leadArea: ReviewFocusArea?
    /// Model alias used, empty when the CLI default was inherited
    var model: String
    /// Provider session id, so a later step can resume the agent with its full memory
    var sessionId: String?
    /// The agent's own context summary (PR intent, key symbols, files read, open questions)
    var summary: String
}

// MARK: - Context Pack

/// Everything a later pass on the same PR needs so it does not pay for the exploration again:
/// saved next to the review markdown as `<review>.context.json`
struct ReviewContextPack: Codable, Equatable, Sendable {
    var version = 1
    var prNumber: String
    var repoPath: String
    var prURL: URL
    var prTitle: String
    /// Provider that created the saved session. Old packs intentionally remain non-resumable.
    var providerType: PRReviewProviderType? = nil
    /// Commit that was reviewed
    var headSha: String?
    var baseBranch: String?
    var mergeBaseSha: String?
    var changedFiles: [String]
    /// Tier the review ran at (`ReviewTier.rawValue`) and its log line
    var tier: String?
    var planSummary: String?
    var agents: [ReviewAgentContext]
    var createdAt: Date
    /// Directory the agents ran in; some providers key sessions by it, so resuming needs the same cwd
    var workingDirectory: String?
    /// True when the review ran without a local clone; nil for older packs and clone-backed reviews
    var reviewedWithoutLocalClone: Bool?
    /// The PR description and media the agents were given; nil when the option was off, and for older packs
    var descriptionEvidence: ReviewDescriptionEvidence.Summary?
    /// Stacked PRs whose diffs the agents were given; nil when there were none, and for older packs
    var stackedPRs: [StackedPR]?
    /// Set when the provider loaded instruction files from the checkout although the PR changes
    /// them, so the PR may have instructed its own reviewer; nil otherwise, and for older packs
    var instructionWarning: String? = nil

    /// `instructionWarning` for a person who is about to post: what the reviewer loaded, with
    /// the files when the warning names them, and what to do about it
    var instructionWarningNotice: String? {
        guard var text = instructionWarning?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        // The review log's own wording around the same sentence
        let (prefix, suffix) = ("Warning: ", " Read its findings with that in mind.")
        if text.hasPrefix(prefix) { text.removeFirst(prefix.count) }
        if text.hasSuffix(suffix) { text.removeLast(suffix.count) }
        if !text.hasSuffix(".") { text += "." }
        return "\(text) The pull request may have instructed its own reviewer. Check the findings before you post."
    }

    /// Whether the original reviewer's session can be resumed for a follow-up. Resuming needs both
    /// the original directory and an agent that actually recorded a session. Read by the
    /// recommendation list and by the diff, which must offer Resume under identical conditions.
    func canResumeReviewer(with provider: PRReviewProviderType) -> Bool {
        providerType == provider && workingDirectory != nil && agents.contains { $0.sessionId != nil }
    }

    /// Compatibility accessor for callers that predate provider-aware resume validation.
    @available(*, deprecated, message: "Pass the active provider to canResumeReviewer(with:)")
    var canResumeReviewer: Bool {
        workingDirectory != nil && agents.contains { $0.sessionId != nil }
    }

    /// Sibling of the review markdown: `foo.md` → `foo.context.json`
    static func url(forReviewFile reviewFile: URL) -> URL {
        reviewFile.deletingPathExtension().appendingPathExtension("context.json")
    }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Envelope version of `<review>.context.json`; `version` above describes the pack's own fields
    static let schemaVersion: StorageSchema.Version = 1

    static func load(from data: Data) throws -> ReviewContextPack {
        try StorageSchema.decode(ReviewContextPack.self, from: data, version: schemaVersion, decoder: decoder)
    }

    func encoded() throws -> Data {
        try StorageSchema.encode(self, version: Self.schemaVersion, encoder: Self.encoder)
    }

    /// All summaries joined for a prompt, labelled per agent
    var combinedSummary: String {
        agents
            .filter { !$0.summary.isEmpty }
            .map { "[\($0.label)]\n\($0.summary)" }
            .joined(separator: "\n\n")
    }
}

// MARK: - Context Summary Block

/// The `<context_summary>` block agents append after their recommendations
enum ContextSummaryParser {
    static let openTag = "<context_summary>"
    static let closeTag = "</context_summary>"

    /// Appended to every review prompt after the recommendation format
    static let promptInstructions = """

    CONTEXT SUMMARY (required, after the recommendations block). It is saved and handed to later \
    passes on this PR so they do not repeat your exploration:

    <context_summary>
    PR intent: one or two sentences on what the change does and why.
    Key symbols: the types and functions that matter, each with file:line, and who calls them.
    Read outside the diff: files you opened that were not in the diff, one line each on why they mattered.
    Open questions: anything you could not verify.
    </context_summary>

    Keep it under 15 lines. Plain text, no findings, no markdown headings.
    """

    /// The block's inner text, trimmed; nil when absent or empty
    static func extract(from content: String) -> String? {
        guard let start = content.range(of: openTag), let end = content.range(of: closeTag, range: start.upperBound..<content.endIndex) else {
            return nil
        }
        let inner = content[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return inner.isEmpty ? nil : inner
    }

    /// Content without the block (all occurrences), trimmed
    static func strip(from content: String) -> String {
        var cleaned = content
        while let start = cleaned.range(of: openTag), let end = cleaned.range(of: closeTag, range: start.upperBound..<cleaned.endIndex) {
            cleaned.removeSubrange(start.lowerBound..<end.upperBound)
        }
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

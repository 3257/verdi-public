import Foundation
import CryptoKit

/// Severity level for a PR recommendation
enum RecommendationSeverity: String, Codable, CaseIterable, Sendable {
    case critical = "critical"
    case warning = "warning"
    case suggestion = "suggestion"
    case nitpick = "nitpick"

    var icon: String {
        switch self {
        case .critical: return "exclamationmark.triangle.fill"
        case .warning: return "exclamationmark.circle.fill"
        case .suggestion: return "lightbulb.fill"
        // Not a pencil: that one is the Edit button
        case .nitpick: return "minus.circle.fill"
        }
    }

    var color: String {
        switch self {
        case .critical: return "red"
        case .warning: return "orange"
        case .suggestion: return "blue"
        case .nitpick: return "gray"
        }
    }

    var sortOrder: Int {
        switch self {
        case .critical: return 0
        case .warning: return 1
        case .suggestion: return 2
        case .nitpick: return 3
        }
    }
}

/// Confidence level for a recommendation
enum RecommendationConfidence: String, Codable, CaseIterable, Sendable {
    case high = "high"       // Verified in code
    case medium = "medium"   // Likely but not certain
    case low = "low"         // Possible issue
    case unknown = "unknown" // Evidence was not enough to assess confidence

    var label: String {
        switch self {
        case .high: "High confidence"
        case .medium: "Medium confidence"
        case .low: "Low confidence"
        case .unknown: "Confidence unknown"
        }
    }

    var explanation: String {
        switch self {
        case .high: "The reviewer says the issue was verified against the code. This is a qualitative evidence signal, not a calibrated probability."
        case .medium: "The evidence suggests an issue, but it is not fully confirmed. Verify it before acting. This is a qualitative signal, not a probability."
        case .low: "The issue is only possible and may be speculative. This signal is qualitative, not a probability."
        case .unknown: "The review did not provide enough evidence to assess confidence. Treat this finding as uncertain."
        }
    }

    /// One symbol at three levels, so confidence never looks like a verdict's seal
    var icon: String {
        switch self {
        case .high, .medium, .low: return "cellularbars"
        case .unknown: return "questionmark.diamond"
        }
    }

    /// How many of the symbol's bars are filled
    var iconLevel: Double? {
        switch self {
        case .high: 1
        case .medium: 0.67
        case .low: 0.34
        case .unknown: nil
        }
    }
}

/// Type of recommendation
enum RecommendationType: String, Codable, CaseIterable, Sendable {
    case bug = "bug"
    case security = "security"
    case performance = "performance"
    case style = "style"
    case documentation = "documentation"
    case refactoring = "refactoring"
    case testing = "testing"
    /// A team rule from the repository guidance, such as a feature-flag requirement. Without its
    /// own type, agents filed these as security, and authors pushed back on them four times as often.
    case policy
    case general = "general"

    var icon: String {
        switch self {
        case .bug: return "ladybug.fill"
        case .security: return "lock.shield.fill"
        case .performance: return "gauge.high"
        case .style: return "paintbrush.fill"
        case .documentation: return "doc.text.fill"
        case .refactoring: return "arrow.triangle.2.circlepath"
        // Not a seal: that one is the confirmed verdict
        case .testing: return "testtube.2"
        case .policy: return "checklist"
        case .general: return "text.bubble.fill"
        }
    }
}

/// A recommendation extracted from a Claude PR review
struct PRRecommendation: Identifiable, Codable, Equatable, Hashable, Sendable {
    let id: UUID
    let file: String?           // File path (nil for general comments)
    let line: Int?              // Line number (nil for file-level or general comments)
    let type: RecommendationType
    let severity: RecommendationSeverity
    let confidence: RecommendationConfidence
    let title: String
    var comment: String         // Editable comment body
    var isApproved: Bool        // User approved for posting
    var isApplied: Bool         // Already posted to GitHub
    var suggestion: String?     // Exact replacement for the flagged line(s), posted as a GitHub suggestion block
    var suggestionLineCount: Int?   // How many original lines starting at `line` the replacement covers (default 1)
    var suggestionStartLine: Int?   // First replaced line when it differs from `line` (set from an investigation's diff)
    /// The flagged line's text as the reviewer quoted it; what `lineCheck` is checked against
    var anchor: String?
    /// What Verdi found when it looked for `anchor` in the reviewed file; nil when no check ran
    var lineCheck: FindingLineCheck?
    /// The line the reviewer reported, kept when `lineCheck` is `.corrected`
    var reportedLine: Int?

    /// Source focus area (transient, set during multi-agent merge only)
    var sourceArea: ReviewFocusArea?

    // MARK: - Custom Codable (exclude sourceArea)

    private enum CodingKeys: String, CodingKey {
        case id, file, line, type, severity, confidence, title, comment, isApproved, isApplied, suggestion, suggestionLineCount, suggestionStartLine
        case anchor, lineCheck, reportedLine
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        file = try container.decodeIfPresent(String.self, forKey: .file)
        line = try container.decodeIfPresent(Int.self, forKey: .line)
        type = try container.decodeIfPresent(RecommendationType.self, forKey: .type) ?? .general
        severity = try container.decodeIfPresent(RecommendationSeverity.self, forKey: .severity) ?? .suggestion
        confidence = try container.decodeIfPresent(RecommendationConfidence.self, forKey: .confidence) ?? .unknown
        title = try container.decode(String.self, forKey: .title)
        comment = try container.decode(String.self, forKey: .comment)
        isApproved = try container.decodeIfPresent(Bool.self, forKey: .isApproved) ?? false
        isApplied = try container.decodeIfPresent(Bool.self, forKey: .isApplied) ?? false
        suggestion = try container.decodeIfPresent(String.self, forKey: .suggestion)
        suggestionLineCount = try container.decodeIfPresent(Int.self, forKey: .suggestionLineCount)
        suggestionStartLine = try container.decodeIfPresent(Int.self, forKey: .suggestionStartLine)
        anchor = try container.decodeIfPresent(String.self, forKey: .anchor)
        // An unknown value from a newer build reads as unchecked rather than failing the review
        lineCheck = (try? container.decodeIfPresent(FindingLineCheck.self, forKey: .lineCheck)) ?? nil
        reportedLine = try container.decodeIfPresent(Int.self, forKey: .reportedLine)
        sourceArea = nil
    }

    // MARK: - Custom Equatable & Hashable (exclude sourceArea)

    static func == (lhs: PRRecommendation, rhs: PRRecommendation) -> Bool {
        lhs.id == rhs.id &&
        lhs.file == rhs.file &&
        lhs.line == rhs.line &&
        lhs.type == rhs.type &&
        lhs.severity == rhs.severity &&
        lhs.confidence == rhs.confidence &&
        lhs.title == rhs.title &&
        lhs.comment == rhs.comment &&
        lhs.isApproved == rhs.isApproved &&
        lhs.isApplied == rhs.isApplied &&
        lhs.suggestion == rhs.suggestion &&
        lhs.suggestionLineCount == rhs.suggestionLineCount &&
        lhs.suggestionStartLine == rhs.suggestionStartLine &&
        lhs.anchor == rhs.anchor &&
        lhs.lineCheck == rhs.lineCheck &&
        lhs.reportedLine == rhs.reportedLine
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(file)
        hasher.combine(line)
        hasher.combine(type)
        hasher.combine(severity)
        hasher.combine(confidence)
        hasher.combine(title)
        hasher.combine(comment)
        hasher.combine(isApproved)
        hasher.combine(isApplied)
        hasher.combine(suggestion)
    }

    /// Generate a deterministic UUID from recommendation content
    /// This ensures the same recommendation always gets the same ID,
    /// even when re-parsed from the markdown file
    static func deterministicId(
        file: String?,
        line: Int?,
        title: String,
        comment: String
    ) -> UUID {
        // Create a stable string from the key identifying fields
        let components = [
            file ?? "",
            line.map { String($0) } ?? "",
            title,
            comment
        ]
        let combined = components.joined(separator: "|")

        // Hash the combined string
        let data = Data(combined.utf8)
        let hash = SHA256.hash(data: data)

        // Use first 16 bytes of hash to create UUID
        let hashBytes = Array(hash)
        let uuidBytes = Array(hashBytes.prefix(16))

        // Create UUID from bytes
        let uuid = uuidBytes.withUnsafeBufferPointer { buffer in
            buffer.baseAddress!.withMemoryRebound(to: uuid_t.self, capacity: 1) { ptr in
                UUID(uuid: ptr.pointee)
            }
        }
        return uuid
    }

    /// `id` is given only to keep a carried finding's identity after its line moved; otherwise it
    /// is derived from the content, so the same finding parsed twice gets the same id.
    init(
        id: UUID? = nil,
        file: String? = nil,
        line: Int? = nil,
        type: RecommendationType = .general,
        severity: RecommendationSeverity = .suggestion,
        confidence: RecommendationConfidence = .unknown,
        title: String,
        comment: String,
        isApproved: Bool = false,
        isApplied: Bool = false,
        suggestion: String? = nil,
        suggestionLineCount: Int? = nil,
        suggestionStartLine: Int? = nil,
        anchor: String? = nil,
        lineCheck: FindingLineCheck? = nil,
        reportedLine: Int? = nil
    ) {
        self.id = id ?? Self.deterministicId(file: file, line: line, title: title, comment: comment)
        self.file = file
        self.line = line
        self.type = type
        self.severity = severity
        self.confidence = confidence
        self.title = title
        self.comment = comment
        self.isApproved = isApproved
        self.isApplied = isApplied
        let trimmed = suggestion?.trimmingCharacters(in: .newlines)
        self.suggestion = (trimmed?.isEmpty ?? true) ? nil : trimmed
        self.suggestionLineCount = suggestionLineCount
        self.suggestionStartLine = suggestionStartLine
        let trimmedAnchor = anchor?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.anchor = (trimmedAnchor?.isEmpty ?? true) ? nil : trimmedAnchor
        self.lineCheck = lineCheck
        self.reportedLine = reportedLine
    }

    /// A suggestion GitHub can apply in one click: needs a line, and a small replacement
    var postableSuggestion: SuggestionBlock? {
        guard let suggestion, line != nil else { return nil }
        let replacementLines = suggestion.split(separator: "\n", omittingEmptySubsequences: false).count
        guard replacementLines <= SuggestionBlock.maxLines else { return nil }
        return SuggestionBlock(replacement: suggestion, lineCount: max(suggestionLineCount ?? 1, 1), startLine: suggestionStartLine ?? line)
    }

    /// Adopt an investigation's fix as the suggestion posted with this finding
    mutating func applySuggestion(_ fix: DiffSuggestion) {
        suggestion = fix.replacement
        suggestionLineCount = fix.lineCount
        suggestionStartLine = fix.startLine
    }

    /// Whether this is an inline comment (has file and line)
    var isInline: Bool {
        file != nil && line != nil
    }

    /// Location description for display
    var locationDescription: String {
        if let file = file, let line = line {
            return "\(file):\(line)"
        } else if let file = file {
            return file
        }
        return "General"
    }

    // MARK: - What a finding row offers

    // These three rules decide which controls a finding shows and where a tap on it goes.
    // They live here, not in a view, because the recommendation list and the inline comments
    // in the diff must answer them identically, and because a test can then ask them directly.

    /// Tapping the finding's description opens its file in the diff. It needs a file to open
    /// and a host willing to navigate.
    func canOpenInDiff(hasNavigationHandler: Bool) -> Bool {
        file != nil && hasNavigationHandler
    }

    /// The comment can still be rewritten. Once posted, GitHub owns the text and it is frozen.
    func canEditComment(hasEditHandler: Bool) -> Bool {
        !isApplied && hasEditHandler
    }

    /// The finding can still be dropped from the review. A posted one cannot be taken back here.
    func canBeDeleted(hasDeleteHandler: Bool) -> Bool {
        !isApplied && hasDeleteHandler
    }

    /// What the selection control reports to assistive technology. A posted finding cannot be
    /// selected, so it says so rather than reading as merely unselected.
    var selectionStateDescription: String {
        if isApplied { return "Posted" }
        return isApproved ? "Selected" : "Not selected"
    }

    /// Format the comment for posting to GitHub, with the severity in the repository's own words
    func formattedComment(scheme: SeverityScheme = .standard) -> String {
        postedTitlePrefix + "**\(title)** (\(type.rawValue) · \(scheme.label(for: severity)))\n\n\(comment)"
    }

    /// What a posted comment starts with before the bold title
    var postedTitlePrefix: String {
        severity == .critical || severity == .warning ? "⚠️ " : ""
    }

    /// The start of this finding's posted comment, which a thread's first comment is matched against
    var postedTitleHeading: String { postedTitlePrefix + "**\(title)**" }

    /// The posted body, with the suggestion block appended when there is one worth posting
    func formattedCommentWithSuggestion(scheme: SeverityScheme = .standard) -> String {
        guard let block = postableSuggestion else { return formattedComment(scheme: scheme) }
        return formattedComment(scheme: scheme) + "\n\n" + block.markdown
    }

    /// The body for a finding GitHub would not take inline. The file moves into the text so the
    /// reader knows where to look, and the reported line is named as the reviewer's claim rather
    /// than as fact: GitHub has just refused it, so it is not a line in this diff and may be wrong.
    /// A suggestion block is dropped, since it only applies to the line it was anchored to.
    func formattedCommentUnanchored(scheme: SeverityScheme = .standard) -> String {
        guard let file else { return formattedComment(scheme: scheme) }
        var place = "`\(file)`"
        if let line {
            place += " — reported at line \(line), which is not part of this diff, so check the file rather than that line"
        }
        return "\(place)\n\n" + formattedComment(scheme: scheme)
    }
}

/// Where a rejection is recorded: its repository, and the saved review when one is on screen
@MainActor
struct RejectionTarget {
    let repoPath: String?
    var review: ReviewedPR?
    var reviewStore: ReviewedPRStore?
}

/// Applies the confirmed delete action consistently in the findings list and diff.
@MainActor
enum FindingDeletionHandler {
    @discardableResult
    static func delete(
        _ finding: PRRecommendation,
        from recommendations: [PRRecommendation],
        reason: String?,
        target: RejectionTarget,
        feedbackStore: FeedbackStore = .shared
    ) -> [PRRecommendation] {
        guard let index = recommendations.firstIndex(where: { $0.id == finding.id }) else {
            return recommendations
        }

        let deletedFinding = recommendations[index]
        guard deletedFinding.canBeDeleted(hasDeleteHandler: true) else {
            return recommendations
        }

        recordRejection(deletedFinding, reason: reason, target: target, feedbackStore: feedbackStore)

        var remaining = recommendations
        remaining.remove(at: index)
        return remaining
    }

    /// Records a rejection twice: in the feedback history with its PR and review, and on the review
    /// itself, which is what the ledger and the calibration report count
    static func recordRejection(
        _ finding: PRRecommendation,
        reason: String?,
        target: RejectionTarget,
        feedbackStore: FeedbackStore = .shared
    ) {
        let review = target.review
        feedbackStore.addRejection(finding, reason: reason, prURL: review?.prURL.absoluteString,
                                   repoPath: target.repoPath, reviewId: review?.id)
        if let review {
            target.reviewStore?.markRecommendationRejected(reviewId: review.id,
                                                           recommendationId: finding.id.uuidString)
        }
    }
}

/// A GitHub "suggested change": a fenced block the author can apply from the PR page
struct SuggestionBlock: Equatable, Hashable, Sendable {
    /// Replacements longer than this read better as a normal comment
    static let maxLines = 10

    let replacement: String
    /// Original lines replaced, starting at `startLine`
    let lineCount: Int
    /// First replaced line; nil means the finding's own line
    var startLine: Int? = nil

    var markdown: String {
        "```suggestion\n\(replacement)\n```"
    }
}

/// A unified diff reduced to something GitHub can apply as one suggestion: one file, one hunk
struct DiffSuggestion: Equatable, Sendable {
    let path: String
    /// First original line the hunk replaces
    let startLine: Int
    /// Original lines replaced (context lines included, since the suggestion re-emits them)
    let lineCount: Int
    /// The new-side lines of the hunk
    let replacement: String

    /// Nil when the diff touches more than one file or hunk, deletes everything, or replaces more
    /// than `SuggestionBlock.maxLines` lines
    static func parse(unifiedDiff: String) -> DiffSuggestion? {
        var path: String?
        var hunkHeaders = 0
        var start = 0, count = 0
        var newLines: [String] = []
        var inHunk = false
        for raw in unifiedDiff.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if line.hasPrefix("+++ ") {
                let p = line.dropFirst(4)
                let cleaned = p.hasPrefix("b/") ? String(p.dropFirst(2)) : String(p)
                if let path, path != cleaned { return nil }
                path = cleaned
            } else if line.hasPrefix("--- ") || line.hasPrefix("diff ") || line.hasPrefix("index ") {
                continue
            } else if line.hasPrefix("@@") {
                hunkHeaders += 1
                if hunkHeaders > 1 { return nil }
                guard let minus = line.split(separator: " ").first(where: { $0.hasPrefix("-") }) else { return nil }
                let parts = minus.dropFirst().split(separator: ",")
                guard let s = Int(parts[0]) else { return nil }
                start = s
                count = parts.count > 1 ? Int(parts[1]) ?? 1 : 1
                inHunk = true
            } else if inHunk {
                if line.hasPrefix("+") { newLines.append(String(line.dropFirst())) }
                else if line.hasPrefix(" ") { newLines.append(String(line.dropFirst())) }
                else if line.hasPrefix("-") || line.hasPrefix("\\") { continue }
                else if line.isEmpty { continue }
                else { return nil }
            }
        }
        guard let path, inHunk, count > 0, !newLines.isEmpty, newLines.count <= SuggestionBlock.maxLines else { return nil }
        return DiffSuggestion(path: path, startLine: max(start, 1), lineCount: count, replacement: newLines.joined(separator: "\n"))
    }
}

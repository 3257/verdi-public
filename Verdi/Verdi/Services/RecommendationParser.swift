import Foundation

/// Why parsing produced no recommendations, when it matters whether the agent wrote any
enum RecommendationParseDiagnostic: Equatable, Sendable {
    /// No <recommendations> block at all: a prose-only review. Normal.
    case noBlock
    /// The block existed but was not valid UTF-8, so it could not even be attempted.
    case notUTF8
    /// The block existed but failed to decode into the expected JSON array — the findings in it
    /// are at risk, so callers must keep the raw text instead of reporting a zero-finding review.
    case malformedBlock(String)
    /// The array decoded, but some of its items did not; the readable ones are still returned.
    case droppedItems(Int, total: Int)

    /// A block was present and undecodable: findings may be lost and need a raw-text fallback.
    var isDataLossRisk: Bool {
        switch self {
        case .noBlock: return false
        case .notUTF8, .malformedBlock, .droppedItems: return true
        }
    }

    var debugDescription: String {
        switch self {
        case .noBlock: return "no block"
        case .notUTF8: return "not valid UTF-8"
        case .malformedBlock(let reason): return reason
        case .droppedItems(let dropped, let total): return "\(dropped) of \(total) items could not be read"
        }
    }
}

/// Recommendations plus why they may be empty, so callers can tell a normal prose-only review
/// from a block that failed to decode (data loss).
struct RecommendationParseOutcome: Equatable, Sendable {
    let recommendations: [PRRecommendation]
    let diagnostic: RecommendationParseDiagnostic?
}

/// Parses structured recommendations from Claude PR review output
enum RecommendationParser {

    /// JSON structure for parsing recommendations from Claude output
    private struct RecommendationJSON: Codable {
        /// Written only for a finding whose id no longer matches its content (a carried finding
        /// whose line moved), so posted state follows it across re-reviews
        var id: String?
        let file: String?
        let line: Int?
        let type: String?
        let severity: String?
        let confidence: String?
        let title: String
        let comment: String
        var suggestion: String? = nil
        var suggestionLines: Int? = nil
        /// The flagged line's text, quoted by the reviewer so Verdi can check the line number
        var anchor: String? = nil
        /// Written by Verdi after the check, never by the reviewer
        var lineCheck: String? = nil
        var reportedLine: Int? = nil

        private enum CodingKeys: String, CodingKey {
            case id, file, line, type, severity, confidence, title, comment, suggestion, anchor
            case suggestionLines = "suggestion_lines"
            case lineCheck = "line_check"
            case reportedLine = "reported_line"
        }
    }

    /// One array item that may fail to decode without failing the whole array
    private struct LossyRecommendationJSON: Decodable {
        let value: RecommendationJSON?

        init(from decoder: Decoder) throws {
            value = try? RecommendationJSON(from: decoder)
        }
    }

    /// Instructions to include in the Claude prompt for structured output
    static let promptInstructions = """

    IMPORTANT: At the end of your review, include a structured JSON block with your recommendations.

    CRITICAL RULES FOR ACCURACY:
    - ONLY report issues you have VERIFIED by reading the actual code
    - NEVER guess at typos or naming issues - quote the EXACT text you found
    - If reporting a typo, include the actual misspelled text in your comment
    - Do not hallucinate issues - if unsure, do not include it
    - "line" is the line number in the NEW version of the file (the PR head), as the Read tool or the \
    numbered diff shows it. Never count lines down from an @@ hunk header yourself.
    - "anchor" is the text of that line, copied exactly from the file (one line, without the diff's \
    leading +, - or space). Verdi checks the line number against it and moves or flags a finding \
    whose anchor is elsewhere or missing, so copy it, do not paraphrase it. Pick a line distinctive \
    enough to find: not a lone brace, blank line or `return`.
    - GitHub accepts inline comments only on lines the PR adds or keeps as context in a hunk. Prefer \
    the added or changed line that introduces the problem. If the problem is only in unchanged code, \
    still give its true line and anchor; Verdi will post it in the review body.

    Format it exactly like this:

    <recommendations>
    [
      {
        "file": "path/to/file.swift",
        "line": 42,
        "anchor": "let name = user.profile!.displayName",
        "type": "bug",
        "severity": "warning",
        "title": "Potential nil crash",
        "comment": "This force unwrap could crash if the value is nil. Consider using optional binding.",
        "confidence": "high"
      },
      {
        "file": null,
        "line": null,
        "anchor": null,
        "type": "general",
        "severity": "suggestion",
        "title": "Consider adding tests",
        "comment": "The new functionality lacks test coverage.",
        "confidence": "medium"
      }
    ]
    </recommendations>

    Optional per item: "suggestion" — the exact replacement for the flagged line(s), only when the fix is a \
    small self-contained edit (at most 10 lines) you are confident compiles; "suggestion_lines" — how many \
    original lines starting at "line" it replaces (default 1). Authors can apply it from the PR page in one click.

    Types: bug, security, performance, style, documentation, refactoring, testing, policy, general
    Use policy for a breach of a team rule from the repository guidance (for example a missing feature flag) \
    that is not itself a defect or a vulnerability; keep security for real vulnerabilities.
    Severities: {severity_words}
    Confidence: high (verified in code), medium (likely but not certain), low (possible issue)
    Use file=null and line=null for general PR comments.
    Only include high and medium confidence issues. Skip low confidence guesses.
    """

    /// Parse recommendations from Claude review markdown content
    /// - Parameter content: The full review content from Claude
    /// - Returns: Array of parsed recommendations
    /// The format instructions with the repository's severity words filled in
    static func promptInstructions(scheme: SeverityScheme) -> String {
        var text = promptInstructions.replacing("{severity_words}", with: scheme.promptWordList)
        let legend = scheme.promptLegend
        if !legend.isEmpty { text += "\nSeverity meanings: \(legend)\n" }
        return text
    }

    /// Parse recommendations; `scheme` says which severity words the agent was asked to use.
    /// Canonical names and other schemes' words are accepted too, so stored reviews always parse.
    static func parse(from content: String, scheme: SeverityScheme = .standard) -> [PRRecommendation] {
        parseDetailed(from: content, scheme: scheme).recommendations
    }

    /// Parse recommendations and say why the result is empty. A `nil` diagnostic means the
    /// block decoded cleanly (it may legitimately hold zero findings); `.noBlock` is a normal
    /// prose-only review; `.notUTF8`/`.malformedBlock` mean the agent wrote a block that could
    /// not be read — the findings in it are at risk, so callers should keep the raw text.
    static func parseDetailed(from content: String, scheme: SeverityScheme = .standard) -> RecommendationParseOutcome {
        // The last complete block wins: a merged review appends its block after the agents'
        // prose, which may still quote an earlier block.
        guard let endRange = content.range(of: "</recommendations>", options: .backwards),
              let startRange = content.range(
                of: "<recommendations>", options: .backwards, range: content.startIndex..<endRange.lowerBound
              ) else {
            // An opening tag with no close is a block cut off mid-output, not a prose-only review
            if content.contains("<recommendations>") {
                return RecommendationParseOutcome(
                    recommendations: [], diagnostic: .malformedBlock("the block ends before </recommendations>"))
            }
            return RecommendationParseOutcome(recommendations: [], diagnostic: .noBlock)
        }

        var jsonString = String(content[startRange.upperBound..<endRange.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Tolerate a ``` or ```json code fence around the array
        if let first = jsonString.firstIndex(of: "["), let last = jsonString.lastIndex(of: "]"), first < last {
            jsonString = String(jsonString[first...last])
        }

        guard let jsonData = jsonString.data(using: .utf8) else {
            return RecommendationParseOutcome(recommendations: [], diagnostic: .notUTF8)
        }

        do {
            let items = try JSONDecoder().decode([LossyRecommendationJSON].self, from: jsonData)
            let decoded = items.compactMap(\.value)
            let droppedCount = items.count - decoded.count
            let recommendations: [PRRecommendation] = decoded.compactMap { json in
                // Filter out low confidence recommendations
                let confidence = json.confidence.flatMap(RecommendationConfidence.init(rawValue:)) ?? .unknown
                if confidence == .low {
                    return nil
                }
                return PRRecommendation(
                    id: json.id.flatMap(UUID.init(uuidString:)),
                    file: json.file,
                    line: json.line,
                    type: RecommendationType(rawValue: json.type ?? "general") ?? .general,
                    severity: json.severity.flatMap(scheme.severity(forWord:)) ?? .suggestion,
                    confidence: confidence,
                    title: json.title,
                    comment: json.comment,
                    suggestion: json.suggestion,
                    suggestionLineCount: json.suggestionLines,
                    anchor: json.anchor,
                    lineCheck: json.lineCheck.flatMap(FindingLineCheck.init(rawValue:)),
                    reportedLine: json.reportedLine
                )
            }
            let diagnostic: RecommendationParseDiagnostic? = droppedCount > 0
                ? .droppedItems(droppedCount, total: items.count)
                : nil
            return RecommendationParseOutcome(recommendations: recommendations, diagnostic: diagnostic)
        } catch {
            return RecommendationParseOutcome(recommendations: [], diagnostic: .malformedBlock(error.localizedDescription))
        }
    }

    /// Serialize recommendations back into a `<recommendations>` JSON block.
    /// This is the inverse of `parse(from:)`.
    /// - Parameter recommendations: The recommendations to serialize
    /// - Returns: A string containing the `<recommendations>...</recommendations>` block
    static func serialize(_ recommendations: [PRRecommendation]) -> String {
        guard !recommendations.isEmpty else {
            return "<recommendations>\n[]\n</recommendations>"
        }

        let jsonArray = recommendations.map { rec in
            RecommendationJSON(
                id: rec.id == PRRecommendation.deterministicId(
                    file: rec.file, line: rec.line, title: rec.title, comment: rec.comment
                ) ? nil : rec.id.uuidString,
                file: rec.file,
                line: rec.line,
                type: rec.type.rawValue,
                severity: rec.severity.rawValue,
                confidence: rec.confidence.rawValue,
                title: rec.title,
                comment: rec.comment,
                suggestion: rec.suggestion,
                suggestionLines: rec.suggestionLineCount,
                anchor: rec.anchor,
                lineCheck: rec.lineCheck?.rawValue,
                reportedLine: rec.reportedLine
            )
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        guard let data = try? encoder.encode(jsonArray),
              let jsonString = String(data: data, encoding: .utf8) else {
            return "<recommendations>\n[]\n</recommendations>"
        }

        return "<recommendations>\n\(jsonString)\n</recommendations>"
    }

    /// Remove the recommendations block from review content for display
    /// - Parameter content: The full review content
    /// - Returns: Content without the recommendations JSON block
    static func stripRecommendationsBlock(from content: String) -> String {
        guard let startRange = content.range(of: "<recommendations>"),
              let endRange = content.range(of: "</recommendations>") else {
            return content
        }

        var cleaned = content
        let fullRange = startRange.lowerBound..<endRange.upperBound
        cleaned.removeSubrange(fullRange)
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

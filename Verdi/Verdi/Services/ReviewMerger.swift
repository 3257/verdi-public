import Foundation

// MARK: - Focus Area Agent Result

/// Result from a single focus-area agent in a parallel review
struct FocusAreaAgentResult {
    let focusArea: ReviewFocusArea
    let output: String?
    let recommendations: [PRRecommendation]
    let error: Error?
    /// Heading for the prose section; defaults to the focus area's name (groups list all their areas)
    var sectionTitle: String? = nil
    /// Provider session id of the agent, when the provider reported one
    var sessionId: String? = nil
    /// The agent wrote a `<recommendations>` block that failed to decode. Keep the block in the
    /// prose so the findings are not lost to a zero-finding review; also report the diagnostic.
    var malformedRecommendationsBlock: RecommendationParseDiagnostic? = nil

    var succeeded: Bool { error == nil && output != nil }

    var heading: String { sectionTitle ?? focusArea.displayName }
}

// MARK: - Recommendation Deduplicator

/// Deduplicates recommendations from multiple agents using tiered matching
enum RecommendationDeduplicator {

    /// Deduplicate recommendations using a two-tier strategy:
    /// - Tier 1: Exact ID match (deterministic SHA256 of file+line+title+comment)
    /// - Tier 2: Same file, lines within ±5, combined title+comment similarity >= 0.40
    ///
    /// When merging fuzzy matches: keeps higher severity, higher confidence, longer comment.
    /// Output is sorted by severity (critical first).
    static func deduplicate(_ recommendations: [PRRecommendation]) -> [PRRecommendation] {
        guard !recommendations.isEmpty else { return [] }

        var seen = [UUID: PRRecommendation]()   // Tier 1: keyed by deterministic ID
        var result: [PRRecommendation] = []

        for rec in recommendations {
            // Tier 1: exact duplicate by deterministic ID
            if let existing = seen[rec.id] {
                // Merge: keep higher severity, confidence, longer comment
                seen[rec.id] = mergeRecommendations(existing, rec)
                continue
            }

            // Tier 2: fuzzy match — same file, lines ±5, combined similarity >= 0.50
            if let matchIndex = result.firstIndex(where: { isFuzzyMatch($0, rec) }) {
                result[matchIndex] = mergeRecommendations(result[matchIndex], rec)
                seen[result[matchIndex].id] = result[matchIndex]
                continue
            }

            // No match — add as new
            seen[rec.id] = rec
            result.append(rec)
        }

        // Sort by severity (critical first)
        return result.sorted { $0.severity.sortOrder < $1.severity.sortOrder }
    }

    // MARK: - Fuzzy Matching

    /// Check if two recommendations are a fuzzy match:
    /// same file, line numbers within ±5, combined title+comment similarity >= 0.40
    static func isFuzzyMatch(_ a: PRRecommendation, _ b: PRRecommendation) -> Bool {
        // Both must have the same file (nil files don't fuzzy match)
        guard let fileA = a.file, let fileB = b.file, fileA == fileB else {
            return false
        }

        // Lines must be within ±5 (both must have lines for fuzzy match)
        if let lineA = a.line, let lineB = b.line {
            guard abs(lineA - lineB) <= 5 else { return false }
        }

        // Combined title+comment similarity must meet threshold
        return combinedSimilarity(a, b) >= 0.40
    }

    /// Compute a weighted similarity score combining title (60%) and comment (40%) Jaccard similarity
    static func combinedSimilarity(_ a: PRRecommendation, _ b: PRRecommendation) -> Double {
        let titleSimilarity = jaccardSimilarity(a.title, b.title)
        let commentSimilarity = jaccardSimilarity(a.comment, b.comment)
        return (titleSimilarity * 0.6) + (commentSimilarity * 0.4)
    }

    /// Compute Jaccard similarity between two strings based on word sets
    static func jaccardSimilarity(_ a: String, _ b: String) -> Double {
        let wordsA = Set(a.lowercased().split(separator: " ").map(String.init))
        let wordsB = Set(b.lowercased().split(separator: " ").map(String.init))

        guard !wordsA.isEmpty || !wordsB.isEmpty else { return 1.0 }

        let intersection = wordsA.intersection(wordsB).count
        let union = wordsA.union(wordsB).count

        return Double(intersection) / Double(union)
    }

    /// Merge two matching recommendations: keep higher severity, higher confidence, longer comment
    static func mergeRecommendations(_ a: PRRecommendation, _ b: PRRecommendation) -> PRRecommendation {
        let keepSeverity = a.severity.sortOrder <= b.severity.sortOrder ? a.severity : b.severity
        let keepConfidence = a.confidence.sortOrder <= b.confidence.sortOrder ? a.confidence : b.confidence
        let keepComment = a.comment.count >= b.comment.count ? a.comment : b.comment
        // Use the recommendation with higher severity as the base
        let base = a.severity.sortOrder <= b.severity.sortOrder ? a : b
        let other = base.id == a.id ? b : a
        // A suggestion replaces the lines at its own anchor; borrowing one anchored elsewhere
        // would rewrite the wrong code once posted at the base's line.
        let sameAnchor = other.file == base.file && other.line == base.line
        let suggestionSource = base.suggestion == nil && sameAnchor ? other : base

        var merged = PRRecommendation(
            file: base.file,
            line: base.line,
            type: base.type,
            severity: keepSeverity,
            confidence: keepConfidence,
            title: base.title,
            comment: keepComment,
            isApproved: base.isApproved,
            isApplied: base.isApplied,
            suggestion: suggestionSource.suggestion,
            suggestionLineCount: suggestionSource.suggestionLineCount,
            suggestionStartLine: suggestionSource.suggestionStartLine,
            anchor: base.anchor ?? (sameAnchor ? other.anchor : nil),
            lineCheck: base.lineCheck,
            reportedLine: base.reportedLine
        )
        merged.sourceArea = base.sourceArea
        return merged
    }
}

// MARK: - Confidence Sort Order Extension

extension RecommendationConfidence {
    /// Sort order for confidence (higher confidence = lower number)
    var sortOrder: Int {
        switch self {
        case .high: return 0
        case .medium: return 1
        case .low: return 2
        case .unknown: return 3
        }
    }
}

// MARK: - Review Merger

/// Prose and heuristically deduplicated findings, ready for an optional final pass
struct ReviewMergePlan: Sendable {
    /// Section-per-agent prose plus failure notices, without recommendation blocks
    let prose: String
    /// Findings after the tiered heuristics and the nitpick filter
    let recommendations: [PRRecommendation]
}

/// Merges output from multiple focus-area agents into a single review
enum ReviewMerger {

    /// Merge results from multiple focus-area agents into a single review output.
    ///
    /// - Concatenates prose from each agent under `## {FocusArea}` section headers
    /// - Strips individual `<recommendations>` blocks from prose
    /// - Deduplicates all recommendations across agents
    /// - Appends a single merged `<recommendations>` JSON block
    /// - Includes failure notices for agents that errored (partial failure OK)
    /// - Returns error only if ALL agents failed
    static func merge(_ results: [FocusAreaAgentResult]) -> Result<String, Error> {
        prepare(results).map { assemble($0, recommendations: $0.recommendations) }
    }

    /// Build the prose and run the heuristic dedupe; the caller may refine the findings before `assemble`
    static func prepare(_ results: [FocusAreaAgentResult]) -> Result<ReviewMergePlan, Error> {
        let successful = results.filter(\.succeeded)
        let failed = results.filter { !$0.succeeded }

        // All agents failed — return error
        guard !successful.isEmpty else {
            let errorMessages = failed.compactMap { $0.error?.localizedDescription }
            let combined = errorMessages.isEmpty ? "All agents failed" : errorMessages.joined(separator: "; ")
            return .failure(ReviewMergerError.allAgentsFailed(combined))
        }

        var output = ""

        // Build prose sections from successful agents
        for result in successful {
            output += "## \(result.heading)\n\n"
            if let agentOutput = result.output {
                if let diagnostic = result.malformedRecommendationsBlock {
                    // The block did not decode: keep the raw text so the findings survive, and
                    // say so instead of silently delivering a zero-finding review. The notice
                    // must not spell the tag either, or it would open a block of its own.
                    output += neutralizingRecommendationTags(in: ContextSummaryParser.strip(from: agentOutput))
                    let reason = rawTextReason(diagnostic)
                    output += "\n\n> ⚠️ \(result.heading) findings were kept as raw text — \(reason).\n"
                } else {
                    let strippedOutput = ContextSummaryParser.strip(from: RecommendationParser.stripRecommendationsBlock(from: agentOutput))
                    output += strippedOutput
                }
            }
            output += "\n\n"
        }

        // Add failure notices
        if !failed.isEmpty {
            output += "---\n\n"
            output += "**Note:** The following focus areas could not be reviewed:\n"
            for result in failed {
                let reason = result.error?.localizedDescription ?? "Unknown error"
                output += "- **\(result.heading)**: \(reason)\n"
            }
            output += "\n"
        }

        // Tag recommendations with source focus area
        var allRecommendations: [PRRecommendation] = []
        for result in successful {
            for var rec in result.recommendations {
                rec.sourceArea = result.focusArea
                allRecommendations.append(rec)
            }
        }

        // Tier 1+2: Standard dedup
        let deduped = RecommendationDeduplicator.deduplicate(allRecommendations)

        // Tier 3: Cross-area consolidation
        let consolidated = consolidateNearbyRecommendations(deduped)

        // Filter out medium-confidence nitpicks (noisiest, lowest-value items)
        let filtered = consolidated.filter { rec in
            !(rec.confidence == .medium && rec.severity == .nitpick)
        }

        return .success(ReviewMergePlan(prose: output, recommendations: filtered))
    }

    /// Raw agent text with its recommendation tags renamed, so the parser and the prose view
    /// read only the merged block that `assemble` appends.
    static func neutralizingRecommendationTags(in text: String) -> String {
        text.replacing("</recommendations>", with: "[/unparsed recommendations]")
            .replacing("<recommendations>", with: "[unparsed recommendations]")
    }

    /// One agent's text that becomes the review, with a findings block that did not decode kept
    /// as readable raw text and a notice, as `assemble` does for each parallel agent. A clean or
    /// absent block is returned unchanged; partly readable items still parse.
    static func keepingUnreadableFindings(in text: String, heading: String, scheme: SeverityScheme) -> String {
        guard let diagnostic = RecommendationParser.parseDetailed(from: text, scheme: scheme).diagnostic,
              diagnostic.isDataLossRisk else { return text }
        let reason = rawTextReason(diagnostic)
        if case .droppedItems = diagnostic {
            return text + "\n\n> ⚠️ \(heading): \(reason).\n"
        }
        let notice = "\n\n> ⚠️ \(heading) findings were kept as raw text — \(reason).\n"
        return neutralizingRecommendationTags(in: text) + notice
    }

    private static func rawTextReason(_ diagnostic: RecommendationParseDiagnostic) -> String {
        switch diagnostic {
        case .notUTF8: return "its recommendations block was not valid UTF-8"
        case .malformedBlock(let reason): return "its recommendations block could not be read (\(reason))"
        case .droppedItems(let dropped, let total):
            return "\(dropped) of \(total) items in its recommendations block could not be read"
        case .noBlock: return "no recommendations block"
        }
    }

    /// Prose plus a single `<recommendations>` block (omitted when there are none)
    static func assemble(_ plan: ReviewMergePlan, recommendations: [PRRecommendation]) -> String {
        var output = plan.prose
        if !recommendations.isEmpty {
            output += RecommendationParser.serialize(recommendations)
        }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Tier 3: Cross-area consolidation.
    /// Groups recommendations by file + line proximity window (±10 lines).
    /// For groups with recommendations from different focus areas targeting
    /// the same code region, uses a more aggressive similarity threshold (>= 0.35)
    /// to catch semantically similar issues reported by different agents (>= 0.25).
    static func consolidateNearbyRecommendations(
        _ recommendations: [PRRecommendation]
    ) -> [PRRecommendation] {
        guard recommendations.count > 1 else { return recommendations }

        // Group by file
        var byFile: [String: [PRRecommendation]] = [:]
        var noFile: [PRRecommendation] = []

        for rec in recommendations {
            if let file = rec.file {
                byFile[file, default: []].append(rec)
            } else {
                noFile.append(rec)
            }
        }

        var result: [PRRecommendation] = noFile

        for (_, fileRecs) in byFile {
            // Sort by line number for clustering
            let sorted = fileRecs.sorted {
                ($0.line ?? 0) < ($1.line ?? 0)
            }

            var consolidated: [PRRecommendation] = []
            var consumed = Set<UUID>()

            for i in sorted.indices {
                guard !consumed.contains(sorted[i].id) else { continue }

                var kept = sorted[i]

                for j in (i + 1)..<sorted.count {
                    guard !consumed.contains(sorted[j].id) else { continue }

                    let candidate = sorted[j]

                    // Check line proximity (±10)
                    if let lineA = kept.line, let lineB = candidate.line {
                        guard abs(lineA - lineB) <= 10 else { continue }
                    }

                    // Only apply cross-area consolidation when recommendations
                    // come from different focus areas
                    guard let areaA = kept.sourceArea,
                          let areaB = candidate.sourceArea,
                          areaA != areaB else { continue }

                    // Use lower threshold for cross-area pairs
                    let similarity = RecommendationDeduplicator.combinedSimilarity(kept, candidate)
                    guard similarity >= 0.25 else { continue }

                    // Merge: keep higher severity, confidence, longer comment
                    kept = RecommendationDeduplicator.mergeRecommendations(kept, candidate)
                    consumed.insert(sorted[j].id)
                }

                consolidated.append(kept)
            }

            result.append(contentsOf: consolidated)
        }

        // Sort by severity (critical first)
        return result.sorted { $0.severity.sortOrder < $1.severity.sortOrder }
    }
}

// MARK: - Errors

enum ReviewMergerError: LocalizedError {
    case allAgentsFailed(String)

    var errorDescription: String? {
        switch self {
        case .allAgentsFailed(let detail):
            return "All review agents failed: \(detail)"
        }
    }
}

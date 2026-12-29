import Testing
import Foundation
@testable import Verdi

@Suite("Recommendation Deduplicator Tests")
struct RecommendationDeduplicatorTests {

    // MARK: - Exact Duplicate Removal (Tier 1)

    @Test("Exact duplicates removed by deterministic ID")
    func exactDuplicateRemoval() {
        let rec1 = PRRecommendation(file: "a.swift", line: 10, severity: .warning, title: "Bug here", comment: "Fix this")
        let rec2 = PRRecommendation(file: "a.swift", line: 10, severity: .warning, title: "Bug here", comment: "Fix this")
        // Same content → same deterministic ID
        #expect(rec1.id == rec2.id)

        let result = RecommendationDeduplicator.deduplicate([rec1, rec2])
        #expect(result.count == 1)
    }

    // MARK: - Fuzzy Dedup (Tier 2)

    @Test("Fuzzy dedup: same file, nearby lines, similar title → merged")
    func fuzzyDedupMerges() {
        let rec1 = PRRecommendation(file: "a.swift", line: 10, severity: .warning, title: "Missing nil check on value", comment: "The value could be nil here")
        let rec2 = PRRecommendation(file: "a.swift", line: 12, severity: .suggestion, title: "Missing nil check on value here", comment: "Longer comment with details about the nil value")
        // Different IDs but fuzzy match
        #expect(rec1.id != rec2.id)

        let result = RecommendationDeduplicator.deduplicate([rec1, rec2])
        #expect(result.count == 1)
    }

    @Test("Fuzzy dedup: same file but different title → NOT merged")
    func fuzzyDedupDifferentTitle() {
        let rec1 = PRRecommendation(file: "a.swift", line: 10, severity: .warning, title: "Memory leak in closure", comment: "The closure captures self strongly causing a retain cycle")
        let rec2 = PRRecommendation(file: "a.swift", line: 12, severity: .warning, title: "Thread safety issue", comment: "Concurrent access to shared mutable state without synchronization")

        let result = RecommendationDeduplicator.deduplicate([rec1, rec2])
        #expect(result.count == 2)
    }

    @Test("Different files with identical titles → NOT merged")
    func differentFilesNotMerged() {
        let rec1 = PRRecommendation(file: "a.swift", line: 10, severity: .warning, title: "Missing nil check", comment: "Fix")
        let rec2 = PRRecommendation(file: "b.swift", line: 10, severity: .warning, title: "Missing nil check", comment: "Fix")

        let result = RecommendationDeduplicator.deduplicate([rec1, rec2])
        #expect(result.count == 2)
    }

    @Test("General comments (file=nil) deduped by ID only")
    func generalCommentsDedupeByID() {
        let rec1 = PRRecommendation(title: "Add tests", comment: "Need more tests")
        let rec2 = PRRecommendation(title: "Add tests", comment: "Need more tests")
        // Same deterministic ID
        #expect(rec1.id == rec2.id)

        let result = RecommendationDeduplicator.deduplicate([rec1, rec2])
        #expect(result.count == 1)
    }

    // MARK: - Merge Strategy

    @Test("Merge keeps higher severity")
    func mergeKeepsHigherSeverity() {
        let rec1 = PRRecommendation(file: "a.swift", line: 10, severity: .suggestion, title: "Missing nil check on value", comment: "Fix")
        let rec2 = PRRecommendation(file: "a.swift", line: 11, severity: .critical, title: "Missing nil check on value found", comment: "Fix it now")

        let result = RecommendationDeduplicator.deduplicate([rec1, rec2])
        #expect(result.count == 1)
        #expect(result[0].severity == .critical)
    }

    @Test("Merge keeps higher confidence")
    func mergeKeepsHigherConfidence() {
        let rec1 = PRRecommendation(file: "a.swift", line: 10, confidence: .medium, title: "Missing nil check on value", comment: "Maybe fix")
        let rec2 = PRRecommendation(file: "a.swift", line: 11, confidence: .high, title: "Missing nil check on value found", comment: "Fix")

        let result = RecommendationDeduplicator.deduplicate([rec1, rec2])
        #expect(result.count == 1)
        #expect(result[0].confidence == .high)
    }

    @Test("Merge keeps longer comment")
    func mergeKeepsLongerComment() {
        let short = "Fix"
        let long = "This needs a fix because the optional value could be nil when called from the background thread"
        let rec1 = PRRecommendation(file: "a.swift", line: 10, title: "Missing nil check on value", comment: short)
        let rec2 = PRRecommendation(file: "a.swift", line: 11, title: "Missing nil check on value found", comment: long)

        let result = RecommendationDeduplicator.deduplicate([rec1, rec2])
        #expect(result.count == 1)
        #expect(result[0].comment == long)
    }

    // MARK: - Output Ordering

    @Test("Output sorted by severity (critical first)")
    func outputSortedBySeverity() {
        let recs = [
            PRRecommendation(file: "a.swift", line: 1, severity: .suggestion, title: "A", comment: "a"),
            PRRecommendation(file: "b.swift", line: 2, severity: .critical, title: "B", comment: "b"),
            PRRecommendation(file: "c.swift", line: 3, severity: .warning, title: "C", comment: "c"),
            PRRecommendation(file: "d.swift", line: 4, severity: .nitpick, title: "D", comment: "d"),
        ]

        let result = RecommendationDeduplicator.deduplicate(recs)
        #expect(result.count == 4)
        #expect(result[0].severity == .critical)
        #expect(result[1].severity == .warning)
        #expect(result[2].severity == .suggestion)
        #expect(result[3].severity == .nitpick)
    }

    // MARK: - Edge Cases

    @Test("Empty input returns empty array")
    func emptyInput() {
        let result = RecommendationDeduplicator.deduplicate([])
        #expect(result.isEmpty)
    }

    @Test("Single recommendation passes through unchanged")
    func singleRecommendation() {
        let rec = PRRecommendation(file: "a.swift", line: 10, severity: .warning, title: "Test", comment: "Comment")
        let result = RecommendationDeduplicator.deduplicate([rec])
        #expect(result.count == 1)
        #expect(result[0].id == rec.id)
    }

    // MARK: - Jaccard Similarity

    @Test("Jaccard similarity: identical strings → 1.0")
    func jaccardIdentical() {
        let sim = RecommendationDeduplicator.jaccardSimilarity("missing nil check", "missing nil check")
        #expect(sim == 1.0)
    }

    @Test("Jaccard similarity: completely different → 0.0")
    func jaccardDifferent() {
        let sim = RecommendationDeduplicator.jaccardSimilarity("apple orange", "banana grape")
        #expect(sim == 0.0)
    }

    @Test("Jaccard similarity: partial overlap")
    func jaccardPartialOverlap() {
        // "missing nil check" has 3 words, "missing nil guard" has 3 words
        // intersection: {"missing", "nil"} = 2, union: {"missing", "nil", "check", "guard"} = 4
        // similarity = 2/4 = 0.5
        let sim = RecommendationDeduplicator.jaccardSimilarity("missing nil check", "missing nil guard")
        #expect(sim == 0.5)
    }

    // MARK: - isFuzzyMatch

    @Test("Fuzzy match requires same file")
    func fuzzyMatchRequiresSameFile() {
        let a = PRRecommendation(file: "a.swift", line: 10, title: "Same title words", comment: "c")
        let b = PRRecommendation(file: "b.swift", line: 10, title: "Same title words", comment: "c")
        #expect(!RecommendationDeduplicator.isFuzzyMatch(a, b))
    }

    @Test("Fuzzy match: lines more than 5 apart → no match")
    func fuzzyMatchLinesFarApart() {
        let a = PRRecommendation(file: "a.swift", line: 10, title: "Same title words here", comment: "c")
        let b = PRRecommendation(file: "a.swift", line: 16, title: "Same title words here too", comment: "c")
        #expect(!RecommendationDeduplicator.isFuzzyMatch(a, b))
    }

    @Test("Fuzzy match: lines within 5 + high combined similarity → match")
    func fuzzyMatchLinesClose() {
        let a = PRRecommendation(file: "a.swift", line: 10, title: "Missing nil check on value", comment: "c")
        let b = PRRecommendation(file: "a.swift", line: 13, title: "Missing nil check on value here", comment: "c")
        #expect(RecommendationDeduplicator.isFuzzyMatch(a, b))
    }

    // MARK: - Combined Similarity

    @Test("Combined similarity calculation: (title * 0.6) + (comment * 0.4)")
    func combinedSimilarityCalculation() {
        // Title: "missing nil check" vs "missing nil guard" → Jaccard 0.5
        // Comment: "fix the issue" vs "fix the problem" → Jaccard 0.5
        let a = PRRecommendation(file: "a.swift", line: 10, title: "missing nil check", comment: "fix the issue")
        let b = PRRecommendation(file: "a.swift", line: 11, title: "missing nil guard", comment: "fix the problem")

        let score = RecommendationDeduplicator.combinedSimilarity(a, b)
        // (0.5 * 0.6) + (0.5 * 0.4) = 0.30 + 0.20 = 0.50
        #expect(abs(score - 0.50) < 0.01)
    }

    @Test("High title + high comment similarity → match")
    func highTitleHighCommentMatch() {
        let a = PRRecommendation(file: "a.swift", line: 10, title: "Missing nil check on value", comment: "The optional value should be unwrapped safely")
        let b = PRRecommendation(file: "a.swift", line: 12, title: "Missing nil check on value here", comment: "The optional value needs safe unwrapping")

        #expect(RecommendationDeduplicator.isFuzzyMatch(a, b))
    }

    @Test("Low title + low comment similarity → no match")
    func lowTitleLowCommentNoMatch() {
        let a = PRRecommendation(file: "a.swift", line: 10, title: "Memory leak in closure", comment: "Strong reference captured in block")
        let b = PRRecommendation(file: "a.swift", line: 12, title: "Thread safety issue", comment: "Concurrent access to shared state")

        #expect(!RecommendationDeduplicator.isFuzzyMatch(a, b))
    }

    @Test("Lines 4-5 apart now match with widened tolerance")
    func linesFourFiveApartMatch() {
        let a = PRRecommendation(file: "a.swift", line: 10, title: "Missing nil check on value", comment: "The value could be nil")
        let b = PRRecommendation(file: "a.swift", line: 14, title: "Missing nil check on value here", comment: "The value might be nil")

        // Distance = 4, within ±5 tolerance
        #expect(RecommendationDeduplicator.isFuzzyMatch(a, b))

        let c = PRRecommendation(file: "a.swift", line: 15, title: "Missing nil check on value found", comment: "The value can be nil")
        // Distance = 5, still within ±5 tolerance
        #expect(RecommendationDeduplicator.isFuzzyMatch(a, c))
    }
}

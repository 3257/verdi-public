import Testing
import Foundation
@testable import Verdi

/// Unit tests for RecommendationParser
@Suite("Recommendation Parser Tests")
struct RecommendationParserTests {

    // MARK: - Parsing Tests

    @Suite("Parse Tests")
    struct ParseTests {

        @Test("Parses valid recommendations JSON")
        func parsesValidJSON() {
            let content = """
            Some review text here.

            <recommendations>
            [
              {
                "file": "test.swift",
                "line": 42,
                "type": "bug",
                "severity": "warning",
                "title": "Potential crash",
                "comment": "This could crash"
              }
            ]
            </recommendations>

            More text after.
            """

            let recommendations = RecommendationParser.parse(from: content)

            #expect(recommendations.count == 1)
            #expect(recommendations[0].file == "test.swift")
            #expect(recommendations[0].line == 42)
            #expect(recommendations[0].type == .bug)
            #expect(recommendations[0].severity == .warning)
            #expect(recommendations[0].title == "Potential crash")
            #expect(recommendations[0].comment == "This could crash")
            #expect(recommendations[0].confidence == .unknown)
        }

        @Test("Missing or unsupported confidence is shown as unknown")
        func missingConfidenceIsUnknown() {
            let content = #"<recommendations>[{"title":"Finding","comment":"Evidence is incomplete","confidence":"uncalibrated"}]</recommendations>"#
            let recommendation = RecommendationParser.parse(from: content).first

            #expect(recommendation?.confidence == .unknown)
            #expect(recommendation?.confidence.label == "Confidence unknown")
            #expect(recommendation?.confidence.explanation.contains("uncertain") == true)
        }

        @Test("Older stored recommendations without confidence decode as unknown")
        func olderStoredRecommendationsDecodeUnknown() throws {
            let data = Data(#"{"id":"6D2B6C2E-6C5E-4C6B-9B7A-1B2C3D4E5F60","type":"bug","severity":"warning","title":"Finding","comment":"Evidence is incomplete"}"#.utf8)
            let recommendation = try JSONDecoder().decode(PRRecommendation.self, from: data)

            #expect(recommendation.confidence == .unknown)
        }

        @Test("Parses multiple recommendations")
        func parsesMultipleRecommendations() {
            let content = """
            <recommendations>
            [
              {"file": "a.swift", "line": 1, "type": "bug", "severity": "critical", "title": "Bug 1", "comment": "Fix it"},
              {"file": "b.swift", "line": 2, "type": "security", "severity": "warning", "title": "Bug 2", "comment": "Secure it"},
              {"file": null, "line": null, "type": "general", "severity": "suggestion", "title": "General", "comment": "Note this"}
            ]
            </recommendations>
            """

            let recommendations = RecommendationParser.parse(from: content)

            #expect(recommendations.count == 3)
            #expect(recommendations[0].severity == .critical)
            #expect(recommendations[1].type == .security)
            #expect(recommendations[2].file == nil)
        }

        @Test("Parses recommendations with null file and line")
        func parsesNullFileAndLine() {
            let content = """
            <recommendations>
            [
              {
                "file": null,
                "line": null,
                "type": "general",
                "severity": "suggestion",
                "title": "General Comment",
                "comment": "Something to note"
              }
            ]
            </recommendations>
            """

            let recommendations = RecommendationParser.parse(from: content)

            #expect(recommendations.count == 1)
            #expect(recommendations[0].file == nil)
            #expect(recommendations[0].line == nil)
            #expect(recommendations[0].isInline == false)
        }

        @Test("Returns empty array when no recommendations block")
        func returnsEmptyWhenNoBlock() {
            let content = """
            This is a review without any structured recommendations.
            Just plain text review comments.
            """

            let recommendations = RecommendationParser.parse(from: content)

            #expect(recommendations.isEmpty)
        }

        @Test("Returns empty array for empty recommendations array")
        func returnsEmptyForEmptyArray() {
            let content = """
            <recommendations>
            []
            </recommendations>
            """

            let recommendations = RecommendationParser.parse(from: content)

            #expect(recommendations.isEmpty)
        }

        @Test("Returns empty array for malformed JSON")
        func returnsEmptyForMalformedJSON() {
            let content = """
            <recommendations>
            { this is not valid JSON }
            </recommendations>
            """

            let recommendations = RecommendationParser.parse(from: content)

            #expect(recommendations.isEmpty)
        }

        @Test("parseDetailed distinguishes no block from a malformed block")
        func parseDetailedReportsDiagnostic() {
            let malformed = RecommendationParser.parseDetailed(from: """
            Findings here.

            <recommendations>
            { this is not valid JSON }
            </recommendations>
            """)
            #expect(malformed.recommendations.isEmpty)
            #expect(malformed.diagnostic != nil, "A present but undecodable block must be reported, not treated as empty")
            #expect(malformed.diagnostic?.isDataLossRisk == true)

            let cutOff = RecommendationParser.parseDetailed(from: "Prose.\n<recommendations>\n[{\"title\": \"Half")
            #expect(cutOff.diagnostic?.isDataLossRisk == true, "a block cut off mid-output is not a prose-only review")

            let noBlock = RecommendationParser.parseDetailed(from: "Just prose, no structured block.")
            #expect(noBlock.recommendations.isEmpty)
            #expect(noBlock.diagnostic == .noBlock)
            #expect(noBlock.diagnostic?.isDataLossRisk == false)

            let clean = RecommendationParser.parseDetailed(from: """
            <recommendations>
            [{"title": "T", "comment": "C"}]
            </recommendations>
            """)
            #expect(clean.recommendations.count == 1)
            #expect(clean.diagnostic == nil, "A cleanly decoded block has no diagnostic even when findings were filtered")
        }

        @Test("Returns empty array when only opening tag present")
        func returnsEmptyWhenOnlyOpeningTag() {
            let content = """
            <recommendations>
            [{"title": "Test", "comment": "Comment"}]
            """

            let recommendations = RecommendationParser.parse(from: content)

            #expect(recommendations.isEmpty)
        }

        @Test("Returns empty array when only closing tag present")
        func returnsEmptyWhenOnlyClosingTag() {
            let content = """
            [{"title": "Test", "comment": "Comment"}]
            </recommendations>
            """

            let recommendations = RecommendationParser.parse(from: content)

            #expect(recommendations.isEmpty)
        }

        @Test("Uses default type when type is missing")
        func usesDefaultTypeWhenMissing() {
            let content = """
            <recommendations>
            [
              {
                "file": null,
                "line": null,
                "severity": "suggestion",
                "title": "Test",
                "comment": "Comment"
              }
            ]
            </recommendations>
            """

            let recommendations = RecommendationParser.parse(from: content)

            #expect(recommendations.count == 1)
            #expect(recommendations[0].type == .general)
        }

        @Test("Uses default severity when severity is missing")
        func usesDefaultSeverityWhenMissing() {
            let content = """
            <recommendations>
            [
              {
                "file": null,
                "line": null,
                "type": "bug",
                "title": "Test",
                "comment": "Comment"
              }
            ]
            </recommendations>
            """

            let recommendations = RecommendationParser.parse(from: content)

            #expect(recommendations.count == 1)
            #expect(recommendations[0].severity == .suggestion)
        }

        @Test("Handles whitespace around JSON")
        func handlesWhitespaceAroundJSON() {
            let content = """
            <recommendations>

                [
                  {"file": "test.swift", "line": 1, "type": "bug", "severity": "warning", "title": "Test", "comment": "Fix"}
                ]

            </recommendations>
            """

            let recommendations = RecommendationParser.parse(from: content)

            #expect(recommendations.count == 1)
        }

        @Test("Parses all severity levels correctly")
        func parsesAllSeverityLevels() {
            let content = """
            <recommendations>
            [
              {"title": "Critical", "comment": "c", "severity": "critical"},
              {"title": "Warning", "comment": "c", "severity": "warning"},
              {"title": "Suggestion", "comment": "c", "severity": "suggestion"},
              {"title": "Nitpick", "comment": "c", "severity": "nitpick"}
            ]
            </recommendations>
            """

            let recommendations = RecommendationParser.parse(from: content)

            #expect(recommendations.count == 4)
            #expect(recommendations[0].severity == .critical)
            #expect(recommendations[1].severity == .warning)
            #expect(recommendations[2].severity == .suggestion)
            #expect(recommendations[3].severity == .nitpick)
        }

        @Test("Parses all type values correctly")
        func parsesAllTypeValues() {
            let types = ["bug", "security", "performance", "style", "documentation", "refactoring", "testing", "general"]
            let json = types.map { "{\"title\": \"T\", \"comment\": \"c\", \"type\": \"\($0)\"}" }.joined(separator: ",")
            let content = "<recommendations>[\(json)]</recommendations>"

            let recommendations = RecommendationParser.parse(from: content)

            #expect(recommendations.count == types.count)
            #expect(recommendations[0].type == .bug)
            #expect(recommendations[1].type == .security)
            #expect(recommendations[2].type == .performance)
            #expect(recommendations[3].type == .style)
            #expect(recommendations[4].type == .documentation)
            #expect(recommendations[5].type == .refactoring)
            #expect(recommendations[6].type == .testing)
            #expect(recommendations[7].type == .general)
        }
    }

    // MARK: - Strip Block Tests

    @Suite("Strip Block Tests")
    struct StripBlockTests {

        @Test("Strips recommendations block from content")
        func stripsBlock() {
            let content = """
            Review header.

            Some review text.

            <recommendations>
            [{"title": "Test", "comment": "Comment"}]
            </recommendations>

            Review footer.
            """

            let stripped = RecommendationParser.stripRecommendationsBlock(from: content)

            #expect(!stripped.contains("<recommendations>"))
            #expect(!stripped.contains("</recommendations>"))
            #expect(stripped.contains("Review header"))
            #expect(stripped.contains("Some review text"))
            #expect(stripped.contains("Review footer"))
        }

        @Test("Returns unchanged content when no block present")
        func returnsUnchangedWhenNoBlock() {
            let content = """
            This is a review without structured recommendations.
            Just plain text.
            """

            let stripped = RecommendationParser.stripRecommendationsBlock(from: content)

            #expect(stripped == content)
        }

        @Test("Trims whitespace after stripping")
        func trimsWhitespaceAfterStripping() {
            let content = """
            Review text.

            <recommendations>
            []
            </recommendations>

            """

            let stripped = RecommendationParser.stripRecommendationsBlock(from: content)

            #expect(!stripped.hasSuffix("\n\n"))
        }

        @Test("Handles block at start of content")
        func handlesBlockAtStart() {
            let content = """
            <recommendations>
            [{"title": "Test", "comment": "Comment"}]
            </recommendations>
            Review text after.
            """

            let stripped = RecommendationParser.stripRecommendationsBlock(from: content)

            #expect(!stripped.contains("<recommendations>"))
            #expect(stripped.contains("Review text after"))
        }

        @Test("Handles block at end of content")
        func handlesBlockAtEnd() {
            let content = """
            Review text before.
            <recommendations>
            [{"title": "Test", "comment": "Comment"}]
            </recommendations>
            """

            let stripped = RecommendationParser.stripRecommendationsBlock(from: content)

            #expect(!stripped.contains("</recommendations>"))
            #expect(stripped.contains("Review text before"))
        }
    }

    // MARK: - Serialize Tests

    @Suite("Serialize Tests")
    struct SerializeTests {

        @Test("Serialize produces valid recommendations block")
        func serializeProducesValidBlock() {
            let recs = [
                PRRecommendation(file: "a.swift", line: 10, type: .bug, severity: .warning, confidence: .high, title: "Bug", comment: "Fix it"),
            ]

            let serialized = RecommendationParser.serialize(recs)

            #expect(serialized.contains("<recommendations>"))
            #expect(serialized.contains("</recommendations>"))
        }

        @Test("Serialize → parse roundtrip yields same recommendations")
        func serializeParseRoundtrip() {
            let original = [
                PRRecommendation(file: "a.swift", line: 10, type: .bug, severity: .critical, confidence: .high, title: "Crash bug", comment: "This will crash"),
                PRRecommendation(file: "b.swift", line: 20, type: .security, severity: .warning, confidence: .medium, title: "SQL injection", comment: "Sanitize input"),
                PRRecommendation(title: "Add tests", comment: "Need more coverage"),
            ]

            let serialized = RecommendationParser.serialize(original)
            let parsed = RecommendationParser.parse(from: serialized)

            #expect(parsed.count == original.count)

            for (orig, reparsed) in zip(original, parsed) {
                #expect(reparsed.file == orig.file)
                #expect(reparsed.line == orig.line)
                #expect(reparsed.type == orig.type)
                #expect(reparsed.severity == orig.severity)
                #expect(reparsed.confidence == orig.confidence)
                #expect(reparsed.title == orig.title)
                #expect(reparsed.comment == orig.comment)
            }
        }

        @Test("Serialize empty array produces empty block")
        func serializeEmptyArray() {
            let serialized = RecommendationParser.serialize([])

            #expect(serialized.contains("<recommendations>"))
            #expect(serialized.contains("[]"))
        }

        @Test("Serialize handles null file and line")
        func serializeNullFields() {
            let rec = PRRecommendation(title: "General", comment: "Note this")
            let serialized = RecommendationParser.serialize([rec])
            let parsed = RecommendationParser.parse(from: serialized)

            #expect(parsed.count == 1)
            #expect(parsed[0].file == nil)
            #expect(parsed[0].line == nil)
        }
    }

    // MARK: - Prompt Instructions Tests

    @Suite("Prompt Instructions Tests")
    struct PromptInstructionsTests {

        @Test("Prompt instructions contain recommendations tags")
        func containsRecommendationsTags() {
            #expect(RecommendationParser.promptInstructions.contains("<recommendations>"))
            #expect(RecommendationParser.promptInstructions.contains("</recommendations>"))
        }

        @Test("Prompt instructions document all severity levels of the standard scheme")
        func documentsAllSeverityLevels() {
            let text = RecommendationParser.promptInstructions(scheme: .standard)
            for severity in RecommendationSeverity.allCases {
                #expect(text.contains(severity.rawValue))
            }
        }

        @Test("Prompt instructions document common types")
        func documentsCommonTypes() {
            let commonTypes = ["bug", "security", "performance", "general"]
            for type in commonTypes {
                #expect(RecommendationParser.promptInstructions.contains(type))
            }
        }
    }
}

@Suite("Policy finding type")
struct PolicyFindingTypeTests {
    @Test("A team-rule finding parses as policy, and the format offers the type")
    func parsesPolicy() {
        let content = """
        <recommendations>
        [{"file": "A.swift", "line": 3, "type": "policy", "severity": "warning",
          "title": "Ships without a feature flag", "comment": "Gate it."}]
        </recommendations>
        """
        #expect(RecommendationParser.parse(from: content).first?.type == .policy)
        #expect(RecommendationParser.promptInstructions(scheme: .standard).contains("testing, policy, general"))
    }
}

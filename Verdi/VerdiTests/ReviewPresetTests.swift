import Foundation
import Testing
@testable import Verdi

@Suite("Review Preset Model Tests")
struct ReviewPresetTests {

    // MARK: - ReviewFocusArea Tests

    @Suite("Review Focus Area")
    struct ReviewFocusAreaTests {

        @Test("All 8 focus areas exist")
        func allCasesCount() {
            #expect(ReviewFocusArea.allCases.count == 8)
        }

        @Test("Each focus area has a non-empty display name")
        func displayNames() {
            for area in ReviewFocusArea.allCases {
                #expect(!area.displayName.isEmpty, "\(area.rawValue) has empty display name")
            }
        }

        @Test("Each focus area has an SF Symbol icon")
        func icons() {
            for area in ReviewFocusArea.allCases {
                #expect(!area.icon.isEmpty, "\(area.rawValue) has empty icon")
            }
        }

        @Test("Each focus area has prompt instructions")
        func promptInstructions() {
            for area in ReviewFocusArea.allCases {
                #expect(!area.promptInstructions.isEmpty, "\(area.rawValue) has empty instructions")
                // Each should contain at least a few bullet points
                #expect(area.promptInstructions.contains("- "), "\(area.rawValue) missing bullet points")
            }
        }

        @Test("Focus area identifiable uses rawValue")
        func identifiable() {
            let area = ReviewFocusArea.bugs
            #expect(area.id == "bugs")
        }

        @Test("Each focus area has scope boundaries")
        func scopeBoundaries() {
            for area in ReviewFocusArea.allCases {
                #expect(!area.scopeBoundaries.isEmpty, "\(area.rawValue) has empty scope boundaries")
                #expect(area.scopeBoundaries.contains("SCOPE BOUNDARIES"), "\(area.rawValue) missing SCOPE BOUNDARIES header")
            }
        }

        @Test("Scope boundaries reference other agents")
        func scopeBoundariesReferenceOtherAgents() {
            for area in ReviewFocusArea.allCases {
                let boundaries = area.scopeBoundaries
                // Each scope boundary should reference at least one other agent
                #expect(boundaries.contains("agent"), "\(area.rawValue) scope boundaries should reference other agents")
            }
        }

        @Test("Focus area Codable roundtrip")
        func codableRoundtrip() throws {
            let original: Set<ReviewFocusArea> = [.bugs, .security, .performance]
            let data = try JSONEncoder().encode(original)
            let decoded = try JSONDecoder().decode(Set<ReviewFocusArea>.self, from: data)
            #expect(decoded == original)
        }
    }

    // MARK: - ReviewStrategy Tests

    @Suite("Review Strategy")
    struct ReviewStrategyTests {

        @Test("Codable roundtrip preserves strategy")
        func codableRoundtrip() throws {
            for strategy in ReviewStrategy.allCases {
                let data = try JSONEncoder().encode(strategy)
                let decoded = try JSONDecoder().decode(ReviewStrategy.self, from: data)
                #expect(decoded == strategy)
            }
        }

        @Test("All strategies have display names")
        func displayNames() {
            for strategy in ReviewStrategy.allCases {
                #expect(!strategy.displayName.isEmpty)
            }
        }

        @Test("All strategies have descriptions")
        func descriptions() {
            for strategy in ReviewStrategy.allCases {
                #expect(!strategy.description.isEmpty)
            }
        }

        @Test("Strategy ID matches raw value")
        func idMatchesRawValue() {
            for strategy in ReviewStrategy.allCases {
                #expect(strategy.id == strategy.rawValue)
            }
        }
    }

    // MARK: - ReviewPreset Tests

    @Suite("Review Preset")
    struct PresetTests {

        @Test("Codable roundtrip preserves all fields including reviewStrategy")
        func codableRoundtrip() throws {
            let preset = ReviewPreset(
                id: UUID(),
                name: "Test",
                description: "A test preset",
                isBuiltIn: false,
                basePromptTemplate: "Review {url} with {focus_areas}",
                enabledFocusAreas: [.bugs, .testing],
                customInstructions: "Check thread safety",
                reviewStrategy: .parallelAgents,
                createdAt: Date(),
                updatedAt: Date()
            )

            let data = try JSONEncoder().encode(preset)
            let decoded = try JSONDecoder().decode(ReviewPreset.self, from: data)

            #expect(decoded.id == preset.id)
            #expect(decoded.name == preset.name)
            #expect(decoded.description == preset.description)
            #expect(decoded.isBuiltIn == preset.isBuiltIn)
            #expect(decoded.basePromptTemplate == preset.basePromptTemplate)
            #expect(decoded.enabledFocusAreas == preset.enabledFocusAreas)
            #expect(decoded.customInstructions == preset.customInstructions)
            #expect(decoded.reviewStrategy == .parallelAgents)
        }

        @Test("Backward compat: missing reviewStrategy defaults to .auto")
        func backwardCompatMissingStrategy() throws {
            // Simulate old JSON without reviewStrategy field
            let oldJSON = """
            {
                "id": "A1B2C3D4-E5F6-7890-ABCD-EF1234567890",
                "name": "Legacy Preset",
                "description": "Old preset",
                "isBuiltIn": false,
                "basePromptTemplate": "Review {url}",
                "enabledFocusAreas": ["bugs"],
                "customInstructions": "",
                "createdAt": 0,
                "updatedAt": 0
            }
            """

            let data = oldJSON.data(using: .utf8)!
            let decoded = try JSONDecoder().decode(ReviewPreset.self, from: data)

            #expect(decoded.reviewStrategy == .auto)
        }

        @Test("Duplicate creates new ID and sets isBuiltIn false")
        func duplicateBehavior() {
            let original = BuiltInPresets.defaultPreset
            let copy = original.duplicate(name: "My Copy")

            #expect(copy.id != original.id)
            #expect(copy.name == "My Copy")
            #expect(!copy.isBuiltIn)
            #expect(copy.enabledFocusAreas == original.enabledFocusAreas)
            #expect(copy.basePromptTemplate == original.basePromptTemplate)
        }

        @Test("Equatable compares by value")
        func equatable() {
            let a = BuiltInPresets.defaultPreset
            let b = BuiltInPresets.defaultPreset
            #expect(a == b)
            #expect(a != BuiltInPresets.thoroughPreset)
        }
    }

    // MARK: - Built-in Preset Tests

    @Suite("Built-in Presets")
    struct BuiltInPresetTests {

        @Test("Five built-in presets exist")
        func count() {
            #expect(BuiltInPresets.all.count == 5)
        }

        @Test("Stable UUIDs are consistent")
        func stableUUIDs() {
            #expect(BuiltInPresets.defaultPreset.id == BuiltInPresets.defaultID)
            #expect(BuiltInPresets.thoroughPreset.id == BuiltInPresets.thoroughID)
            #expect(BuiltInPresets.exhaustivePreset.id == BuiltInPresets.exhaustiveID)
            #expect(BuiltInPresets.quickPreset.id == BuiltInPresets.quickID)
            #expect(BuiltInPresets.securityPreset.id == BuiltInPresets.securityID)
        }

        @Test("All built-in presets are marked isBuiltIn")
        func allBuiltIn() {
            for preset in BuiltInPresets.all {
                #expect(preset.isBuiltIn, "\(preset.name) not marked as built-in")
            }
        }

        @Test("Default preset has expected focus areas")
        func defaultFocusAreas() {
            let expected: Set<ReviewFocusArea> = [.bugs, .security, .errorHandling, .performance, .testing]
            #expect(BuiltInPresets.defaultPreset.enabledFocusAreas == expected)
        }

        @Test("Thorough preset has all focus areas")
        func thoroughFocusAreas() {
            #expect(BuiltInPresets.thoroughPreset.enabledFocusAreas == Set(ReviewFocusArea.allCases))
        }

        @Test("Quick preset has minimal focus areas")
        func quickFocusAreas() {
            let expected: Set<ReviewFocusArea> = [.bugs, .security, .errorHandling]
            #expect(BuiltInPresets.quickPreset.enabledFocusAreas == expected)
        }

        @Test("Security preset focuses on security")
        func securityFocusAreas() {
            let expected: Set<ReviewFocusArea> = [.security, .errorHandling, .bugs]
            #expect(BuiltInPresets.securityPreset.enabledFocusAreas == expected)
        }

        @Test("All built-in presets have template placeholders")
        func templatesHavePlaceholders() {
            for preset in BuiltInPresets.all {
                #expect(preset.basePromptTemplate.contains("{url}"), "\(preset.name) missing {url}")
                #expect(preset.basePromptTemplate.contains("{focus_areas}"), "\(preset.name) missing {focus_areas}")
                #expect(preset.basePromptTemplate.contains("{recommendation_format}"), "\(preset.name) missing {recommendation_format}")
                #expect(preset.basePromptTemplate.contains("{feedback}"), "\(preset.name) missing {feedback}")
                #expect(preset.basePromptTemplate.contains("{custom_instructions}"), "\(preset.name) missing {custom_instructions}")
            }
        }

        @Test("Built-in preset IDs are tracked in allIDs set")
        func allIDsComplete() {
            #expect(BuiltInPresets.allIDs.count == 5)
            for preset in BuiltInPresets.all {
                #expect(BuiltInPresets.allIDs.contains(preset.id))
            }
        }
    }
}

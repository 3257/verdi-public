import Testing
import Foundation
@testable import Verdi

/// A preset is this app's own answer to "how thorough is this review", which is why effort and
/// models live on it rather than in a third set of knobs. These cover the chains that decide what
/// a review actually runs with, and that an untouched preset behaves exactly as it did before.
@Suite("Preset Effort and Model Tests")
struct ReviewPresetOverrideTests {

    private static func preset(
        effort: String? = nil,
        agentModels: [String: String] = [:],
        singlePassModel: String? = nil,
        providerAgentModels: [String: [String: String]] = [:],
        providerSinglePassModels: [String: String] = [:]
    ) -> ReviewPreset {
        ReviewPreset(
            id: UUID(),
            name: "Test",
            description: "",
            isBuiltIn: false,
            basePromptTemplate: "",
            enabledFocusAreas: [.bugs, .style],
            customInstructions: "",
            effort: effort,
            agentModels: agentModels,
            singlePassModel: singlePassModel,
            providerAgentModels: providerAgentModels,
            providerSinglePassModels: providerSinglePassModels,
            createdAt: Date(),
            updatedAt: Date()
        )
    }

    // MARK: - Models

    @Test("An area the preset does not name keeps the app default for it")
    func unnamedAreaKeepsTheAppDefault() {
        // Style defaults to a cheaper model in the app, and a preset that only raises bugs must
        // not drag the cheap areas up with it.
        let preset = Self.preset(agentModels: ["bugs": "opus"])
        #expect(preset.model(for: .bugs) == "opus")
        #expect(preset.model(for: .style) == ReviewModelSettings.model(for: .style))
    }

    @Test("A preset that names no models says so")
    func plainPresetOverridesNothing() {
        #expect(Self.preset().overridesModels == false)
        #expect(Self.preset(singlePassModel: "opus").overridesModels)
        #expect(Self.preset(agentModels: ["bugs": "opus"]).overridesModels)
    }

    @Test("The single agent follows the preset when it names a model")
    func singleAgentFollowsThePreset() {
        #expect(Self.preset(singlePassModel: "haiku").resolvedSinglePassModel == "haiku")
        #expect(Self.preset().resolvedSinglePassModel == ReviewModelSettings.singlePassModel)
    }

    @Test("A preset's own models are read per provider and stay nil where it names none")
    func ownModelsArePerProvider() {
        let preset = Self.preset(
            agentModels: ["bugs": "opus"],
            singlePassModel: "haiku",
            providerAgentModels: ["codex": ["bugs": "gpt-6-sol"]],
            providerSinglePassModels: ["codex": "gpt-6-luna"]
        )

        #expect(preset.ownSinglePassModel(for: .claudeCode) == "haiku")
        #expect(preset.ownSinglePassModel(for: .codex) == "gpt-6-luna")
        #expect(preset.ownModel(for: .bugs, provider: .claudeCode) == "opus")
        #expect(preset.ownModel(for: .bugs, provider: .codex) == "gpt-6-sol")
        #expect(preset.ownModel(for: .style, provider: .codex) == nil)
        #expect(Self.preset().ownSinglePassModel(for: .codex) == nil)
    }

    @Test("An app default row the preset overrides names the preset and its model")
    func overrideNoteNamesThePresetModel() {
        let note = ReviewModelOverrideNote.text(presetName: "Balanced", presetModel: "gpt-6-sol", provider: .codex)

        #expect(note == "Not used by Balanced, which sets \(ReviewModelSettings.label(for: "gpt-6-sol", provider: .codex)). Change it in Balanced models above.")
        #expect(ReviewModelOverrideNote.text(presetName: "Balanced", presetModel: nil, provider: .codex) == nil)
    }

    @Test("The preset's models reach the agent groups the plan builds")
    func planUsesThePresetsModels() {
        let preset = Self.preset(agentModels: ["bugs": "opus"])
        let plan = ReviewTiering.plan(
            strategy: .parallelAgents,
            lines: 2_000,
            files: 40,
            enabledAreas: [.bugs, .style],
            model: { preset.model(for: $0) }
        )
        let bugs = plan.groups.first { $0.lead == .bugs }
        #expect(bugs?.model == "opus")
    }

    @Test("Codex models stay separate from Claude aliases")
    func codexModelsAreProviderSpecific() {
        let preset = Self.preset(
            agentModels: ["bugs": "opus"],
            providerAgentModels: ["codex": ["bugs": "gpt-5.6-terra"]],
            providerSinglePassModels: ["codex": "gpt-5.6-sol"]
        )
        #expect(preset.model(for: .bugs, provider: .claudeCode) == "opus")
        #expect(preset.model(for: .bugs, provider: .codex) == "gpt-5.6-terra")
        #expect(preset.resolvedSinglePassModel(for: .codex) == "gpt-5.6-sol")
        #expect(ReviewModelSettings.choices(for: .codex).contains { $0.id == "gpt-5.6-sol" })
        #expect(!ReviewModelSettings.choices(for: .codex).contains { $0.id == "opus" })
    }

    // MARK: - Keeping a tuned preset

    @Test("Duplicating a preset carries its effort and models")
    func duplicateCarriesTheChoices() {
        // Otherwise duplicating a tuned preset silently resets the tuning.
        let original = Self.preset(effort: "xhigh", agentModels: ["bugs": "opus"], singlePassModel: "opus")
        let copy = original.duplicate(name: "Copy")
        #expect(copy.effort == "xhigh")
        #expect(copy.agentModels == ["bugs": "opus"])
        #expect(copy.singlePassModel == "opus")
        #expect(copy.id != original.id)
    }

    @Test("A preset survives a round trip through JSON")
    func presetIsCodable() throws {
        let original = Self.preset(effort: "max", agentModels: ["security": "opus"], singlePassModel: "sonnet")
        let decoded = try JSONDecoder().decode(ReviewPreset.self, from: JSONEncoder().encode(original))
        #expect(decoded.effort == "max")
        #expect(decoded.agentModels == ["security": "opus"])
        #expect(decoded.singlePassModel == "sonnet")
    }

    @Test("A preset saved before these fields existed still loads and behaves as before")
    func olderPresetDecodes() throws {
        let json = #"""
        {
          "id": "8C2E4F62-0A8E-4C1B-9E8D-2F3A4B5C6D7E",
          "name": "Legacy",
          "description": "",
          "isBuiltIn": true,
          "basePromptTemplate": "",
          "enabledFocusAreas": ["bugs"],
          "customInstructions": "",
          "createdAt": 780000000,
          "updatedAt": 780000000
        }
        """#
        let decoded = try JSONDecoder().decode(ReviewPreset.self, from: Data(json.utf8))
        #expect(decoded.effort == nil)
        #expect(decoded.agentModels.isEmpty)
        #expect(decoded.singlePassModel == nil)
        #expect(decoded.model(for: .bugs) == ReviewModelSettings.model(for: .bugs))
    }

    // MARK: - Effort, narrowest choice first

    @Test("Effort falls through the preset to the plan mapping")
    func effortFallsThroughThePreset() {
        #expect(ReviewEffortSettings.effort(
            reviewOverride: nil, repositoryEffort: nil, presetEffort: nil, tierEffort: "medium"
        ) == "medium")
    }

    @Test("A preset's effort beats the plan mapping")
    func presetEffortBeatsTheTier() {
        #expect(ReviewEffortSettings.effort(
            reviewOverride: nil, repositoryEffort: nil, presetEffort: "xhigh", tierEffort: "low"
        ) == "xhigh")
    }

    @Test("A repository beats its preset, and one review beats both")
    func narrowestChoiceWins() {
        #expect(ReviewEffortSettings.effort(
            reviewOverride: nil, repositoryEffort: "high", presetEffort: "low", tierEffort: ""
        ) == "high")
        #expect(ReviewEffortSettings.effort(
            reviewOverride: "max", repositoryEffort: "high", presetEffort: "low", tierEffort: ""
        ) == "max")
    }

    // MARK: - Which preset a review runs under

    @Test("A repository's default preset is recorded and resolved by path")
    func repositoryDefaultPresetIsRecorded() {
        let chosen = UUID()
        RepositoryOverrideIndex.update(from: [
            ConfiguredRepository(displayName: "Deep", owner: "acme", repoName: "deep", defaultPresetId: chosen)
        ])
        #expect(RepositoryOverrideIndex.defaultPresetId(forRepoPath: "acme/deep") == chosen)
        #expect(RepositoryOverrideIndex.defaultPresetId(forRepoPath: "acme/other") == nil)
    }

    @Test("A default preset alone is enough for a repository to be recorded")
    func presetAloneIsRecorded() {
        let chosen = UUID()
        let snapshot = RepositoryOverrideIndex.snapshot(of: [
            ConfiguredRepository(displayName: "Only preset", owner: "acme", repoName: "app", defaultPresetId: chosen)
        ])
        #expect(snapshot["acme/app"]?.defaultPresetId == chosen)
        #expect(snapshot["acme/app"]?.reviewEffort == nil)
    }
}

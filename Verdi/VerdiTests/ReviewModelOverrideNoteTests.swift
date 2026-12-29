import Testing
import Foundation
@testable import Verdi

@Suite("Review Model Override Note Tests")
struct ReviewModelOverrideNoteTests {
    private static func preset(_ name: String, singlePassModel: String? = nil) -> ReviewPreset {
        ReviewPreset(
            id: UUID(), name: name, description: "", isBuiltIn: false, basePromptTemplate: "",
            enabledFocusAreas: [.bugs], customInstructions: "", effort: nil, agentModels: [:],
            singlePassModel: singlePassModel, providerAgentModels: [:], providerSinglePassModels: [:],
            createdAt: Date(), updatedAt: Date()
        )
    }

    private static func repository(_ name: String, preset: ReviewPreset?, enabled: Bool = true,
                                   provider: PRReviewProviderType? = nil) -> ConfiguredRepository {
        ConfiguredRepository(displayName: name, owner: "acme", repoName: name, isEnabled: enabled,
                             reviewProvider: provider, defaultPresetId: preset?.id)
    }

    private static func note(_ repositories: [ConfiguredRepository], presets: [ReviewPreset],
                             selected: ReviewPreset) -> String? {
        ReviewModelOverrideNote.repositoryText(
            repositories: repositories, presets: presets, selectedPresetId: selected.id,
            provider: .claudeCode, presetModel: { $0.ownSinglePassModel(for: .claudeCode) })
    }

    @Test(TimeLimitTrait.timeLimit(.minutes(1)))
    func repositoryText_whenOneRepositoryPresetSetsTheModel_shouldNameRepositoryPresetAndModel() {
        let selected = Self.preset("Balanced")
        let deep = Self.preset("Deep", singlePassModel: "opus")
        let label = ReviewModelSettings.label(for: "opus", provider: .claudeCode)

        let text = Self.note([Self.repository("api", preset: deep)], presets: [selected, deep], selected: selected)

        #expect(text == "Also not used by acme/api, whose preset Deep sets \(label).")
    }

    @Test(TimeLimitTrait.timeLimit(.minutes(1)))
    func repositoryText_whenNoRepositoryPresetSetsTheModel_shouldReturnNil() {
        let selected = Self.preset("Balanced")
        let plain = Self.preset("Plain")
        let deep = Self.preset("Deep", singlePassModel: "opus")
        let repositories = [
            Self.repository("a", preset: plain),
            Self.repository("b", preset: deep, enabled: false),
            Self.repository("c", preset: deep, provider: .codex),
            Self.repository("d", preset: selected),
            Self.repository("e", preset: nil)
        ]

        #expect(Self.note(repositories, presets: [selected, plain, deep], selected: selected) == nil)
    }

    @Test(TimeLimitTrait.timeLimit(.minutes(1)))
    func repositoryText_whenManyRepositoriesQualify_shouldListThreeAndCountTheRest() {
        let selected = Self.preset("Balanced")
        let deep = Self.preset("Deep", singlePassModel: "opus")
        let repositories = ["a", "b", "c", "d", "e"].map { Self.repository($0, preset: deep) }

        let text = Self.note(repositories, presets: [selected, deep], selected: selected)

        #expect(text?.contains("acme/c (Deep sets") == true)
        #expect(text?.contains("acme/d") == false)
        #expect(text?.hasSuffix(" and 2 more.") == true)
    }
}

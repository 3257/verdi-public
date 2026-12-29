import Foundation
import Testing
@testable import Verdi

@Suite("Watcher review configuration")
struct WatcherReviewConfigurationTests {
    @Test("Nothing saved, or anything but a preset id, reads as the repository default")
    func storage() throws {
        let defaults = try #require(UserDefaults(suiteName: "watcher-configuration-\(UUID())"))
        #expect(PRWatchSettings.reviewConfiguration(in: defaults) == .repositoryDefault)
        defaults.set("not an id", forKey: WatcherReviewConfiguration.storageKey)
        #expect(PRWatchSettings.reviewConfiguration(in: defaults) == .repositoryDefault)
        defaults.set(WatcherReviewConfiguration.preset(BuiltInPresets.deepID).storageValue,
                     forKey: WatcherReviewConfiguration.storageKey)
        #expect(PRWatchSettings.reviewConfiguration(in: defaults) == .preset(BuiltInPresets.deepID))
        defaults.set(WatcherReviewConfiguration.repositoryDefault.storageValue, forKey: WatcherReviewConfiguration.storageKey)
        #expect(PRWatchSettings.reviewConfiguration(in: defaults) == .repositoryDefault)
    }

    @Test("Only Quick forces the quick plan and low effort; the others run as configured")
    func reviewArguments() {
        let repository = WatcherReviewConfiguration.repositoryDefault.reviewArguments
        #expect(repository.presetId == nil && repository.tierOverride == nil && repository.effortOverride == nil)

        let quick = WatcherReviewConfiguration.preset(BuiltInPresets.quickID).reviewArguments
        #expect(quick.presetId == BuiltInPresets.quickID && quick.tierOverride == .quick && quick.effortOverride == "low")

        let deep = WatcherReviewConfiguration.preset(BuiltInPresets.deepID).reviewArguments
        #expect(deep.presetId == BuiltInPresets.deepID && deep.tierOverride == nil && deep.effortOverride == nil)
    }
}

@Suite("What a review will run")
struct ReviewRunSummaryTests {
    private let claude = PRReviewProviderRegistry.make(type: .claudeCode).capabilities

    private func summary(_ preset: ReviewPreset, repositoryEffort: String? = nil,
                         configuration: WatcherReviewConfiguration = .repositoryDefault) -> ReviewRunSummary {
        let arguments = configuration.reviewArguments
        return ReviewRunSummary.make(preset: preset, provider: .claudeCode, providerName: "Claude Code",
                                     capabilities: claude, repositoryEffort: repositoryEffort,
                                     tierOverride: arguments.tierOverride, effortOverride: arguments.effortOverride)
    }

    @Test("Balanced runs one Opus agent at medium effort")
    func balanced() {
        #expect(summary(BuiltInPresets.defaultPreset).line == "Claude Code · Balanced · Opus · Medium effort · 1 agent")
    }

    @Test("Deep names each group's model once, and its agent count")
    func deep() {
        let deep = summary(BuiltInPresets.deepPreset)
        #expect(deep.models == ["Fable", "Sonnet"])
        #expect(deep.effort == "High effort" && deep.agents == "2 agents")
    }

    @Test("The watcher's Quick is one Sonnet agent at low effort, what Friday's run used")
    func watcherQuick() {
        let quick = summary(BuiltInPresets.quickPreset, configuration: .preset(BuiltInPresets.quickID))
        #expect(quick.line == "Claude Code · Quick · Sonnet · Low effort · 1 agent")
    }

    @Test("A repository's effort outranks the configuration's")
    func repositoryEffort() {
        #expect(summary(BuiltInPresets.defaultPreset, repositoryEffort: "high").effort == "High effort")
        #expect(summary(BuiltInPresets.defaultPreset, repositoryEffort: "").effort == "CLI default effort")
    }

    @Test("An automatic configuration names the single-pass model and the area models it may run")
    func automaticNamesBothModels() {
        var auto = BuiltInPresets.defaultPreset
        auto.reviewStrategy = .auto
        auto.enabledFocusAreas = [.bugs, .style]
        auto.singlePassModel = "opus"
        auto.agentModels = ["bugs": "opus", "style": "sonnet"]

        #expect(summary(auto).models == ["Opus", "Sonnet"])
        #expect(summary(auto).agents == "agents by PR size")
    }

    @Test("A custom command names neither a model nor an effort")
    func customCommand() {
        let custom = ReviewRunSummary.make(
            preset: BuiltInPresets.defaultPreset, provider: .custom, providerName: "Custom Command",
            capabilities: [], repositoryEffort: nil)
        #expect(custom.line == "Custom Command · Balanced · model set by the command · 1 agent")
    }
}

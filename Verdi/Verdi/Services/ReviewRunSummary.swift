import Foundation

/// What a review will run before the PR's size is known: provider, configuration, models, effort
/// and agents. It resolves through the same preset, plan and effort rules the review itself uses,
/// so the line shown in Settings cannot drift from what runs.
struct ReviewRunSummary: Equatable {
    let providerName: String
    let presetName: String
    let models: [String]
    /// nil when the provider takes no effort setting
    let effort: String?
    let agents: String
    /// The repository has risk paths, so a PR that touches one runs deeper than this line says
    var raisesOnRiskPaths = false

    /// "Claude Code · Balanced · Opus · Medium effort · 1 agent"
    var line: String {
        ([providerName, presetName, models.joined(separator: " + ")] + [effort].compactMap { $0 } + [agents]
            + (raisesOnRiskPaths ? ["deeper on risk paths"] : []))
            .joined(separator: " · ")
    }

    /// Pure form: everything it reads is passed in, so it is testable without saved settings
    static func make(
        preset: ReviewPreset,
        provider: PRReviewProviderType,
        providerName: String,
        capabilities: ReviewProviderCapabilities,
        repositoryEffort: String?,
        tierOverride: ReviewTier? = nil,
        effortOverride: String? = nil,
        hasRiskPaths: Bool = false
    ) -> ReviewRunSummary {
        let plan = ReviewTiering.plan(
            strategy: preset.reviewStrategy,
            lines: nil,
            files: 0,
            enabledAreas: preset.enabledFocusAreas,
            thresholds: preset.resolvedTierThresholds,
            model: { preset.model(for: $0, provider: provider) },
            forcedTier: tierOverride
        )
        let bySize = tierOverride == nil && preset.reviewStrategy == .auto

        var models: [String] = []
        if capabilities.contains(.modelSelection) {
            // Same rule as the orchestrator: more than one group runs each group's model
            // By size, a small PR runs the single-pass model and a large one the areas' models
            let chosen = bySize
                ? [preset.resolvedSinglePassModel(for: provider)]
                    + ReviewFocusArea.allCases.filter(preset.enabledFocusAreas.contains).map { preset.model(for: $0, provider: provider) }
                : plan.groups.count > 1
                    ? plan.groups.map(\.model)
                    : [preset.resolvedSinglePassModel(for: provider)]
            for model in chosen {
                // "Opus", not "Opus (latest available)": the line names several models side by side
                let label = model.isEmpty
                    ? "CLI default model"
                    : ReviewModelSettings.label(for: model, provider: provider).components(separatedBy: " (")[0]
                if !models.contains(label) { models.append(label) }
            }
        } else {
            models = ["model set by the command"]
        }

        var effort: String?
        if capabilities.contains(.effortSelection) {
            if let chosen = effortOverride ?? repositoryEffort ?? preset.effort {
                effort = chosen.isEmpty ? "CLI default effort" : "\(ReviewEffortSettings.label(for: chosen)) effort"
            } else if bySize {
                effort = "effort by PR size"
            } else {
                effort = "\(ReviewEffortSettings.label(for: ReviewEffortSettings.effort(for: plan.tier))) effort"
            }
        }

        let agents = bySize ? "agents by PR size" : "\(plan.agentCount) agent\(plan.agentCount == 1 ? "" : "s")"
        return ReviewRunSummary(providerName: providerName, presetName: preset.name, models: models,
                                effort: effort, agents: agents, raisesOnRiskPaths: hasRiskPaths)
    }

    /// What a review of this repository runs: started from Review with no choice made, or by the
    /// watcher when a configuration is given
    @MainActor
    static func forRepository(_ repoPath: String, watcher configuration: WatcherReviewConfiguration? = nil) -> ReviewRunSummary {
        let arguments = (configuration ?? .repositoryDefault).reviewArguments
        let provider = PRReviewProviderManager.shared.provider(forRepoPath: repoPath)
        let riskPaths = ConfigurationStore.shared.repositories.first {
            $0.repoPath.lowercased() == repoPath.lowercased()
        }?.reviewGuidance?.riskPaths ?? []
        return make(
            preset: ReviewPresetStore.shared.preset(chosen: arguments.presetId, repoPath: repoPath),
            provider: provider.type,
            providerName: provider.name,
            capabilities: provider.capabilities,
            repositoryEffort: RepositoryOverrideIndex.overrides(forRepoPath: repoPath).reviewEffort,
            tierOverride: arguments.tierOverride,
            effortOverride: arguments.effortOverride,
            hasRiskPaths: !riskPaths.isEmpty
        )
    }
}

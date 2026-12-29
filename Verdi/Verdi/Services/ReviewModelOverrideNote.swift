import Foundation

/// The warning under an app-default model row that the selected configuration overrides
enum ReviewModelOverrideNote {
    static func text(presetName: String, presetModel: String?, provider: PRReviewProviderType) -> String? {
        guard let presetModel else { return nil }
        let label = ReviewModelSettings.label(for: presetModel, provider: provider)
        return "Not used by \(presetName), which sets \(label). Change it in \(presetName) models above."
    }
}

extension ReviewModelOverrideNote {
    private static let listedRepositoryLimit = 3

    /// The enabled repositories whose own preset sets this row's model, when it is not the preset
    /// selected in Settings (that one has its own note). A repository that runs another provider
    /// does not use this provider's row at all.
    static func repositoryText(
        repositories: [ConfiguredRepository],
        presets: [ReviewPreset],
        selectedPresetId: UUID,
        provider: PRReviewProviderType,
        presetModel: (ReviewPreset) -> String?
    ) -> String? {
        let entries: [(repo: String, preset: String, model: String)] = repositories.compactMap { repository in
            guard repository.isEnabled,
                  (repository.reviewProvider ?? provider) == provider,
                  let presetId = repository.defaultPresetId, presetId != selectedPresetId,
                  let preset = presets.first(where: { $0.id == presetId }),
                  let model = presetModel(preset) else { return nil }
            return (repository.repoPath, preset.name, ReviewModelSettings.label(for: model, provider: provider))
        }
        guard let first = entries.first else { return nil }
        if entries.count == 1 {
            return "Also not used by \(first.repo), whose preset \(first.preset) sets \(first.model)."
        }
        let listed = entries.prefix(listedRepositoryLimit)
            .map { "\($0.repo) (\($0.preset) sets \($0.model))" }
            .joined(separator: ", ")
        let more = entries.count - listedRepositoryLimit
        return "Also not used by \(listed)\(more > 0 ? " and \(more) more" : "")."
    }

    static func joined(_ notes: String?...) -> String? {
        let present = notes.compactMap { $0 }
        return present.isEmpty ? nil : present.joined(separator: " ")
    }
}

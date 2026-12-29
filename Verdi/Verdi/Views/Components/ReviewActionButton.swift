import SwiftUI

/// What a review action was asked to run as.
///
/// Nothing chosen is the common case and means "use the repository's default preset, or the one
/// selected in Settings". A preset carries its models and effort; the menu displays the resolved
/// effort as context while the choice remains a preset. `effort` stays for explicit overrides.
struct ReviewRequest: Equatable, Sendable {
    var presetId: UUID?
    var effort: String?

    static let `default` = ReviewRequest()
}

/// Full reviews share one symbol wherever they start; delta reviews use the diff symbol.
enum ReviewActionSymbols {
    static let fullReview = "sparkles"
    static let changes = "plus.forwardslash.minus"
}

/// The preset a review will run under if nothing is chosen, and the others to choose from.
@MainActor
enum ReviewPresetChoice {
    static func resolved(for repoPath: String?) -> ReviewPreset {
        ReviewPresetStore.shared.preset(chosen: nil, repoPath: repoPath)
    }

    static func menuTitle(for preset: ReviewPreset, repoPath: String?) -> String {
        let repositoryEffort = RepositoryOverrideIndex.overrides(forRepoPath: repoPath).reviewEffort
        let plan = ReviewTiering.plan(
            strategy: preset.reviewStrategy,
            lines: nil,
            files: 0,
            enabledAreas: preset.enabledFocusAreas,
            thresholds: preset.resolvedTierThresholds,
            model: { _ in "" }
        )
        let effort = repositoryEffort ?? preset.effort
        let effortLabel: String
        if let effort {
            effortLabel = effort.isEmpty ? "CLI default" : "\(ReviewEffortSettings.label(for: effort)) effort"
        } else if preset.reviewStrategy == .auto {
            effortLabel = "Effort by PR size"
        } else {
            effortLabel = "\(ReviewEffortSettings.label(for: ReviewEffortSettings.effort(for: plan.tier))) effort"
        }
        let overrideLabel = repositoryEffort == nil ? "" : " (repo override)"
        let agents = preset.reviewStrategy == .auto
            ? "Agents by PR size"
            : "\(plan.agentCount) agent\(plan.agentCount == 1 ? "" : "s")"
        return "\(preset.name) · \(effortLabel)\(overrideLabel) · \(agents)"
    }

    /// Explains what a plain click does, which is the question the menu answers
    static func help(_ title: String, repoPath: String?) -> String {
        "\(title) with the \(resolved(for: repoPath).name) preset."
    }
}

/// A review button that runs the preset already in force, and offers the others on a right-click.
///
/// It is an `ExpandableIconButton`, not a `Menu`: macOS flattens a menu's label, so the capsule,
/// the border and the label that grows on hover were all dropped, and the control stopped looking
/// like the buttons beside it. The preset choices moved to the context menu, where a second click
/// reaches them without a chevron competing for the same few points.
struct ReviewActionButton: View {
    let title: String
    let systemImage: String
    /// Resolves which preset a plain click would use, so the menu can mark it
    var repoPath: String?
    var isPrimary = false
    /// Names the action at all times, for a header that labels what costs money
    var showsTitle = false
    let start: (ReviewRequest) -> Void

    var body: some View {
        button
        .contextMenu {
            Section("Review with preset") {
                ReviewPresetChoices(repoPath: repoPath, start: start)
            }
        }
        .help("\(ReviewPresetChoice.help(title, repoPath: repoPath))\nRight-click to pick a stronger one.")
        .accessibilityIdentifier("review-action-\(title.lowercased().replacing(" ", with: "-"))")
    }

    @ViewBuilder
    private var button: some View {
        if showsTitle {
            Button { start(.default) } label: { Label(title, systemImage: systemImage) }
                .buttonStyle(.bordered)
        } else {
            ExpandableIconButton(title, systemImage: systemImage, isPrimary: isPrimary) {
                start(.default)
            }
        }
    }
}

/// The same action and the same preset choices, for a row's context menu
struct ReviewPresetMenuItems: View {
    let action: String
    let systemImage: String
    var repoPath: String?
    let start: (ReviewRequest) -> Void

    @State private var presetStore = ReviewPresetStore.shared
    @State private var providerManager = PRReviewProviderManager.shared

    private var title: String {
        // Read the shared observable manager here, rather than resolving the title in the parent
        // list. This keeps context menus in already-open windows current after Settings changes.
        "\(action) with \(providerManager.provider(forRepoPath: repoPath).name)"
    }

    var body: some View {
        Button {
            start(.default)
        } label: {
            Label(title, systemImage: systemImage)
        }
        .help(ReviewPresetChoice.help(title, repoPath: repoPath))

        if presetStore.presets.count > 1 {
            Menu("\(title) with preset") {
                ReviewPresetChoices(repoPath: repoPath, start: start)
            }
        }
    }
}

/// One item per preset, with the one a plain click would use marked
struct ReviewPresetChoices: View {
    var repoPath: String?
    let start: (ReviewRequest) -> Void

    @State private var presetStore = ReviewPresetStore.shared

    var body: some View {
        let resolved = ReviewPresetChoice.resolved(for: repoPath)
        ForEach(presetStore.sortedPresets) { preset in
            let title = ReviewPresetChoice.menuTitle(for: preset, repoPath: repoPath)
            Button {
                start(ReviewRequest(presetId: preset.id))
            } label: {
                if preset.id == resolved.id {
                    Label(title, systemImage: "checkmark")
                } else {
                    Text(title)
                }
            }
        }
    }
}

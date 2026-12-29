import SwiftUI

/// What authors did with posted findings, once their PRs were merged or closed
struct AuthorOutcomesSection: View {
    let outcomes: AuthorOutcomeCalibration
    let store: ReviewedPRStore
    /// Rebuilds the report from disk once the threads are read
    let reload: () async -> Void
    @State private var dimension: AuthorOutcomeCalibration.Dimension = .type
    @State private var isReading = false

    var body: some View {
        Section {
            if outcomes.all.total == 0 {
                SettingsSearchableText("No outcomes yet. Verdi reads a PR's review threads once it is merged or "
                                       + "closed, the next time Reviewed PRs refreshes.")
                    .foregroundStyle(.secondary)
            } else {
                SettingsPicker("Group by", selection: $dimension) {
                    ForEach(AuthorOutcomeCalibration.Dimension.allCases) { SettingsSearchableText($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 4) {
                    GridRow {
                        ForEach([dimension.rawValue, "Settled", "Fixed", "Pushback", "Deferred", "Ignored"],
                                id: \.self) { title in
                            SettingsSearchableText(title)
                                .font(AppTypography.font(.caption).bold())
                                .foregroundStyle(.secondary)
                        }
                    }
                    Divider()
                    ForEach([outcomes.all] + (outcomes.rows[dimension] ?? [])) { row in
                        GridRow {
                            SettingsSearchableText(row.key).textSelection(.enabled)
                            SettingsSearchableText("\(row.total)")
                            SettingsSearchableText(Percent.format(row.rate(.fixed)))
                            SettingsSearchableText(Percent.format(row.rate(.pushback)))
                            SettingsSearchableText(Percent.format(row.rate(.deferred)))
                            SettingsSearchableText(Percent.format(row.rate(.ignored, .resolvedSilently)))
                        }
                        .font(AppTypography.font(.callout))
                        .fontWeight(row.key == outcomes.all.key ? .semibold : nil)
                    }
                }
            }
            HStack {
                Spacer()
                if isReading { ProgressView().controlSize(.small) }
                SettingsButton("Read again from GitHub", systemImage: "arrow.down.circle") {
                    Task {
                        isReading = true
                        await PostedFindingOutcomeHarvester.harvest(store: store, force: true)
                        await reload()
                        isReading = false
                    }
                }
                    .controlSize(.small)
                    .disabled(isReading)
            }
        } header: {
            SettingsLabel("What authors did", systemImage: "arrow.triangle.branch")
        } footer: {
            SettingsSearchableText("From the review threads of posted inline findings on merged or closed PRs. "
                                   + "Fixed means GitHub marked the line outdated or the author replied with a fix; "
                                   + "a line can change for other reasons, so read it as an estimate. "
                                   + "Ignored includes threads resolved without a reply.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
    }
}

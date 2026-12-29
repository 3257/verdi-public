import SwiftUI

/// Settings tab: why a review would fail right now
struct HealthSettingsTab: View {
    var body: some View {
        Form {
            HealthCheckSection()
                .id("health.checks")
                .settingsSearchSection("health.checks")
        }
        .formStyle(.grouped)
    }
}

/// Why a review would fail right now: gh session, provider, identity, clones, worktree slots
struct HealthCheckSection: View {
    @State private var results: [HealthCheckResult] = []
    @State private var isRunning = false
    @State private var lastRun: Date?
    @State private var configStore = ConfigurationStore.shared
    @State private var providerManager = PRReviewProviderManager.shared

    var body: some View {
        Section {
            if results.isEmpty && isRunning {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    SettingsSearchableText("Running checks…")
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(results) { result in
                    HealthCheckRow(result: result) { Task { await runChecks() } }
                }
            }
            HStack {
                if let lastRun {
                    SettingsRelativeText(prefix: "Checked ", date: lastRun)
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                SettingsButton(isRunning ? "Checking…" : "Run checks", systemImage: "stethoscope") {
                    Task { await runChecks() }
                }
                .controlSize(.small)
                .disabled(isRunning)
            }
        } header: {
            SettingsLabel("Health", systemImage: "heart.text.square")
        } footer: {
            SettingsSearchableText("Red items stop a review before it starts. Orange items make it slower or more expensive, or leave a filter without data.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
        .task { await runChecks() }
        .settingsSearchContent(results.flatMap { [$0.title, $0.detail] }, anchor: "health.checks")
    }

    private func runChecks() async {
        isRunning = true
        defer { isRunning = false }
        let providers = HealthChecker.providersByRepoPath(configStore.repositories) {
            providerManager.provider(forRepoPath: $0)
        }
        results = await HealthChecker.run(
            repositories: configStore.repositories,
            provider: providerManager.currentProvider,
            providersByRepoPath: providers
        )
        lastRun = Date()
    }
}

/// One check: icon, title, detail
private struct HealthCheckRow: View {
    let result: HealthCheckResult
    /// Run again after a fix, so the row answers for itself
    let recheck: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                SettingsSearchableText(result.title)
                    .font(AppTypography.font(.callout))
                SettingsSearchableText(result.detail)
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                if let fix = result.fix {
                    SettingsButton(fix.label, systemImage: "folder.badge.plus") { perform(fix) }
                        .controlSize(.small)
                        .accessibilityIdentifier("health-fix-\(result.id)")
                }
            }
        }
        .padding(.vertical, 2)
        // The state was carried only by the icon's colour, which says nothing out loud, and the
        // detail was only ever drawn. A group's accessibility value is not surfaced, so all
        // three go in the label, separated so a reader and a test can tell them apart.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(result.title) — \(stateDescription) — \(result.detail)")
        .accessibilityIdentifier("health-check-\(result.id)")
    }

    /// Runs the fix the check named, then asks the section to check again
    private func perform(_ fix: HealthFix) {
        switch fix {
        case .addCloneFolder:
            CloneFolderPicker.choose { chosen in
                guard !chosen.isEmpty else { return }
                LocalCloneSettings.addSearchRoots(chosen)
                recheck()
            }
        case .chooseNotesFolder:
            NotesFolderPicker.choose { path in
                guard path != nil else { return }
                recheck()
            }
        }
    }

    /// The state in words, for the accessibility label
    private var stateDescription: String {
        switch result.state {
        case .ok: "ok"
        case .warning: "warning"
        case .error: "error"
        case .info: "info"
        }
    }

    private var icon: String {
        switch result.state {
        case .ok: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        case .info: "info.circle"
        }
    }

    private var tint: Color {
        switch result.state {
        case .ok: Color.appSuccess
        case .warning: Color.appWarning
        case .error: Color.appError
        case .info: .secondary
        }
    }
}

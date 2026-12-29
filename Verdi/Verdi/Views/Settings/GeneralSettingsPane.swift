import AppKit
import SwiftUI

/// Settings → General: integrations, AI features and display options
struct GeneralSettingsPane: View {
    @Environment(\.openWindow) private var openWindow
    @State private var featureFlags = FeatureFlags.shared
    @State private var appearance = AppAppearanceSettings.shared
    @State private var telemetryConsent = TelemetryConsent.shared

    var body: some View {
        Form {
            // MARK: - Feature Flags

            Section {
                ForEach(featureFlags.integrationFeatures, id: \.key) { feature in
                    FeatureToggleRow(
                        icon: feature.icon,
                        name: feature.name,
                        description: feature.description,
                        isEnabled: feature.isEnabled
                    )

                    // Add GitHub connection picker after GitHub toggle
                    if feature.key == "feature.github.enabled" && featureFlags.githubEnabled {
                        GitHubAuthModeRow(featureFlags: featureFlags)
                        GitHubTokenSettingsSection()
                    }

                    if feature.key == "feature.bitrise.enabled" && featureFlags.bitriseEnabled {
                        BitriseTokenSettingsSection()
                    }
                }
            } header: {
                SettingsLabel("Integrations", systemImage: "link")
            } footer: {
                SettingsSearchableText("Enable or disable integrations with external services.")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            }
            .id("general.integrations")
            .settingsSearchSection("general.integrations")

            Section {
                ForEach(featureFlags.aiFeatures, id: \.key) { feature in
                    FeatureToggleRow(
                        icon: feature.icon,
                        name: feature.name,
                        description: feature.description,
                        isEnabled: feature.isEnabled
                    )
                }
            } header: {
                SettingsLabel("AI Features", systemImage: "brain")
            } footer: {
                SettingsSearchableText("Enable or disable AI-powered features.")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            }
            .id("general.ai")
            .settingsSearchSection("general.ai")

            Section {
                SettingsToggle("Help improve Verdi", isOn: telemetryBinding)
                    .accessibilityIdentifier("telemetry-consent-toggle")
                SettingsSearchableText("Optional crash reports and diagnostic breadcrumbs are sent to Sentry only when enabled and configured. Reports may contain technical details about errors and app state. Verdi does not currently send usage analytics.")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            } header: {
                SettingsLabel("Privacy and diagnostics", systemImage: "hand.raised")
            }
            .id("general.privacy")
            .settingsSearchSection("general.privacy")

            Section {
                FeatureToggleRow(
                    icon: "person.3",
                    name: "Team filter",
                    description: "Filter repository PRs by the GitHub team requested to review",
                    isEnabled: $featureFlags.teamQueryFilterEnabled
                )

                FeatureToggleRow(
                    icon: "tag",
                    name: "Ticket prefix filter",
                    description: "Keep Jira-style title prefixes available for older or specialized queries",
                    isEnabled: $featureFlags.ticketPrefixQueryFilterEnabled
                )
            } header: {
                SettingsLabel("Query Filters", systemImage: "line.3.horizontal.decrease.circle")
            } footer: {
                SettingsSearchableText("Disabled filters are hidden and ignored, but their values remain saved if you enable them again.")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            }
            .id("general.filters")
            .settingsSearchSection("general.filters")

            Section {
                SettingsPicker("Palette", selection: paletteBinding) {
                    ForEach(AppPalette.allCases) { palette in
                        SettingsSearchableText(palette.name).tag(palette)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("appearance-palette")

                PalettePreview(palette: selectedPalette)

                SettingsPicker("Text size", selection: Binding(
                    get: { appearance.textSize },
                    set: { appearance.textSize = $0 }
                )) {
                    ForEach(AppTextSize.allCases) { size in
                        SettingsSearchableText(size.name).tag(size)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("appearance-text-size")

                VStack(alignment: .leading, spacing: 4) {
                    SettingsSearchableText("Pull request title").font(.appSectionTitle)
                    SettingsSearchableText("Review details and comments").font(.appRowTitle)
                    SettingsSearchableText("Repository · author · date").font(.appMetadata)
                }
                .accessibilityLabel("Text size preview")

                DisclosureGroup("Palette credits and licenses") {
                    SettingsSearchableText(paletteLicenses)
                        .font(AppTypography.font(.caption))
                        .textSelection(.enabled)
                }

                DisclosureGroup("Third-party notices") {
                    SettingsSearchableText(thirdPartyNotices)
                        .font(AppTypography.font(.caption))
                        .textSelection(.enabled)
                }
                .accessibilityIdentifier("third-party-notices")
            } header: {
                SettingsLabel("Appearance", systemImage: "paintpalette")
            } footer: {
                SettingsSearchableText(selectedPalette.summary)
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            }
            .id("general.appearance")
            .settingsSearchSection("general.appearance")

            // MARK: - Display Settings

            Section {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        SettingsSearchableText("File Path Depth")
                        Spacer()
                        Stepper(value: $featureFlags.filePathDisplayDepth, in: 0...4) {
                            SettingsSearchableText("\(featureFlags.filePathDisplayDepth)")
                                .frame(width: 30)
                        }
                    }

                    SettingsSearchableText(pathDepthExample)
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                }
            } header: {
                SettingsLabel("Display Settings", systemImage: "eye")
            } footer: {
                    SettingsSearchableText("Configure how file paths are displayed in the diff view.")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            }
            .id("general.display")
            .settingsSearchSection("general.display")

            Section {
                SettingsButton("Open first-run setup…") {
                    openWindow(id: FirstRunSetupWindow.windowID)
                }
                .accessibilityIdentifier("reopen-first-run-setup")
            } header: {
                SettingsLabel("Setup", systemImage: "sparkles")
            } footer: {
                SettingsSearchableText("Reopen the optional guide for connecting GitHub, choosing a review provider, and adding repositories.")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            }
            .id("general.setup")
            .settingsSearchSection("general.setup")
        }
        .formStyle(.grouped)
    }

    /// Example path display based on current depth setting
    private var pathDepthExample: String {
        let examplePath = "SampleApp/UI/Coordinators/Library/LibraryCoordinator.swift"
        let shortened = PathFormatting.shortenPath(examplePath, depth: featureFlags.filePathDisplayDepth)
        return "Example: \(shortened)"
    }

    private var selectedPalette: AppPalette {
        appearance.palette
    }

    private var paletteLicenses: String {
        VerdiResources.text(named: "PaletteLicenses", withExtension: "txt") ?? "Palette credits unavailable."
    }

    private var thirdPartyNotices: String {
        VerdiResources.text(named: "THIRD_PARTY_NOTICES", withExtension: "md") ?? "Third-party notices unavailable."
    }

    private var paletteBinding: Binding<AppPalette> {
        Binding(
            get: { appearance.palette },
            set: { appearance.palette = $0 }
        )
    }

    private var telemetryBinding: Binding<Bool> {
        Binding(
            get: { telemetryConsent.isEnabled },
            set: { telemetryConsent.setEnabled($0) }
        )
    }
}

/// Shows each palette in semantic groups, rather than presenting a loose collection of colours.
private struct PalettePreview: View {
    let palette: AppPalette

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PaletteColorGroup(
                title: "Brand",
                colors: [("Action", palette.primary), ("Accent", palette.accent), ("Surface", palette.backgroundMedium)]
            )
            PaletteColorGroup(
                title: "Status",
                colors: [("Success", palette.success), ("Warning", palette.warning), ("Error", palette.error)]
            )
            PaletteColorGroup(
                title: "Interface",
                colors: [("Background", palette.canvas), ("Text", palette.text), ("Selection", palette.primary)]
            )
        }
        .padding(.vertical, 4)
    }
}

private struct PaletteColorGroup: View {
    let title: String
    let colors: [(String, Color)]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            SettingsSearchableText(title)
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                ForEach(colors, id: \.0) { name, color in
                    HStack(spacing: 5) {
                        Circle()
                            .fill(color)
                            .frame(width: 14, height: 14)
                            .overlay(Circle().stroke(.primary.opacity(0.16), lineWidth: 1))
                        SettingsSearchableText(name)
                            .font(AppTypography.font(.caption))
                    }
                }
            }
        }
    }
}

/// Row for choosing how the app connects to GitHub (gh session, gh with token, REST with token)
private struct GitHubAuthModeRow: View {
    @Bindable var featureFlags: FeatureFlags

    /// Account reported by `gh auth status`, nil while loading or when not logged in
    @State private var ghAccount: String?
    @State private var ghStatusChecked = false
    @State private var tokenProfileCount = 0

    // Load through the configured store on appearance, never during view construction.
    @State private var tokenSource = CredentialStore.CredentialSource.notSet

    private var hasToken: Bool {
        tokenSource != .notSet || tokenProfileCount > 0
    }

    private var ghCLIAvailable: Bool {
        ExecutableFinder.find("gh") != nil
    }

    private var mode: GitHubAuthMode {
        featureFlags.githubAuthMode
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "network")
                    .foregroundStyle(.secondary)
                    .frame(width: 24)

                SettingsSearchableText("Connection")
                    .font(AppTypography.font(.subheadline))

                Spacer()

                SettingsPicker("", selection: $featureFlags.githubAuthMode) {
                    ForEach(GitHubAuthMode.allCases) { option in
                        SettingsSearchableText(option.displayName).tag(option)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 200)
            }
            .padding(.leading, 28)

            SettingsSearchableText(mode.description)
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
                .padding(.leading, 52)

            // Status indicators: gh CLI install + session, and token availability
            HStack(spacing: 16) {
                GitHubStatusBadge(
                    isOK: ghCLIAvailable,
                    label: ghCLIAvailable ? "gh CLI installed" : "gh CLI not found"
                )

                if ghCLIAvailable {
                    GitHubStatusBadge(
                        isOK: ghAccount != nil,
                        label: ghSessionLabel
                    )
                }

                GitHubStatusBadge(
                    isOK: hasToken,
                    label: tokenLabel
                )

                Spacer()
            }
            .padding(.leading, 52)

            if let warning = warningText {
                SettingsSearchableText(warning)
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(Color.appWarning)
                    .padding(.leading, 52)
            }
        }
        .padding(.vertical, 4)
        .task { await checkGHSession() }
        .onAppear(perform: refreshTokenSource)
        .onReceive(NotificationCenter.default.publisher(for: .githubTokenDidChange)) { _ in
            refreshTokenSource()
        }
    }

    private var ghSessionLabel: String {
        if !ghStatusChecked { return "gh session: checking…" }
        if let account = ghAccount { return "gh session: \(account)" }
        return "gh session: not logged in"
    }

    private var tokenLabel: String {
        if tokenProfileCount > 0 { return "PAT profiles: \(tokenProfileCount)" }
        switch tokenSource {
        case .appSettings: return "Token: App Settings"
        case .environmentVariable: return "Token: environment"
        case .notSet: return "Token: not set"
        }
    }

    /// Mode-specific problem the user has to fix, if any
    private var warningText: String? {
        if !ghCLIAvailable {
            return "The gh CLI is required for every mode (REST mode falls back to it). Install with: brew install gh"
        }
        if mode == .ghCLI && ghStatusChecked && ghAccount == nil {
            return "No gh session found. Run `gh auth login` in Terminal, or switch to a token mode."
        }
        if mode.requiresToken && !hasToken {
            return "This mode needs a Personal Access Token. Add one here."
        }
        return nil
    }

    /// Run `gh auth status` off the main actor and extract the logged-in account
    private func checkGHSession() async {
        let account = await Task.detached(priority: .utility) {
            GitHubCLISessionProbe.loggedInAccount()
        }.value
        ghAccount = account
        ghStatusChecked = true
    }

    private func refreshTokenSource() {
        let store = CredentialStoreProvider.shared
        tokenSource = store.effectiveGithubTokenSource(for: ConfiguredGitHubInstance.default)
        tokenProfileCount = store.githubTokenProfiles(for: ConfiguredGitHubInstance.default).count
    }
}

/// Small check/cross badge used in the GitHub connection row
private struct GitHubStatusBadge: View {
    let isOK: Bool
    let label: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: isOK ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(isOK ? Color.appSuccess : Color.appWarning)
                .font(AppTypography.font(.caption))
            SettingsSearchableText(label)
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
    }
}

#Preview {
    GeneralSettingsPane()
}

import SwiftUI

/// Which GitHub credential this repository uses: a gh CLI account or a saved PAT profile.
///
/// gh holds several accounts per host but runs everything as the active one, so a repository the
/// other account owns answers "not found" until it names that account here.
struct RepositoryAccountPicker: View {
    @Binding var account: String?
    @Binding var tokenProfileID: UUID?
    var repoPath: String = ""

    @State private var accounts: [GitHubCLIAccount] = []
    @State private var tokenProfiles: [GitHubTokenProfile] = []
    @State private var isLoading = true
    @State private var featureFlags = FeatureFlags.shared
    @State private var accessResult: RepositoryAccessCheck.Result?
    @State private var isTestingAccess = false
    @State private var accessRequest = 0

    private static let defaultTag = "default"

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SettingsSearchableText("GitHub account or token")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)

            if isLoading {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    SettingsSearchableText("Reading the accounts gh knows about…")
                }
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
            } else if accounts.isEmpty && tokenProfiles.isEmpty && account == nil && tokenProfileID == nil {
                SettingsSearchableText("No saved PAT profiles or gh accounts. Add a PAT in General → Integrations or sign in with `gh auth login`.")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(Color.appWarning)
            } else {
                SettingsPicker("GitHub Authentication", selection: selection) {
                    SettingsSearchableText("App default").tag(Self.defaultTag)
                    if !accounts.isEmpty {
                        SettingsSection("gh CLI accounts") {
                            ForEach(accounts) { candidate in
                                SettingsSearchableText(candidate.login).tag("cli:\(candidate.login)")
                            }
                        }
                    }
                    if !tokenProfiles.isEmpty {
                        SettingsSection("Saved token profiles") {
                            ForEach(tokenProfiles) { profile in
                                SettingsSearchableText(profile.name).tag("token:\(profile.id.uuidString)")
                            }
                        }
                    }
                    if let tokenProfileID, !tokenProfiles.contains(where: { $0.id == tokenProfileID }) {
                        SettingsSearchableText("Missing token profile").tag("token:\(tokenProfileID.uuidString)")
                    }
                    if let account, !accounts.contains(where: { $0.login == account }) {
                        SettingsSearchableText("gh account: \(account) (unavailable)").tag("cli:\(account)")
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .accessibilityIdentifier("repository-github-account")

                SettingsSearchableText(authenticationDescription)
                    .font(AppTypography.font(.caption2))
                    .foregroundStyle(.tertiary)
            }
            if !repoPath.isEmpty {
                HStack(spacing: 8) {
                    SettingsButton("Test access") { accessRequest += 1 }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isLoading || isTestingAccess)
                        .accessibilityIdentifier("repository-test-access")
                    if isTestingAccess { ProgressView().controlSize(.small) }
                }
                if let accessResult {
                    SettingsLabel(accessResult.message, systemImage: accessResult.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(accessResult.succeeded ? Color.appSuccess : Color.appWarning)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("repository-test-access-result")
                }
            }
        }
        .task(id: "\(accessRequest):\(repoPath):\(account ?? "default"):\(tokenProfileID?.uuidString ?? "")") {
            accessResult = nil
            isTestingAccess = false
            guard accessRequest > 0 else { return }
            isTestingAccess = true
            let result = await RepositoryAccessCheck.run(repoPath: repoPath, account: account, profileID: tokenProfileID)
            guard !Task.isCancelled else { return }
            accessResult = result
            isTestingAccess = false
        }
        .onChange(of: repoPath) { _, _ in accessRequest = 0 }
        .onChange(of: account) { _, _ in accessRequest = 0 }
        .onChange(of: tokenProfileID) { _, _ in accessRequest = 0 }
        .task {
            let found = await GitHubCLIAccounts.available()
            accounts = found
            tokenProfiles = CredentialStoreProvider.shared.githubTokenProfiles(for: .default)
            isLoading = false
        }
    }

    private var selection: Binding<String> {
        Binding(
            get: {
                if let tokenProfileID { return "token:\(tokenProfileID.uuidString)" }
                if let account { return "cli:\(account)" }
                return Self.defaultTag
            },
            set: { value in
                if value == Self.defaultTag {
                    account = nil
                    tokenProfileID = nil
                } else if value.hasPrefix("token:"), let id = UUID(uuidString: String(value.dropFirst("token:".count))) {
                    account = nil
                    tokenProfileID = id
                } else if value.hasPrefix("cli:") {
                    account = String(value.dropFirst("cli:".count))
                    tokenProfileID = nil
                }
            }
        )
    }

    private var authenticationDescription: String {
        if let tokenProfileID {
            let name = tokenProfiles.first(where: { $0.id == tokenProfileID })?.name ?? "missing profile"
            return "Uses PAT profile ‘\(name)’ for this repository instead of the app default. This is an explicit per-repository fallback/override."
        }
        if let account { return "Runs this repository's gh CLI calls as \(account), regardless of which account is active globally." }
        switch featureFlags.githubAuthMode {
        case .ghCLI:
            return "Primary: the active gh CLI session. If it cannot access this repository, select a PAT profile here as an explicit per-repository fallback; it is not retried automatically."
        case .ghCLIWithToken:
            return "Uses the app-wide default PAT through gh CLI."
        case .restAPI:
            return "Uses the app-wide default PAT for REST API requests, with gh CLI as the request fallback."
        }
    }
}

/// Which Claude configuration this repository's reviews and investigations run under, so work and
/// personal reviews can be billed to different accounts.
struct RepositoryClaudeConfigPicker: View {
    @Binding var choice: ClaudeConfigSettings.Choice?
    @Binding var customPath: String

    /// The tag for "no choice": follow the app default in the Review pane.
    private static let appDefaultTag = "appDefault"

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SettingsSearchableText("Claude Configuration for Reviews")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)

            SettingsPicker("Claude Configuration for Reviews", selection: selection) {
                SettingsSearchableText("App default (\(ClaudeConfigSettings.choice.displayName))").tag(Self.appDefaultTag)
                ForEach(ClaudeConfigSettings.Choice.allCases) { candidate in
                    SettingsSearchableText(candidate.displayName).tag(candidate.rawValue)
                }
            }
            .labelsHidden()
            .accessibilityIdentifier("repository-claude-config")

            if choice == .custom {
                SettingsTextField("~/.claude-work", text: $customPath)
                    .textFieldStyle(.roundedBorder)
            }

            SettingsSearchableText("Reviews, investigations and the duplicate check of this repository all run under it.")
                .font(AppTypography.font(.caption2))
                .foregroundStyle(.tertiary)
        }
    }

    private var selection: Binding<String> {
        Binding(
            get: { choice?.rawValue ?? Self.appDefaultTag },
            set: { choice = ClaudeConfigSettings.Choice(rawValue: $0) }
        )
    }
}

/// Review provider override for one repository. Empty means follow the app-wide default.
struct RepositoryReviewProviderPicker: View {
    @Binding var provider: PRReviewProviderType?
    @Binding var customCommand: String
    @Binding var customArguments: String
    @Binding var claudeChoice: ClaudeConfigSettings.Choice?
    @Binding var claudePath: String
    @Binding var codexHomePath: String

    @State private var providerManager = PRReviewProviderManager.shared

    private static let appDefaultTag = "appDefault"
    private var effectiveType: PRReviewProviderType {
        provider ?? providerManager.selectedProviderType
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsSearchableText("Review Provider")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)

            SettingsPicker("Review Provider", selection: selection) {
                SettingsSearchableText("App default (\(providerManager.selectedProviderType.displayName))").tag(Self.appDefaultTag)
                ForEach(PRReviewProviderType.allCases) { candidate in
                    SettingsSearchableText(candidate.displayName).tag(candidate.rawValue)
                }
            }
            .labelsHidden()
            .accessibilityIdentifier("repository-review-provider")

            switch effectiveType {
            case .claudeCode:
                RepositoryClaudeConfigPicker(choice: $claudeChoice, customPath: $claudePath)
            case .codex:
                RepositoryCodexHomePicker(homePath: $codexHomePath)
            case .custom:
                if provider == .custom {
                    VStack(alignment: .leading, spacing: 6) {
                        SettingsTextField("Command", text: $customCommand, prompt: "e.g., my-review-tool")
                            .textFieldStyle(.roundedBorder)
                        SettingsTextField("Arguments", text: $customArguments, prompt: "--prompt {prompt}")
                            .textFieldStyle(.roundedBorder)
                        SettingsSearchableText("Use {url} for the PR URL and {prompt} for the review prompt.")
                            .font(AppTypography.font(.caption2))
                            .foregroundStyle(.tertiary)
                    }
                } else {
            SettingsSearchableText("Custom command and arguments are configured in Review settings.")
                        .font(AppTypography.font(.caption2))
                        .foregroundStyle(.tertiary)
                }
            }

            SettingsSearchableText(provider == nil
                 ? "Uses the provider and provider configuration selected in Review settings."
                 : "This repository overrides the app-wide review provider.")
                .font(AppTypography.font(.caption2))
                .foregroundStyle(.tertiary)
        }
    }

    private var selection: Binding<String> {
        Binding(
            get: { provider?.rawValue ?? Self.appDefaultTag },
            set: { provider = PRReviewProviderType(rawValue: $0) }
        )
    }
}

/// Codex's per-repository home/configuration folder. Empty follows the app default/`~/.codex`.
struct RepositoryCodexHomePicker: View {
    @Binding var homePath: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SettingsSearchableText("Codex Configuration Home")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
            SettingsTextField("~/.codex", text: $homePath)
                .textFieldStyle(.roundedBorder)
            SettingsSearchableText("Sets CODEX_HOME for reviews of this repository. Leave empty to use the app default.")
                .font(AppTypography.font(.caption2))
                .foregroundStyle(.tertiary)
        }
    }
}

/// How much reasoning this repository's reviews pay for, overriding the named configuration.
struct RepositoryVerificationPicker: View {
    let providerOverride: PRReviewProviderType?
    @Binding var overrides: [String: FindingVerificationOverride]
    @State private var providerManager = PRReviewProviderManager.shared

    private var provider: PRReviewProviderType { providerOverride ?? providerManager.selectedProviderType }
    private var globalSettings: FindingVerificationSettings { .load(for: provider) }
    private var capabilities: ReviewProviderCapabilities { PRReviewProviderRegistry.make(type: provider).capabilities }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsSearchableText("Finding Revalidation · \(provider.displayName)")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
            if capabilities.contains(.modelSelection) {
                SettingsPicker("Revalidation model", selection: binding(\.model)) {
                    SettingsSearchableText("Use global settings (\(ReviewModelSettings.label(for: globalSettings.model, provider: provider)))").tag(String?.none)
                    ForEach(ReviewModelSettings.choices(for: provider, including: overrides[provider.rawValue]?.model), id: \.id) { choice in
                        SettingsSearchableText(choice.label).tag(String?.some(choice.id))
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("repository-verification-model")
            }
            if capabilities.contains(.effortSelection) {
                SettingsEffortControl(title: "Revalidation effort", value: binding(\.effort),
                    inheritedLabel: "Use global", inheritedValue: globalSettings.effort,
                    identifier: "repository-verification-effort")
            }
            SettingsToggle("Use global automatic setting", isOn: Binding(
                get: { overrides[provider.rawValue]?.automaticallyRevalidate == nil },
                set: { inherit in automaticBinding.wrappedValue = inherit ? nil : globalSettings.automaticallyRevalidate }
            ))
            .toggleStyle(.switch)
            .accessibilityIdentifier("repository-verification-automatic-inherit")
            SettingsToggle("Automatically revalidate Medium and High confidence findings", isOn: Binding(
                get: { automaticBinding.wrappedValue ?? globalSettings.automaticallyRevalidate },
                set: { automaticBinding.wrappedValue = $0 }
            ))
            .toggleStyle(.switch)
            .disabled(automaticBinding.wrappedValue == nil)
            .accessibilityIdentifier("repository-verification-automatic")
            SettingsSearchableText("Effective: \(automaticBinding.wrappedValue ?? globalSettings.automaticallyRevalidate ? "On" : "Off") · \(automaticBinding.wrappedValue == nil ? "global" : "repository") · \(provider.displayName)")
                .font(AppTypography.font(.caption)).foregroundStyle(.secondary)
                .accessibilityIdentifier("repository-verification-effective")
            SettingsSearchableText(capabilities.contains(.modelSelection) || capabilities.contains(.effortSelection)
                 ? "Each choice inherits independently from this provider’s global defaults in Review → Revalidation. Automatic checks cover Medium and High confidence findings and never post comments."
                 : "This provider manages its own model and reasoning effort.")
                .font(AppTypography.font(.caption2))
                .foregroundStyle(.secondary)
        }
    }

    private func binding(_ keyPath: WritableKeyPath<FindingVerificationOverride, String?>) -> Binding<String?> {
        Binding(get: { overrides[provider.rawValue]?[keyPath: keyPath] }, set: { value in
            var setting = overrides[provider.rawValue] ?? FindingVerificationOverride()
            setting[keyPath: keyPath] = value
            overrides[provider.rawValue] = setting.model == nil && setting.effort == nil && setting.automaticallyRevalidate == nil ? nil : setting
        })
    }

    private var automaticBinding: Binding<Bool?> {
        Binding(get: { overrides[provider.rawValue]?.automaticallyRevalidate }, set: { value in
            var setting = overrides[provider.rawValue] ?? FindingVerificationOverride()
            setting.automaticallyRevalidate = value
            overrides[provider.rawValue] = setting.model == nil && setting.effort == nil && setting.automaticallyRevalidate == nil ? nil : setting
        })
    }
}

struct RepositoryEffortPicker: View {
    @Binding var effort: String?

    var inheritedEffort: String? = nil
    var presetName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SettingsEffortControl(title: "Review effort", value: $effort,
                inheritedLabel: "Use configuration", inheritedValue: inheritedEffort,
                identifier: "repository-review-effort")
            if let note = RepositoryEffortNote.text(repositoryEffort: effort, presetEffort: inheritedEffort, presetName: presetName) {
                SettingsSearchableText(note)
                    .font(AppTypography.font(.caption2))
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

/// The preset this repository's reviews use unless one is chosen when a review is started.
struct RepositoryPresetPicker: View {
    @Binding var presetId: UUID?

    @State private var presetStore = ReviewPresetStore.shared

    /// The tag for "no choice": follow the preset selected in Settings.
    private static let appDefaultTag = "appDefault"

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SettingsSearchableText("Review Preset")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)

            SettingsPicker("Review Preset", selection: selection) {
                SettingsSearchableText("App default (\(presetStore.selectedPreset.name))").tag(Self.appDefaultTag)
                ForEach(presetStore.presets) { preset in
                    SettingsSearchableText(preset.name).tag(preset.id.uuidString)
                }
            }
            .labelsHidden()
            .accessibilityIdentifier("repository-review-preset")

            SettingsSearchableText("Decides the focus areas, strategy, effort and models this repository's reviews use.")
                .font(AppTypography.font(.caption2))
                .foregroundStyle(.tertiary)
        }
    }

    private var selection: Binding<String> {
        Binding(
            get: { presetId?.uuidString ?? Self.appDefaultTag },
            set: { presetId = $0 == Self.appDefaultTag ? nil : UUID(uuidString: $0) }
        )
    }
}

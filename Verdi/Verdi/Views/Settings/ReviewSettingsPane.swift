import AppKit
import SwiftUI

enum ReviewSettingsPage: String, CaseIterable, Identifiable, Sendable {
    case provider, review, revalidation, advanced
    var id: String { rawValue }
    var title: String {
        switch self {
        case .provider: "Provider"
        case .review: "Review"
        case .revalidation: "Revalidation"
        case .advanced: "Advanced"
        }
    }

    static func matching(search: String) -> Self {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return .review }
        if ["revalidat", "verif", "automatic", "finding checks"].contains(where: { query.contains($0) }) { return .revalidation }
        if ["worktree", "instruction", "guidance"].contains(where: { query.contains($0) }) { return .advanced }
        if ["provider", "account", "claude", "codex", "command"].contains(where: { query.contains($0) }) { return .provider }
        return .review
    }
}

/// Settings → Review: everything that shapes a review, from the provider to the models each agent uses
struct ReviewSettingsPane: View {
    @State private var prReviewProviderManager = PRReviewProviderManager.shared
    @Binding var page: ReviewSettingsPage
    @State private var verificationProvider = PRReviewProviderManager.shared.selectedProviderType
    @State private var batchReviewConcurrency: Int = BatchReviewSettings.concurrency
    @State private var warnNotReady: Bool = PRReadinessSettings.warnBeforeManualReview
    @AppStorage("review.post.confirmBeforePosting") private var confirmBeforePosting = true
    @AppStorage(CLIPostingSettings.allowPostingKey) private var allowCommandLinePosting = false

    init(page: Binding<ReviewSettingsPage> = .constant(.review)) { _page = page }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsPicker("Review settings page", selection: $page) {
                ForEach(ReviewSettingsPage.allCases) { page in
                    SettingsSearchableText(page.title).tag(page)
                        .accessibilityIdentifier("review-settings-page-\(page.rawValue)")
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 20).padding(.top, 12)
            SettingsSearchableText("Changes apply automatically · Active review provider: \(prReviewProviderManager.selectedProviderType.displayName)")
                .font(AppTypography.font(.caption)).foregroundStyle(.secondary)
                .padding(.horizontal, 20).padding(.vertical, 8)
            Form {
                switch page {
                case .provider: providerSettings
                case .review: reviewSettings
                case .revalidation: revalidationSettings
                case .advanced:
                    ReviewWorktreeSettingsSection()
                        .id("review.worktrees")
                        .settingsSearchSection("review.worktrees")
                    ReviewAgentContextSection()
                        .id("review.context")
                        .settingsSearchSection("review.context")
                }
            }
            .formStyle(.grouped)
        }
        .onChange(of: prReviewProviderManager.selectedProviderType) { _, provider in
            verificationProvider = provider
        }
    }

    private var providerSettings: some View {
        // MARK: - PR Review Provider

        Section {
            VStack(alignment: .leading, spacing: 12) {
                SettingsPicker("Provider", selection: $prReviewProviderManager.selectedProviderType) {
                    ForEach(PRReviewProviderType.allCases) { providerType in
                        SettingsLabel(providerType.displayName, systemImage: providerType.icon)
                            .tag(providerType)
                    }
                }
                .pickerStyle(.menu)

                // Provider availability status
                HStack {
                    Image(systemName: prReviewProviderManager.isCurrentProviderAvailable ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(prReviewProviderManager.isCurrentProviderAvailable ? Color.appSuccess : Color.appWarning)
                    SettingsSearchableText("\(prReviewProviderManager.currentProvider.name):")
                    SettingsSearchableText(prReviewProviderManager.isCurrentProviderAvailable ? "Available" : "Not Found")
                        .foregroundStyle(prReviewProviderManager.isCurrentProviderAvailable ? Color.appSuccess : .secondary)
                }
                .font(AppTypography.font(.caption))

                if prReviewProviderManager.selectedProviderType == .claudeCode {
                    Divider()
                    ClaudeConfigPicker()
                }

                if prReviewProviderManager.selectedProviderType == .codex {
                    Divider()
                    CodexConfigPicker()
                }

                // Custom provider fields (only shown when Custom is selected)
                if prReviewProviderManager.selectedProviderType == .custom {
                    Divider()

                    HStack {
                        SettingsSearchableText("Command")
                            .frame(width: 80, alignment: .trailing)
                        SettingsTextField("e.g., my-review-tool", text: $prReviewProviderManager.customCommand)
                            .textFieldStyle(.roundedBorder)
                    }

                    HStack {
                        SettingsSearchableText("Arguments")
                            .frame(width: 80, alignment: .trailing)
                        SettingsTextField("--prompt {prompt}", text: $prReviewProviderManager.customArguments)
                            .textFieldStyle(.roundedBorder)
                    }

                    SettingsSearchableText("Use {url} for PR URL and {prompt} for review prompt placeholders")
                        .font(AppTypography.font(.caption2))
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            SettingsLabel("PR Review Provider", systemImage: "brain.head.profile")
        } footer: {
            SettingsSearchableText("Choose which AI tool performs PR reviews. Claude Code and Codex require their CLIs to be installed.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
        .id("review.provider")
        .settingsSearchSection("review.provider")


    }

    private var reviewSettings: some View {
        Group {
            // MARK: - Review Preset

            ReviewPresetSettingsSection()
                .id("review.configuration")
                .settingsSearchSection("review.configuration")

            // MARK: - Severity Labels

            DefaultSeveritySchemeSection()
                .id("review.severity")
                .settingsSearchSection("review.severity")

            // MARK: - Before a Review

            Section {
                Toggle(isOn: $warnNotReady) {
                    VStack(alignment: .leading, spacing: 2) {
                        SettingsSearchableText("Warn before reviewing a PR that is not ready")
                        SettingsSearchableText("Failing or running checks, merge conflicts, changes requested, unresolved review threads or a draft. Your own open findings do not count.")
                            .font(AppTypography.font(.caption))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                .onChange(of: warnNotReady) { _, newValue in
                    PRReadinessSettings.warnBeforeManualReview = newValue
                }
            } header: {
                SettingsLabel("Before a Review", systemImage: "checkmark.shield")
            } footer: {
                SettingsSearchableText("The dialog lists what is unfinished and can copy a note to the author. The watcher has its own switch in Settings → Watch. A batch never stops to ask: it marks the PR Skipped with the reason and moves on.")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            }
            .id("review.readiness")
            .settingsSearchSection("review.readiness")

            // MARK: - PR Batch Review

            Section {
                SettingsToggle("Show a confirmation dialog before posting selected findings", isOn: $confirmBeforePosting)
                    .toggleStyle(.switch)
                SettingsSearchableText("The dialog lets you choose a verdict and read, edit or omit the written summary. When off, selected findings post immediately as Comment without the summary.")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                SettingsToggle("Allow the verdi command line tool to post", isOn: $allowCommandLinePosting)
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("cli-allow-posting")
                SettingsSearchableText(
                    "Lets verdi post, verdi approve and verdi comment write to GitHub. "
                        + "Each still sends nothing without --confirm. "
                        + "Any program running as your macOS user can use the tool, including agents.")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            } header: {
                SettingsLabel("Posting Findings", systemImage: "paperplane")
            }
            .id("review.posting")
            .settingsSearchSection("review.posting")

            Section {
                VStack(alignment: .leading, spacing: 12) {
                    SettingsIntegerSlider("Concurrent reviews", value: $batchReviewConcurrency,
                        range: Constants.minBatchReviewConcurrency...Constants.maxBatchReviewConcurrency,
                        identifier: "review-concurrency")
                        .onChange(of: batchReviewConcurrency) { _, value in BatchReviewSettings.concurrency = value }

                    HStack(spacing: 8) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.secondary)
                        SettingsSearchableText("This is the overall limit. Set a lower per-project limit in Settings → Repositories.")
                            .font(AppTypography.font(.caption))
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                SettingsLabel("PR Batch Review", systemImage: "square.stack.3d.up")
            } footer: {
                SettingsSearchableText("Control how many PR reviews run simultaneously when using batch review.")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            }
            .id("review.batch")
            .settingsSearchSection("review.batch")


        }
    }

    private var revalidationSettings: some View {
        Group {
                Section {
                    SettingsPicker("Defaults for provider", selection: $verificationProvider) {
                        ForEach(PRReviewProviderType.allCases) { provider in
                            SettingsSearchableText(provider.displayName).tag(provider)
                        }
                    }
                    .accessibilityIdentifier("verification-settings-provider")
                    SettingsSearchableText("Editing these defaults does not change the active review provider. Repositories inherit defaults for their own provider.")
                        .font(AppTypography.font(.caption)).foregroundStyle(.secondary)
                }
                .settingsSearchSection("review.revalidation")
                Group {
                    FindingVerificationSettingsSection(provider: verificationProvider)
                        .id(verificationProvider)
                }
                .id("review.revalidation")
                .settingsSearchSection("review.revalidation")

        }
    }
}

#Preview {
    ReviewSettingsPane()
}

/// A new identity on provider changes reloads that provider's saved choices without cross-writing.
struct FindingVerificationSettingsSection: View {
    let provider: PRReviewProviderType
    private let defaults: UserDefaults
    @State private var settings: FindingVerificationSettings

    init(provider: PRReviewProviderType, defaults: UserDefaults = .standard) {
        self.provider = provider
        self.defaults = defaults
        _settings = State(initialValue: FindingVerificationSettings.load(for: provider, defaults: defaults))
    }

    private var capabilities: ReviewProviderCapabilities {
        PRReviewProviderRegistry.make(type: provider).capabilities
    }

    var body: some View {
        Section {
            if capabilities.contains(.modelSelection) {
                ModelPickerRow(title: "Model", selection: modelBinding, provider: provider)
                    .accessibilityIdentifier("verification-model-picker")
            }
            if capabilities.contains(.effortSelection) {
                SettingsEffortControl(title: "Reasoning effort",
                    value: Binding(get: { settings.effort }, set: { value in
                        guard let value else { return }
                        settings.effort = value
                        settings.save(.effort, for: provider, defaults: defaults)
                    }), identifier: "verification-effort-picker")
            }
            SettingsToggle("Automatically revalidate Medium and High confidence findings after each review",
                   isOn: automaticBinding)
                .toggleStyle(.switch)
                .accessibilityIdentifier("verification-auto-revalidate")
            if !capabilities.contains(.modelSelection) && !capabilities.contains(.effortSelection) {
                SettingsSearchableText("This provider manages its own model and reasoning effort.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            SettingsLabel("Finding Revalidation", systemImage: "checkmark.magnifyingglass")
        } footer: {
            SettingsSearchableText("Saved separately for this provider; repositories can override each choice. Automatic revalidation starts one shared check after a review is saved and never posts comments. Manual and resumed checks use the same model and effort choices.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
    }

    private var modelBinding: Binding<String> {
        Binding(get: { settings.model }, set: { value in
            settings.model = value
            settings.save(.model, for: provider, defaults: defaults)
        })
    }

    private var automaticBinding: Binding<Bool> {
        Binding(get: { settings.automaticallyRevalidate }, set: { value in
            settings.automaticallyRevalidate = value
            settings.save(.automaticallyRevalidate, for: provider, defaults: defaults)
        })
    }
}

// MARK: - Claude configuration

/// Which Claude Code configuration folder, and so which account, the app's Claude processes use
private struct ClaudeConfigPicker: View {
    @State private var choice = ClaudeConfigSettings.choice
    @State private var customPath = ClaudeConfigSettings.customPath
    @State private var authStatus: ClaudeConfigSettings.AuthStatus?
    @State private var authRefresh = 0

    private var account: ClaudeConfigSettings.Account? { ClaudeConfigSettings.account(for: choice, customPath: customPath) }
    private var exists: Bool { ClaudeConfigSettings.directoryExists(for: choice, customPath: customPath) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsPicker("Claude configuration", selection: $choice) {
                ForEach(ClaudeConfigSettings.Choice.allCases) { SettingsSearchableText($0.displayName).tag($0) }
            }
            .pickerStyle(.menu)
            .onChange(of: choice) { _, value in ClaudeConfigSettings.choice = value }
            .help("Reviews, the duplicate check and investigations all run with this configuration's account and settings. Default clears any CLAUDE_CONFIG_DIR inherited from the shell, so the choice here always wins.")

            if choice == .custom {
                HStack {
                    SettingsTextField("~/.claude-work", text: $customPath)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { ClaudeConfigSettings.customPath = customPath }
                    SettingsButton("Choose…") { chooseFolder() }
                }
            }

            HStack(spacing: 6) {
                Image(systemName: authStatus?.loggedIn == true ? "checkmark.circle.fill" : "info.circle")
                    .foregroundStyle(authStatus?.loggedIn == true ? Color.appSuccess : Color.secondary)
                SettingsSearchableText(statusText)
                SettingsButton("Check authentication") { authRefresh += 1 }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .font(AppTypography.font(.caption))
            .foregroundStyle(.secondary)
        }
        .task(id: "\(choice.rawValue):\(customPath):\(authRefresh)") {
            // Typing restarts this task; save and check only once the path has settled
            if customPath != ClaudeConfigSettings.customPath {
                try? await Task.sleep(for: SettingsTypingDebounce.interval)
                guard !Task.isCancelled else { return }
                ClaudeConfigSettings.customPath = customPath
            }
            authStatus = nil
            let result = await ClaudeConfigSettings.authStatus()
            guard !Task.isCancelled else { return }
            authStatus = result
        }
        .onDisappear {
            if customPath != ClaudeConfigSettings.customPath { ClaudeConfigSettings.customPath = customPath }
        }
    }

    private var statusText: String {
        authStatus?.description ?? "Checking Claude authentication…"
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        panel.prompt = "Use"
        panel.message = "Choose a Claude Code configuration folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        customPath = url.path.hasPrefix(home) ? "~" + url.path.dropFirst(home.count) : url.path
        ClaudeConfigSettings.customPath = customPath
    }
}

// MARK: - Codex configuration

private struct CodexConfigPicker: View {
    @State private var homePath = CodexConfigSettings.homePath
    @State private var authentication: ProviderAuthenticationStatus?
    @State private var refresh = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SettingsSearchableText("Codex configuration home")
                    .font(AppTypography.font(.callout))
                Spacer()
                SettingsSearchableText(homePath.isEmpty ? "Default (~/.codex)" : homePath)
                    .foregroundStyle(.secondary)
            }
            SettingsTextField("~/.codex", text: $homePath)
                .textFieldStyle(.roundedBorder)
                .onSubmit { CodexConfigSettings.homePath = homePath }
            SettingsSearchableText("Leave empty to use Codex's default ~/.codex. Set a folder when reviews should use a different Codex login/configuration.")
                .font(AppTypography.font(.caption2))
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Image(systemName: authentication?.loggedIn == true ? "checkmark.circle.fill" : "info.circle")
                    .foregroundStyle(authentication?.loggedIn == true ? Color.appSuccess : Color.secondary)
                SettingsSearchableText(authentication?.description ?? "Checking Codex authentication…")
                SettingsButton("Check authentication") { refresh += 1 }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .font(AppTypography.font(.caption))
        }
        .task(id: "\(homePath):\(refresh)") {
            // Typing restarts this task; save and check only once the path has settled
            if homePath != CodexConfigSettings.homePath {
                try? await Task.sleep(for: SettingsTypingDebounce.interval)
                guard !Task.isCancelled else { return }
                CodexConfigSettings.homePath = homePath
            }
            authentication = nil
            let result = await CodexConfigSettings.authStatus()
            guard !Task.isCancelled else { return }
            authentication = result
        }
        .onDisappear {
            if homePath != CodexConfigSettings.homePath { CodexConfigSettings.homePath = homePath }
        }
    }
}

/// How long a typed configuration path must stay unchanged before it is saved and checked
private enum SettingsTypingDebounce {
    static let interval = Duration.milliseconds(500)
}

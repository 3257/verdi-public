import SwiftUI
import AppKit

/// Settings pane for managing configured GitHub repositories
struct RepositoriesSettingsTab: View {
    @Bindable var configStore: ConfigurationStore

    @State private var isAddingNew = false
    @State private var editingRepositoryId: UUID?
    @State private var showDiscovery = false
    /// Deleting drops the repository's account, guidance and overrides, so it is confirmed first
    @State private var repositoryPendingDeletion: ConfiguredRepository?

    private var editingRepository: ConfiguredRepository? {
        configStore.repositories.first { $0.id == editingRepositoryId }
    }

    var body: some View {
        Group {
            if isAddingNew || editingRepository != nil {
                RepositoryEditorForm(configStore: configStore, repository: editingRepository,
                                     onSave: finishEditing, onCancel: finishEditing)
                    .id(editingRepositoryId?.uuidString ?? "new")
            } else {
                VStack(spacing: 0) {
                    HStack {
                        SettingsSearchableText("Repositories").font(AppTypography.font(.headline))
                        Spacer()
                        SettingsButton("From my teams…", systemImage: "person.3") { showDiscovery = true }
                            .buttonStyle(.bordered)
                        SettingsButton("Add Repository", systemImage: "plus") { isAddingNew = true }
                            .buttonStyle(.bordered)
                    }
                    .padding()
                    Divider()
                    if configStore.readFailed {
                        UnreadableStoreNotice(what: "Saved repositories",
                                              onRetry: { configStore.retryUnreadableFile() },
                                              onStartNew: { configStore.saveDespiteUnreadableFile() })
                            .padding(8)
                    }
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            if configStore.repositories.isEmpty {
                                SettingsUnavailableView("No Repositories", systemImage: "folder.badge.plus",
                                    description: "Add repositories to query GitHub PRs")
                                    .frame(maxWidth: .infinity, minHeight: 200)
                            }
                            ForEach(configStore.repositories) { repo in
                                RepositoryRow(repository: repo, onEdit: { editingRepositoryId = repo.id },
                                    onToggle: { enabled in
                                        var updated = repo
                                        updated.isEnabled = enabled
                                        configStore.updateRepository(updated)
                                    }, onDelete: { repositoryPendingDeletion = repo })
                                Divider().padding(.horizontal)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
                .id("repositories.list")
            }
        }
        .settingsSearchSection("repositories.list")
        .settingsSearchContent(configStore.repositories.flatMap { [$0.displayName, $0.repoPath] },
                               anchor: "repositories.list")
        .sheet(isPresented: $showDiscovery) {
            RepositoryDiscoverySheet(configStore: configStore)
        }
        .confirmationDialog(
            "Delete \(repositoryPendingDeletion?.displayName ?? "")?",
            isPresented: Binding(
                get: { repositoryPendingDeletion != nil },
                set: { if !$0 { repositoryPendingDeletion = nil } }
            )
        ) {
            if let repositoryPendingDeletion {
                SettingsButton("Delete \(repositoryPendingDeletion.displayName)", role: .destructive) {
                    configStore.deleteRepository(id: repositoryPendingDeletion.id)
                    self.repositoryPendingDeletion = nil
                }
                .accessibilityIdentifier("repository-delete-confirm")
            }
        } message: {
            let name = repositoryPendingDeletion?.repoPath ?? "the repository"
            SettingsSearchableText("This removes \(name) and its settings: GitHub account choice, "
                + "review guidance and overrides. Local clones and saved reviews are kept.")
        }
    }

    private func finishEditing() {
        isAddingNew = false
        editingRepositoryId = nil
    }
}

// MARK: - Repository Row

private struct RepositoryRow: View {
    let repository: ConfiguredRepository
    let onEdit: () -> Void
    let onToggle: (Bool) -> Void
    let onDelete: () -> Void
    @State private var tokenProfiles: [GitHubTokenProfile] = []
    @State private var cloneInspection = LocalCloneInspection()
    @State private var cloneLookupFinished = false
    @State private var featureFlags = FeatureFlags.shared

    var body: some View {
        HStack(spacing: 12) {
            // Enable/Disable toggle
            SettingsToggle("", isOn: Binding(
                get: { repository.isEnabled },
                set: { onToggle($0) }
            ))
            .toggleStyle(.switch)
            .labelsHidden()

            // Service type icon
            Image(systemName: repository.serviceType.iconName)
                .foregroundStyle(serviceColor)
                .frame(width: 20)

            // Repository info
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    SettingsSearchableText(repository.displayName)
                        .font(AppTypography.font(.body))
                        .foregroundStyle(repository.isEnabled ? .primary : .secondary)
                    SettingsSearchableText(repository.serviceType.displayName)
                        .font(AppTypography.font(.caption2))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(serviceColor.opacity(0.15))
                        .foregroundStyle(serviceColor)
                        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.compact, style: .continuous))
                }
                HStack(spacing: 6) {
                    SettingsSearchableText(repository.repoPath)
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                    SettingsLabel(authenticationLabel, systemImage: authenticationIcon)
                        .font(AppTypography.font(.caption2))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.appControlBackground)
                        .foregroundStyle(.secondary)
                        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.compact, style: .continuous))
                        .help(authenticationDescription)
                    if let clone = cloneInspection.resolved {
                        SettingsLabel("local clone", systemImage: "internaldrive")
                            .font(AppTypography.font(.caption2))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.appSuccess.opacity(0.15))
                            .foregroundStyle(Color.appSuccess)
                            .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.compact, style: .continuous))
                            .help("\(clone.path.path) (\(clone.sourceDescription))")
                    } else if cloneLookupFinished, let path = repository.localPath, !path.isEmpty {
                        SettingsLabel("clone unusable", systemImage: "exclamationmark.triangle")
                            .font(AppTypography.font(.caption2))
                            .foregroundStyle(Color.appWarning)
                            .help("\(path): \(cloneInspection.status?.problem ?? "")")
                    }
                }
            }

            Spacer()

            // Tags
            if !repository.tags.isEmpty {
                HStack(spacing: 4) {
                    ForEach(repository.tags, id: \.self) { tag in
                        SettingsSearchableText(tag)
                            .font(AppTypography.font(.caption2))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.appPrimary.opacity(0.1))
                            .foregroundStyle(Color.appPrimary)
                            .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.compact, style: .continuous))
                    }
                }
            }

            // Edit button. Icon-only, so it carries its own name for assistive technology.
            Button(action: onEdit) {
                Image(systemName: "pencil")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Edit repository: \(repository.displayName)")
            .accessibilityIdentifier("repository-edit-\(repository.id.uuidString)")

            // Delete button
            Button(action: onDelete) {
                Image(systemName: "trash")
                    .foregroundStyle(Color.appError)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Delete repository: \(repository.displayName)")
            .accessibilityIdentifier("repository-delete-\(repository.id.uuidString)")
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .task {
            tokenProfiles = CredentialStoreProvider.shared.githubTokenProfiles(for: .default)
        }
        .task(id: SettingsCloneLookup.Request(repoPath: repository.repoPath, localPath: repository.localPath, roots: LocalCloneSettings.searchRoots)) {
            cloneLookupFinished = false
            cloneInspection = LocalCloneInspection()
            let result = await SettingsCloneLookup.inspect(.init(repoPath: repository.repoPath,
                localPath: repository.localPath, roots: LocalCloneSettings.searchRoots))
            guard !Task.isCancelled else { return }
            cloneInspection = result
            cloneLookupFinished = true
        }
    }

    private var serviceColor: Color {
        switch repository.serviceType {
        case .github: return Color.appRepository
        }
    }

    private var authenticationLabel: String {
        if let profileID = repository.githubTokenProfileID {
            return tokenProfiles.first(where: { $0.id == profileID }).map { "PAT · \($0.name)" } ?? "PAT · missing profile"
        }
        if let account = repository.githubAccount { return "gh CLI · \(account)" }
        return featureFlags.githubAuthMode == .ghCLI ? "App default · gh CLI" : "App default · PAT"
    }

    private var authenticationIcon: String {
        repository.githubTokenProfileID == nil && repository.githubAccount == nil && featureFlags.githubAuthMode == .ghCLI
            ? "terminal"
            : "key"
    }

    private var authenticationDescription: String {
        if repository.githubTokenProfileID != nil {
            return "This repository is configured to use a saved personal access token profile."
        }
        if let account = repository.githubAccount {
            return "This repository's GitHub CLI calls are pinned to the \(account) account."
        }
        return "This repository follows the app-wide GitHub connection mode: \(featureFlags.githubAuthMode.displayName)."
    }
}

// MARK: - Repository Editor

private enum RepositorySettingsPage: String, CaseIterable, Identifiable {
    case repository, review, revalidation, guidance
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

private struct RepositoryEditorForm: View {
    @Bindable var configStore: ConfigurationStore
    let repository: ConfiguredRepository?
    let onSave: () -> Void
    let onCancel: () -> Void

    @State private var page: RepositorySettingsPage = .repository
    @State private var cloneInspection = LocalCloneInspection()
    @State private var isCheckingClone = false
    @State private var providerManager = PRReviewProviderManager.shared
    @State private var displayName = ""
    @State private var owner = ""
    @State private var repoName = ""
    @State private var tagsText = ""
    @State private var isEnabled = true
    @State private var serviceType: GitServiceType = .github
    @State private var instanceURL = ""
    @State private var localPath = ""
    @State private var previousNamesText = ""
    @State private var severityScheme: SeverityScheme?
    @State private var guidance = RepositoryReviewGuidance()
    @State private var guidanceFilesText = ""
    @State private var riskPathsText = ""
    @State private var githubAccount: String?
    @State private var githubTokenProfileID: UUID?
    @State private var reviewProvider: PRReviewProviderType?
    @State private var reviewProviderCommand = ""
    @State private var reviewProviderArguments = ""
    @State private var claudeConfig: ClaudeConfigSettings.Choice?
    @State private var claudeConfigPath = ""
    @State private var codexHomePath = ""
    @State private var reviewEffort: String?
    @State private var verificationOverrides: [String: FindingVerificationOverride] = [:]
    @State private var defaultPresetId: UUID?
    @State private var batchReviewConcurrencyOverride: Int?

    private var isEditing: Bool { repository != nil }
    private var provider: PRReviewProviderType { reviewProvider ?? providerManager.selectedProviderType }
    private var automaticRevalidation: Bool {
        verificationOverrides[provider.rawValue]?.automaticallyRevalidate
            ?? FindingVerificationSettings.load(for: provider).automaticallyRevalidate
    }
    private var effectivePreset: ReviewPreset {
        let store = ReviewPresetStore.shared
        return store.presets.first { $0.id == defaultPresetId } ?? store.selectedPreset
    }

    /// From the choices in this editor, saved or not, so the line answers "what if I pick this"
    private var willRun: ReviewRunSummary {
        let store = ReviewPresetStore.shared
        return ReviewRunSummary.make(
            preset: store.presets.first { $0.id == defaultPresetId } ?? store.selectedPreset,
            provider: provider,
            providerName: provider.displayName,
            capabilities: PRReviewProviderRegistry.make(type: provider).capabilities,
            repositoryEffort: reviewEffort,
            hasRiskPaths: !RepositoryReviewGuidance.parseFiles(riskPathsText).isEmpty
        )
    }

    /// The guidance as saved: files parsed from the text field, nil when nothing is set
    private var finishedGuidance: RepositoryReviewGuidance? {
        var value = guidance
        value.files = RepositoryReviewGuidance.parseFiles(guidanceFilesText)
        let riskPaths = RepositoryReviewGuidance.parseFiles(riskPathsText)
        value.riskPaths = riskPaths.isEmpty ? nil : riskPaths
        return value.isEmpty ? nil : value
    }

    /// A pasted "acme " would otherwise save as a different repository and slip past the duplicate check
    private var trimmedOwner: String { owner.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedRepoName: String { repoName.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var previousNames: (paths: [String], rejected: [String]) {
        ConfiguredRepository.parsePreviousRepoPaths(previousNamesText, excluding: "\(trimmedOwner)/\(trimmedRepoName)")
    }

    private var cloneRequest: SettingsCloneLookup.Request? {
        guard page == .repository, !trimmedOwner.isEmpty, !trimmedRepoName.isEmpty else { return nil }
        return .init(repoPath: "\(trimmedOwner)/\(trimmedRepoName)", localPath: localPath,
                     roots: LocalCloneSettings.searchRoots)
    }
    private var discoveredClone: DiscoveredClone? { cloneInspection.discovered }
    private var duplicateRepository: ConfiguredRepository? {
        ConfigurationStore.duplicate(of: "\(trimmedOwner)/\(trimmedRepoName)", excluding: repository?.id,
                                     in: configStore.repositories)
    }
    private var canSave: Bool {
        !displayName.isEmpty && !trimmedOwner.isEmpty && !trimmedRepoName.isEmpty && duplicateRepository == nil
    }

    private var ownerLabel: String {
        switch serviceType {
        case .github: return "Owner"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack {
                SettingsSearchableText(isEditing ? "Edit \(repository?.displayName ?? "Repository")" : "Add Repository")
                    .font(AppTypography.font(.headline))
                    .lineLimit(1)
                Spacer()
                SettingsButton("Cancel") { onCancel() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("repository-editor-cancel")
                SettingsButton(isEditing ? "Save" : "Add") { save() }
                    .buttonStyle(.consistentPrimary)
                    .disabled(!canSave)
                    .accessibilityIdentifier("repository-editor-save")
            }

            if let duplicateRepository {
                Label("\(duplicateRepository.repoPath) is already configured as "
                      + "\(duplicateRepository.displayName). Edit that entry instead.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(Color.appWarning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("repository-editor-duplicate")
            }

            Divider()

            SettingsSearchableText("\(provider.displayName) (\(reviewProvider == nil ? "app default" : "repository")) · Automatic revalidation \(automaticRevalidation ? "On" : "Off") (\(verificationOverrides[provider.rawValue]?.automaticallyRevalidate == nil ? "global" : "repository"))")
                .font(AppTypography.font(.caption)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("repository-editor-summary")
            SettingsPicker("Repository settings page", selection: $page) {
                ForEach(RepositorySettingsPage.allCases) { page in
                    SettingsSearchableText(page.title).tag(page)
                        .accessibilityIdentifier("repository-settings-page-\(page.rawValue)")
                }
            }
            .pickerStyle(.segmented)
            SettingsSearchableText("Changes apply when you save.")
                .font(AppTypography.font(.caption)).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch page {
                    case .repository: repositoryFields
                    case .review: reviewFields
                    case .revalidation:
                        RepositoryVerificationPicker(providerOverride: reviewProvider, overrides: $verificationOverrides)
                    case .guidance:
                        ReviewGuidanceEditor(guidance: $guidance, filesText: $guidanceFilesText, riskPathsText: $riskPathsText,
                                             severityScheme: severityScheme ?? SeveritySchemeSettings.appDefault)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
            }
            .id(page)
        }
        .padding()
        .background(Color.appControlBackground)
        .clipShape(.rect(cornerRadius: AppCornerRadius.control, style: .continuous))
        .padding(.horizontal)
        .padding(.vertical, 8)
        .task(id: cloneRequest) {
            guard let request = cloneRequest else {
                cloneInspection = LocalCloneInspection()
                isCheckingClone = false
                return
            }
            cloneInspection = LocalCloneInspection()
            isCheckingClone = true
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            let result = await SettingsCloneLookup.inspect(request)
            guard !Task.isCancelled else { return }
            cloneInspection = result
            isCheckingClone = false
        }
        .onAppear {
            if let repo = repository {
                displayName = repo.displayName
                owner = repo.owner
                repoName = repo.repoName
                tagsText = repo.tags.joined(separator: ", ")
                isEnabled = repo.isEnabled
                serviceType = repo.serviceType
                instanceURL = repo.instanceURL ?? ""
                localPath = repo.localPath ?? ""
                previousNamesText = repo.previousRepoPaths.joined(separator: "\n")
                severityScheme = repo.severityScheme
                guidance = repo.reviewGuidance ?? RepositoryReviewGuidance()
                guidanceFilesText = guidance.files.joined(separator: "\n")
                riskPathsText = (guidance.riskPaths ?? []).joined(separator: "\n")
                githubAccount = repo.githubAccount
                githubTokenProfileID = repo.githubTokenProfileID
                reviewProvider = repo.reviewProvider
                reviewProviderCommand = repo.reviewProviderCommand ?? ""
                reviewProviderArguments = repo.reviewProviderArguments ?? ""
                claudeConfig = repo.claudeConfig
                claudeConfigPath = repo.claudeConfigPath ?? ""
                codexHomePath = repo.codexHomePath ?? ""
                reviewEffort = repo.reviewEffort
                verificationOverrides = repo.verificationOverrides
                defaultPresetId = repo.defaultPresetId
                batchReviewConcurrencyOverride = repo.batchReviewConcurrencyOverride
            }
        }
    }

    @ViewBuilder
    private var repositoryFields: some View {
        // Display Name
        VStack(alignment: .leading, spacing: 4) {
            SettingsSearchableText("Display Name")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
            SettingsTextField("e.g., Sample iOS", text: $displayName)
                .textFieldStyle(.roundedBorder)
        }

        // Repository Path
        VStack(alignment: .leading, spacing: 4) {
            SettingsSearchableText("Repository Path")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
            HStack {
                SettingsTextField(ownerLabel, text: $owner)
                    .textFieldStyle(.roundedBorder)
                SettingsSearchableText("/")
                    .foregroundStyle(.secondary)
                SettingsTextField("Repository", text: $repoName)
                    .textFieldStyle(.roundedBorder)
            }
        }

        // Choose the GitHub identity immediately after the repository being configured.
        RepositoryAccountPicker(account: $githubAccount, tokenProfileID: $githubTokenProfileID,
                                repoPath: "\(owner.trimmingCharacters(in: .whitespacesAndNewlines))/\(repoName.trimmingCharacters(in: .whitespacesAndNewlines))")

        // Local clone for review worktrees
        VStack(alignment: .leading, spacing: 4) {
            SettingsSearchableText("Local clone (optional)")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
            HStack {
                SettingsTextField(discoveredClone.map { "auto: \($0.path.path)" } ?? "Leave empty to search \(LocalCloneSettings.searchRoots.joined(separator: ", "))", text: $localPath)
                    .textFieldStyle(.roundedBorder)
                SettingsButton("Choose…") { chooseLocalPath() }
                if !localPath.isEmpty, let status = cloneInspection.status {
                    Image(systemName: status.isValid ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(status.isValid ? Color.appSuccess : Color.appWarning)
                        .help(status.problem ?? "Clone found")
                } else if isCheckingClone {
                    ProgressView().controlSize(.small)
                }
            }
            if let discoveredClone {
                SettingsLabel("Found automatically: \(discoveredClone.path.path)", systemImage: "checkmark.circle")
                    .font(AppTypography.font(.caption2))
                    .foregroundStyle(Color.appSuccess)
            } else if !localPath.isEmpty, let problem = cloneInspection.status?.problem {
                SettingsLabel(problem, systemImage: "exclamationmark.triangle")
                    .font(AppTypography.font(.caption2))
                    .foregroundStyle(Color.appWarning)
            }
            SettingsSearchableText("Only needed when the clone is outside the search folders (Settings → Review → Advanced). Reviews use a pooled worktree of the clone (up to \(ReviewWorktreePool.maxSlotsPerRepository) per repository).")
                .font(AppTypography.font(.caption2))
                .foregroundStyle(.secondary)
        }

        // Names before a rename or a move to another owner
        VStack(alignment: .leading, spacing: 4) {
            SettingsSearchableText("Previous names (one owner/repo per line, optional)")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
            TextEditor(text: $previousNamesText)
                .font(AppTypography.font(.body).monospaced())
                .frame(minHeight: 44)
                .overlay(RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous).stroke(Color.secondary.opacity(0.3), lineWidth: 1))
                .accessibilityIdentifier("repository-previous-names")
            if !previousNames.rejected.isEmpty {
                SettingsLabel("Not saved, not owner/repo: \(previousNames.rejected.joined(separator: ", "))", systemImage: "exclamationmark.triangle")
                    .font(AppTypography.font(.caption2))
                    .foregroundStyle(Color.appWarning)
            }
            SettingsSearchableText("Use this after the repository was renamed or moved to another owner. Findings you posted or rejected under an earlier name still count as this repository's review memory. Nothing from other repositories is used.")
                .font(AppTypography.font(.caption2))
                .foregroundStyle(.secondary)
        }

        // Tags
        VStack(alignment: .leading, spacing: 4) {
            SettingsSearchableText("Tags (comma-separated)")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
            SettingsTextField("e.g., mobile, work", text: $tagsText)
                .textFieldStyle(.roundedBorder)
        }

        SettingsToggle("Enabled", isOn: $isEnabled).toggleStyle(.switch)
            .accessibilityIdentifier("repository-editor-enabled")
    }

    @ViewBuilder
    private var reviewFields: some View {
        RepositoryReviewProviderPicker(
            provider: $reviewProvider,
            customCommand: $reviewProviderCommand,
            customArguments: $reviewProviderArguments,
            claudeChoice: $claudeConfig,
            claudePath: $claudeConfigPath,
            codexHomePath: $codexHomePath
        )

        RepositoryPresetPicker(presetId: $defaultPresetId)

        if PRReviewProviderRegistry.make(type: provider).capabilities.contains(.effortSelection) {
            RepositoryEffortPicker(effort: $reviewEffort, inheritedEffort: effectivePreset.effort, presetName: effectivePreset.name)
        }

        WillRunLine(summary: willRun)


        VStack(alignment: .leading, spacing: 4) {
            SettingsToggle("Use global concurrency (\(BatchReviewSettings.concurrency))", isOn: Binding(
                get: { batchReviewConcurrencyOverride == nil },
                set: { inherit in batchReviewConcurrencyOverride = inherit ? nil : BatchReviewSettings.concurrency }
            )).toggleStyle(.switch)
            .accessibilityIdentifier("repository-concurrency-inherit")
            SettingsIntegerSlider("Concurrent batch reviews", value: Binding(
                get: { batchReviewConcurrencyOverride ?? BatchReviewSettings.concurrency },
                set: { batchReviewConcurrencyOverride = $0 }
            ), range: Constants.minBatchReviewConcurrency...Constants.maxBatchReviewConcurrency,
               identifier: "repository-concurrency")
            .disabled(batchReviewConcurrencyOverride == nil)
            SettingsSearchableText("Effective ceiling: \(min(batchReviewConcurrencyOverride ?? BatchReviewSettings.concurrency, BatchReviewSettings.concurrency))")
                .font(AppTypography.font(.caption)).foregroundStyle(.secondary)
            SettingsSearchableText("Caps simultaneous batch reviews for this repository. The overall limit in Settings → Review still applies.")
                .font(AppTypography.font(.caption2))
                .foregroundStyle(.secondary)
        }

        // Severity words for this repository
        SeveritySchemePicker(scheme: $severityScheme)
    }

    /// Folder picker for the local clone
    private func chooseLocalPath() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Use Clone"
        panel.message = "Choose the local git clone of \(owner)/\(repoName)"
        if !localPath.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: (localPath as NSString).expandingTildeInPath)
        }
        if panel.runModal() == .OK, let url = panel.url {
            localPath = url.path
        }
    }

    /// The custom Claude folder, kept only while that choice is selected
    private var normalizedClaudeConfigPath: String? {
        guard claudeConfig == .custom else { return nil }
        let trimmed = claudeConfigPath.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var normalizedCodexHomePath: String? {
        let trimmed = codexHomePath.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var normalizedProviderCommand: String? {
        let trimmed = reviewProviderCommand.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var normalizedProviderArguments: String? {
        let trimmed = reviewProviderArguments.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Expand ~ and drop a trailing slash; nil when empty
    private var normalizedLocalPath: String? {
        let trimmed = localPath.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        return expanded.hasSuffix("/") && expanded.count > 1 ? String(expanded.dropLast()) : expanded
    }

    private func save() {
        let tags = tagsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        if let existing = repository {
            var updated = existing
            updated.displayName = displayName
            updated.owner = trimmedOwner
            updated.repoName = trimmedRepoName
            updated.tags = tags
            updated.isEnabled = isEnabled
            updated.serviceType = serviceType
            updated.instanceURL = instanceURL.isEmpty ? nil : instanceURL
            updated.localPath = normalizedLocalPath
            updated.previousRepoPaths = previousNames.paths
            updated.severityScheme = severityScheme
            updated.reviewGuidance = finishedGuidance
            updated.githubAccount = githubAccount
            updated.githubTokenProfileID = githubTokenProfileID
            updated.reviewProvider = reviewProvider
            updated.reviewProviderCommand = normalizedProviderCommand
            updated.reviewProviderArguments = normalizedProviderArguments
            updated.claudeConfig = claudeConfig
            updated.claudeConfigPath = normalizedClaudeConfigPath
            updated.codexHomePath = normalizedCodexHomePath
            updated.reviewEffort = reviewEffort
            updated.verificationOverrides = verificationOverrides
            updated.defaultPresetId = defaultPresetId
            updated.batchReviewConcurrencyOverride = batchReviewConcurrencyOverride
            configStore.updateRepository(updated)
        } else {
            let newRepo = ConfiguredRepository(
                displayName: displayName,
                owner: trimmedOwner,
                repoName: trimmedRepoName,
                tags: tags,
                isEnabled: isEnabled,
                serviceType: serviceType,
                instanceURL: instanceURL.isEmpty ? nil : instanceURL,
                localPath: normalizedLocalPath,
                severityScheme: severityScheme,
                reviewGuidance: finishedGuidance,
                githubAccount: githubAccount,
                githubTokenProfileID: githubTokenProfileID,
                reviewProvider: reviewProvider,
                reviewProviderCommand: normalizedProviderCommand,
                reviewProviderArguments: normalizedProviderArguments,
                claudeConfig: claudeConfig,
                claudeConfigPath: normalizedClaudeConfigPath,
                codexHomePath: normalizedCodexHomePath,
                reviewEffort: reviewEffort,
                verificationOverrides: verificationOverrides,
                defaultPresetId: defaultPresetId,
                batchReviewConcurrencyOverride: batchReviewConcurrencyOverride,
                previousRepoPaths: previousNames.paths
            )
            configStore.addRepository(newRepo)
        }
        onSave()
    }
}

#Preview {
    RepositoriesSettingsTab(configStore: ConfigurationStore())
}


// MARK: - Review guidance editor

/// Rules, guidance files and Agent Context overrides for one repository's reviews
private struct ReviewGuidanceEditor: View {
    @Binding var guidance: RepositoryReviewGuidance
    @Binding var filesText: String
    @Binding var riskPathsText: String
    /// The repository's effective scheme, so the rules field can say what a level word becomes
    let severityScheme: SeverityScheme

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    SettingsSearchableText("Repository rules for reviewers")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                    TextEditor(text: $guidance.instructions)
                        .font(AppTypography.font(.body))
                        .frame(minHeight: 70)
                        .overlay(RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous).stroke(Color.secondary.opacity(0.3), lineWidth: 1))
                    SettingsSearchableText("Added to every agent prompt for this repository, ahead of the preset. Team conventions, what not to flag, review etiquette.")
                        .font(AppTypography.font(.caption2))
                        .foregroundStyle(.secondary)
                    SettingsSearchableText(severityScheme.rulesLegend)
                        .font(AppTypography.font(.caption2))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("guidance-severity-legend")
                }

                VStack(alignment: .leading, spacing: 4) {
                    SettingsSearchableText("Guidance files (one path per line, from the repository root or local)")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                    TextEditor(text: $filesText)
                        .font(AppTypography.font(.body).monospaced())
                        .frame(minHeight: 44)
                        .overlay(RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous).stroke(Color.secondary.opacity(0.3), lineWidth: 1))
                    SettingsSearchableText("Read from the checkout at the reviewed commit and pasted into the prompt, up to \(ReviewGuidanceSnapshot.budget / 1000) KB. For example CLAUDE.md or docs/CODE_STYLE.md. A path starting with / or ~ is a local file read from this Mac, never from the PR, such as a skill's SKILL.md; it shares the same budget. This is independent of what the Claude CLI loads on its own.")
                        .font(AppTypography.font(.caption2))
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 4) {
                    SettingsSearchableText("Risk paths (one glob per line)")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                    TextEditor(text: $riskPathsText)
                        .font(AppTypography.font(.body).monospaced())
                        .frame(minHeight: 44)
                        .overlay(RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous).stroke(Color.secondary.opacity(0.3), lineWidth: 1))
                        .accessibilityIdentifier("guidance-risk-paths")
                    SettingsSearchableText("Paths where a wrong change is costly, for example **/Auth/** or **/*Credential*. A PR that touches one is reviewed at the \(ReviewTiering.riskMinimumTier.displayName) plan or above and \(ReviewEffortSettings.label(for: ReviewTiering.riskMinimumEffort)) effort or above, with the security area on, whatever its size or the chosen configuration, the watcher's included. It never makes a review shallower. A re-review looks at the new commits only, so it is raised when those touch a risk path. A repository set to CLI default effort keeps that effort.")
                        .font(AppTypography.font(.caption2))
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 6) {
                    SettingsSearchableText("Agent Context for this repository")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                    SettingsPicker("Instruction files the CLI loads", selection: $guidance.instructionFiles) {
                        SettingsSearchableText("App default (\(ReviewAgentContextSettings.instructionFiles.label))").tag(InstructionFileScope?.none)
                        ForEach(InstructionFileScope.allCases) { SettingsSearchableText($0.label).tag(InstructionFileScope?.some($0)) }
                    }
                    TriStatePicker(title: "MCP servers", value: $guidance.loadMCPServers, appDefault: ReviewAgentContextSettings.loadMCPServers, on: "Loaded", off: "Not loaded")
                    TriStatePicker(title: "Tools", value: $guidance.restrictTools, appDefault: ReviewAgentContextSettings.restrictTools, on: "Reviewer set only", off: "All tools, web access")
                    TriStatePicker(title: "PR description and media", value: $guidance.readDescription, appDefault: ReviewContextSettings.readDescription, on: "Given to agents", off: "Not read")
                    TriStatePicker(title: "Stacked PRs", value: $guidance.readStackedPRs, appDefault: ReviewContextSettings.readStackedPRs, on: "Given to agents", off: "Not read")
                    SettingsSearchableText("Overrides Settings → Review → Advanced → Agent Context for this repository only. Personal skills load only with Repository + personal and all tools, and reviews rarely call them. Repository skills never load. To give reviewers a skill's rules, add its SKILL.md as a guidance file. All tools also lets agents fetch web pages, so instructions planted in a PR could send code or files off this Mac.")
                        .font(AppTypography.font(.caption2))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 6)
        } label: {
            HStack(spacing: 6) {
                SettingsSearchableText("Review guidance")
                if !guidance.isEmpty || !filesText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !riskPathsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    SettingsSearchableText("set")
                        .font(AppTypography.font(.caption2))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.appAction.opacity(0.2))
                        .clipShape(.rect(cornerRadius: AppCornerRadius.compact, style: .continuous))
                }
            }
        }
    }
}

/// App default / on / off for a Bool override
private struct TriStatePicker: View {
    let title: String
    @Binding var value: Bool?
    let appDefault: Bool
    let on: String
    let off: String

    var body: some View {
        SettingsPicker(title, selection: $value) {
            SettingsSearchableText("App default (\(appDefault ? on : off))").tag(Bool?.none)
            SettingsSearchableText(on).tag(Bool?.some(true))
            SettingsSearchableText(off).tag(Bool?.some(false))
        }
    }
}

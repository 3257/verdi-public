import SwiftUI

private struct WatchedRepositoriesPicker: View {
    /// Shown under each watched repository as what its reviews will run
    let configuration: WatcherReviewConfiguration
    @State private var store = ConfigurationStore.shared
    @State private var presetStore = ReviewPresetStore.shared
    @State private var providerManager = PRReviewProviderManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsSearchableText("Repositories to watch").font(.headline)
            SettingsSearchableText("Select projects for automatic checks. Other projects remain available in the app. New projects are not watched until selected.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
            ForEach(store.repositories.filter { $0.serviceType == .github }) { repository in
                Toggle(isOn: Binding(
                    get: { store.repositories.first { $0.id == repository.id }?.isWatched ?? false },
                    set: { value in
                        guard var updated = store.repositories.first(where: { $0.id == repository.id }) else { return }
                        updated.isWatched = value
                        store.updateRepository(updated)
                        if !value {
                            for item in PRWatcher.shared.queued where item.repoPath.lowercased() == updated.repoPath.lowercased() {
                                PRWatcher.shared.skip(item)
                            }
                        }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        SettingsSearchableText(repository.displayName)
                        SettingsSearchableText(repository.isEnabled ? repository.repoPath : "\(repository.repoPath) · disabled in Repositories")
                            .font(AppTypography.font(.caption))
                            .foregroundStyle(.secondary)
                        if repository.isWatched {
                            WillRunLine(summary: willRun(repository.repoPath))
                        }
                    }
                }
                .toggleStyle(.switch)
                .disabled(!repository.isEnabled)
                .accessibilityIdentifier("watch-repository-\(repository.id.uuidString)")
            }
            if !store.repositories.contains(where: { $0.isEnabled && $0.isWatched && $0.serviceType == .github }) {
                SettingsSearchableText("No repositories selected. The watcher will not check any PRs.")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(Color.appWarning)
            }
        }
    }

    /// Reads both observable stores first, so a change of provider or configuration in Settings
    /// redraws the line
    private func willRun(_ repoPath: String) -> ReviewRunSummary {
        _ = (presetStore.presets, providerManager.selectedProviderType)
        return ReviewRunSummary.forRepository(repoPath, watcher: configuration)
    }
}

/// "Will run: Claude Code · Balanced · Opus · Medium effort · 1 agent"
struct WillRunLine: View {
    let summary: ReviewRunSummary

    var body: some View {
        SettingsSearchableText("Will run: \(summary.line)")
            .font(AppTypography.font(.caption))
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("will-run-line")
    }
}

/// Size tiers that decide how many agents review a PR, and the confirmation line
struct MultiAgentSettingsSection: View {
    @Binding var thresholds: ReviewTierThresholds
    private typealias Limits = ReviewTierThresholds.Limits

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                TierRow(tier: .quick, detail: "up to \(thresholds.quickMaxLines) lines and \(thresholds.quickMaxFiles) files", budget: thresholds.quickBudget)
                TierRow(tier: .standard, detail: "up to \(thresholds.standardMaxLines) lines", budget: thresholds.standardBudget)
                TierRow(tier: .large, detail: "up to \(thresholds.largeMaxLines) lines, or \(thresholds.largeMinFiles)+ files", budget: thresholds.largeBudget)
                TierRow(tier: .extraLarge, detail: "above that, or \(thresholds.extraLargeMinFiles)+ files", budget: thresholds.extraLargeBudget)

                Divider()

                ThresholdField(title: "Quick up to (lines)", value: $thresholds.quickMaxLines,
                               range: Limits.quickMaxLines, step: 10)
                ThresholdField(title: "Quick up to (files)", value: $thresholds.quickMaxFiles,
                               range: Limits.quickMaxFiles, step: 1)
                ThresholdField(title: "Standard up to (lines)", value: $thresholds.standardMaxLines,
                               range: Limits.standardMaxLines, step: 50)
                ThresholdField(title: "Large up to (lines)", value: $thresholds.largeMaxLines,
                               range: Limits.largeMaxLines, step: 100)
                ThresholdField(title: "Large from (files)", value: $thresholds.largeMinFiles,
                               range: Limits.largeMinFiles, step: 1)
                ThresholdField(title: "Extra large from (files)", value: $thresholds.extraLargeMinFiles,
                               range: Limits.extraLargeMinFiles, step: 1)
                ThresholdField(title: "Ask before reviewing above (lines)", value: $thresholds.confirmAboveLines,
                               range: Limits.confirmAboveLines, step: 100)

                Divider()

                SettingsSearchableText("Tool-call budget per agent")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                SettingsIntegerSlider("Quick", value: $thresholds.quickBudget, range: 1...50,
                    showsField: true, identifier: "preset-budget-quick")
                SettingsIntegerSlider("Standard", value: $thresholds.standardBudget, range: 1...50,
                    showsField: true, identifier: "preset-budget-standard")
                SettingsIntegerSlider("Large (each agent)", value: $thresholds.largeBudget, range: 1...50,
                    showsField: true, identifier: "preset-budget-large")
                SettingsIntegerSlider("Extra large (each agent)", value: $thresholds.extraLargeBudget, range: 1...50,
                    showsField: true, identifier: "preset-budget-extra-large")

                HStack {
                    Spacer()
                    SettingsButton("Reset to defaults") {
                        thresholds = .default
                    }
                    .controlSize(.small)
                    .disabled(thresholds == .default)
                }
            }
        } header: {
            SettingsLabel("Size thresholds and tool budget", systemImage: "square.stack.3d.up")
        } footer: {
            SettingsSearchableText("Lines are additions plus deletions. Auto picks a plan from size; fixed strategies use Quick, Standard, Large or Extra large budgets. Two Agents and Four Agents group related focus areas; One per Area runs every area separately. Above the confirmation line the app asks before spending; batch reviews skip such PRs.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
    }
}

/// One tier summary line
private struct TierRow: View {
    let tier: ReviewTier
    let detail: String
    let budget: Int

    var body: some View {
        HStack {
            SettingsSearchableText(tier.displayName)
                .bold()
                .frame(width: 90, alignment: .leading)
            SettingsSearchableText(detail)
                .foregroundStyle(.secondary)
            Spacer()
            SettingsSearchableText(agents)
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
        .font(AppTypography.font(.callout))
    }

    private var agents: String {
        return switch tier {
        case .quick, .standard: "1 agent · \(budget) tool calls"
        case .large: "2 agents · \(budget) tool calls each"
        case .extraLarge: "1 per area · \(budget) tool calls each"
        }
    }
}

/// Labelled number field with a stepper. A typed value is held as a draft and clamped to the
/// range on Return or focus loss, as `SettingsIntegerSlider` does.
private struct ThresholdField: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Int
    @State private var draft: Int?
    @FocusState private var fieldFocused: Bool

    var body: some View {
        HStack {
            SettingsSearchableText(title)
            Spacer()
            TextField("", value: Binding(get: { draft ?? value }, set: { typed in
                draft = typed
                if !fieldFocused { commit() }
            }), format: .number)
                .textFieldStyle(.roundedBorder)
                .frame(width: 80)
                .multilineTextAlignment(.trailing)
                .focused($fieldFocused)
                .onSubmit(commit)
            Stepper("", value: $value, in: range, step: step)
                .labelsHidden()
        }
        .onChange(of: fieldFocused) { _, focused in if !focused { commit() } }
        .onDisappear(perform: commit)
    }

    private func commit() {
        guard let typed = draft else { return }
        draft = nil
        let clamped = min(max(typed, range.lowerBound), range.upperBound)
        if value != clamped { value = clamped }
    }
}

// MARK: - Review Models

/// Per-agent model choices plus the final duplicate check
struct ReviewModelSettingsSection: View {
    @State private var providerManager = PRReviewProviderManager.shared
    @State private var presetStore = ReviewPresetStore.shared
    @State private var configurationStore = ConfigurationStore.shared
    @State private var agentModels: [ReviewFocusArea: String] = [:]
    @State private var singlePassModel = ""
    @State private var dedupModel = ""
    @State private var useDedupPass = ReviewDedupSettings.useModelPass

    private var provider: PRReviewProviderType { providerManager.selectedProviderType }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                if provider == .custom {
                    SettingsSearchableText("The custom command chooses its own model. Verdi passes no model flag, so there are no model choices here.")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                } else {
                    // swiftlint:disable:next line_length
                    SettingsSearchableText("Used only where a configuration leaves a model on \"App default\". A row the selected configuration sets itself says so; change that model in the configuration above. The duplicate check always uses the one set here.")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                    // Saved from the picker's setter, not onChange: loading the stored value on appear
                    // would otherwise save an inherited default as an explicit choice
                    ModelPickerRow(title: "Single-pass review", selection: Binding(
                        get: { singlePassModel },
                        set: { value in
                            singlePassModel = value
                            ReviewModelSettings.setSinglePassModel(value, provider: provider)
                        }
                    ), provider: provider, overrideNote: overrideNote { $0.ownSinglePassModel(for: provider) })

                    Divider()

                    SettingsSearchableText("Parallel agents")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                    ForEach(ReviewFocusArea.allCases) { area in
                        ModelPickerRow(
                            title: area.displayName,
                            systemImage: area.icon,
                            selection: Binding(
                                get: { agentModels[area] ?? ReviewModelSettings.inherit },
                                set: { value in
                                    agentModels[area] = value
                                    ReviewModelSettings.setModel(value, for: area, provider: provider)
                                }
                            ),
                            provider: provider,
                            overrideNote: overrideNote { $0.ownModel(for: area, provider: provider) }
                        )
                    }
                    HStack {
                        Spacer()
                        SettingsButton("Reset agents to defaults") {
                            ReviewModelSettings.resetAgentModels(provider: provider)
                            loadModels()
                        }
                        .controlSize(.small)
                    }

                    Divider()
                }

                SettingsToggle("Final duplicate check after merging", isOn: $useDedupPass)
                    .toggleStyle(.switch)
                    .onChange(of: useDedupPass) { _, value in ReviewDedupSettings.useModelPass = value }
                if provider != .custom {
                    ModelPickerRow(title: "Duplicate check", selection: Binding(
                        get: { dedupModel },
                        set: { value in
                            dedupModel = value
                            ReviewModelSettings.setDedupModel(value, provider: provider)
                        }
                    ), provider: provider)
                        .disabled(!useDedupPass)
                }
            }
        } header: {
            SettingsLabel("\(provider.displayName) App Default Models", systemImage: "cpu")
        } footer: {
            SettingsSearchableText(footer)
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
        .onAppear { loadModels() }
        .onChange(of: provider) { _, _ in loadModels() }
    }

    private var footer: String {
        switch provider {
        case .claudeCode:
            "\"CLI default\" passes no --model flag. Claude aliases resolve to models supported by the configured account/provider. Verdi's alias catalog is maintained with releases; a saved model outside the catalog stays visible so you can replace it. Bugs, security, performance and error handling benefit from the strongest model; style, tests, simplification and documentation are pattern work that Sonnet or Haiku handle well. The duplicate check sends only findings that share a file and has no tools."
        case .codex:
            "\"Codex default\" passes no --model flag and lets the configured Codex account choose. Verdi's Codex catalog is maintained with releases; availability can vary by account or CLI version, and a saved model outside the catalog stays visible so you can replace it. Codex choices, including the duplicate check, are kept separately from Claude's."
        case .custom:
            "Custom commands own model selection themselves; Verdi passes no model flag."
        }
    }

    private func overrideNote(presetModel: (ReviewPreset) -> String?) -> String? {
        ReviewModelOverrideNote.joined(
            ReviewModelOverrideNote.text(
                presetName: presetStore.selectedPreset.name,
                presetModel: presetModel(presetStore.selectedPreset),
                provider: provider
            ),
            ReviewModelOverrideNote.repositoryText(
                repositories: configurationStore.enabledRepositories,
                presets: presetStore.presets,
                selectedPresetId: presetStore.selectedPresetId,
                provider: provider,
                presetModel: presetModel
            )
        )
    }

    private func loadModels() {
        agentModels = Dictionary(uniqueKeysWithValues: ReviewFocusArea.allCases.map { ($0, ReviewModelSettings.model(for: $0, provider: provider)) })
        singlePassModel = ReviewModelSettings.singlePassModel(for: provider)
        dedupModel = ReviewModelSettings.dedupModel(for: provider)
    }
}

/// One labelled model picker
struct ModelPickerRow: View {
    let title: String
    var systemImage: String? = nil
    @Binding var selection: String
    let provider: PRReviewProviderType
    var overrideNote: String? = nil
    @State private var isTypingModelID = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            pickerRow
            if let overrideNote {
                SettingsLabel(overrideNote, systemImage: "arrow.up.circle")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .reviewModelIDEntry(isPresented: $isTypingModelID, provider: provider) { selection = $0 }
    }

    private var pickerSelection: Binding<String> {
        Binding(
            get: { selection },
            set: { value in
                if value == ReviewModelIDEntry.tag {
                    isTypingModelID = true
                } else {
                    selection = value
                }
            }
        )
    }

    private var pickerRow: some View {
        HStack {
            if let systemImage {
                SettingsLabel(title, systemImage: systemImage)
            } else {
                SettingsSearchableText(title)
            }
            Spacer()
            SettingsPicker("", selection: pickerSelection) {
                ForEach(ReviewModelSettings.choices(for: provider, including: selection), id: \.id) { choice in
                    SettingsSearchableText(choice.label).tag(choice.id)
                }
                if provider != .custom {
                    Divider()
                    SettingsSearchableText(ReviewModelIDEntry.menuLabel).tag(ReviewModelIDEntry.tag)
                }
            }
            .labelsHidden()
            // As wide as the chosen model's name: at a fixed 140 points "Opus (latest
            // available)" was cut to "Opus (latest…" in a row with free space.
            .frame(minWidth: 140)
            .fixedSize()
            .help("The catalog is maintained with Verdi releases. Availability can vary by account; a saved model outside the current catalog stays visible so you can replace it.")
            .accessibilityHint("A saved model outside the current catalog is labeled and remains selected until you choose another model.")
        }
    }
}

// MARK: - Agent Context

/// What every agent turn carries besides the prompt: instruction files, MCP schemas, tool schemas
struct ReviewAgentContextSection: View {
    @State private var scope = ReviewAgentContextSettings.instructionFiles
    @State private var loadMCP = ReviewAgentContextSettings.loadMCPServers
    @State private var restrictTools = ReviewAgentContextSettings.restrictTools
    @State private var providerManager = PRReviewProviderManager.shared

    private var providerWarning: String? {
        ReviewAgentContextWarning.text(
            for: PRReviewProviderRegistry.make(type: providerManager.selectedProviderType),
            configuration: .init(scope: scope, loadMCP: loadMCP, restrictTools: restrictTools)
        )
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SettingsSearchableText("Instruction files")
                    Spacer()
                    SettingsPicker("", selection: $scope) {
                        ForEach(InstructionFileScope.allCases) { option in
                            SettingsSearchableText(option.label).tag(option)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 200)
                    .onChange(of: scope) { _, value in ReviewAgentContextSettings.instructionFiles = value }
                }
                SettingsToggle("Load MCP servers (swift-lsp)", isOn: $loadMCP)
                    .toggleStyle(.switch)
                    .onChange(of: loadMCP) { _, value in ReviewAgentContextSettings.loadMCPServers = value }
                SettingsToggle("Limit tools to \(ReviewAgentContextSettings.reviewerTools.joined(separator: ", "))", isOn: $restrictTools)
                    .toggleStyle(.switch)
                    .onChange(of: restrictTools) { _, value in ReviewAgentContextSettings.restrictTools = value }
                if let providerWarning {
                    SettingsLabel(providerWarning, systemImage: "exclamationmark.triangle")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("agent-context-provider-warning")
                }
                HStack {
                    SettingsSearchableText("Current: \(ReviewAgentContextSettings.summary(scope: scope, loadMCP: loadMCP, restrictTools: restrictTools))")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                    Spacer()
                    SettingsButton("Reset") {
                        ReviewAgentContextSettings.reset()
                        scope = ReviewAgentContextSettings.instructionFiles
                        loadMCP = ReviewAgentContextSettings.loadMCPServers
                        restrictTools = ReviewAgentContextSettings.restrictTools
                    }
                    .controlSize(.small)
                }
            }
        } header: {
            SettingsLabel("Agent Context", systemImage: "square.and.line.vertical.and.square")
        } footer: {
            SettingsSearchableText("Everything here is re-sent on every model turn. Measured on a real checkout: all of it costs about 27k tokens per turn, the defaults about 19k, none of it about 5k. Repository instructions carry the team's conventions, which reviewers use; personal instructions rarely help a review. Agents read files only inside the review's checkout, and Verdi never loads the checkout's .claude/settings files, whose hooks and environment the PR author controls. Turning off the tool limit also lets agents fetch web pages and start subagents; PR text can steer an agent, so web access can send what it reads off this Mac.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Watch for PRs that need me

/// The pages of Settings → Watch, one question each
enum WatchSettingsPage: String, CaseIterable, Identifiable, Sendable {
    case schedule, pullRequests, review, posting, display
    var id: String { rawValue }
    var title: String {
        switch self {
        case .schedule: "Schedule"
        case .pullRequests: "Which PRs"
        case .review: "Review"
        case .posting: "Posting"
        case .display: "Display"
        }
    }
    var summary: String {
        switch self {
        case .schedule: "When the watcher checks, and what the last check did."
        case .pullRequests: "Which authors, repositories and teams the watcher takes PRs from."
        case .review: "How a PR is reviewed, and what holds a review back."
        case .posting: "Whether Verdi posts to GitHub on its own, and what it posts."
        case .display: "Where the watcher shows outside the window."
        }
    }
}

private extension View {
    func watchCaption() -> some View {
        font(AppTypography.font(.caption)).foregroundStyle(.secondary)
    }
}

/// Poll the repositories for open PRs that request the person's review; review or notify
struct PRWatchSettingsSection: View {
    @State private var enabled = PRWatchSettings.enabled
    @State private var interval = PRWatchSettings.intervalMinutes
    @State private var autoReview = PRWatchSettings.autoReview
    @State private var reviewConfiguration = PRWatchSettings.reviewConfiguration
    @State private var presetStore = ReviewPresetStore.shared
    @State private var requireReady = PRWatchSettings.requireReady
    @State private var skipSameChange = PRWatchSettings.skipSameChange
    @State private var authorsText = PRWatchSettings.watchedAuthors.joined(separator: ", ")
    @State private var autoPost = PRWatchSettings.autoPost
    @State private var autoPostDryRun = PRWatchSettings.autoPostDryRun
    @State private var autoPostApprove = PRWatchSettings.autoPostApprove
    @State private var autoPostMaxRounds = PRWatchSettings.autoPostMaxRounds
    @State private var autoPostBlockFrom = PRWatchSettings.autoPostBlockFrom
    @State private var authorsAlsoNeedsMe = PRWatchSettings.authorsAlsoNeedsMe
    @State private var authorsSkipReady = PRWatchSettings.authorsSkipReady
    @State private var authorsSkipSizeLimit = PRWatchSettings.authorsSkipSizeLimit
    @State private var autoPostSignature = PRWatchSettings.autoPostSignature
    @State private var autoPostWaitForThreads = PRWatchSettings.autoPostWaitForThreads
    @State private var autoPostNeedsHuman = PRWatchSettings.autoPostNeedsHuman
    @State private var notReadyComment = PRWatchSettings.notReadyComment
    @State private var maxPerCheck = PRWatchSettings.maxReviewsPerCheck
    @State private var activeWeekdays = PRWatchSettings.activeWeekdays
    @State private var showInMenuBar = PRWatchSettings.showInMenuBar
    @State private var badgeDock = PRWatchSettings.badgeDock
    @State private var watcher = PRWatcher.shared
    @State private var restartDebounce: Task<Void, Never>?
    @State private var page: WatchSettingsPage = .schedule
    @Environment(\.settingsSearchScope) private var searchScope

    private var watchedAuthors: [String] { PRWatchSettings.parseAuthors(authorsText) }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SettingsToggle("Watch my repositories for PRs that need me", isOn: $enabled)
                        .toggleStyle(.switch)
                        .accessibilityIdentifier("watcher-enabled-toggle")
                        .onChange(of: enabled) { _, value in
                            PRWatchSettings.enabled = value
                            if value { watcher.resume() } else { watcher.stop() }
                        }
                    Spacer()
                    if enabled {
                        SettingsButton(
                            watcher.isPaused ? "Resume" : "Pause",
                            systemImage: watcher.isPaused ? "play.fill" : "pause.fill"
                        ) {
                            if watcher.isPaused { watcher.resume() } else { watcher.pause() }
                        }
                        .buttonStyle(watcher.isPaused ? .consistentPrimary : .consistent)
                        .controlSize(.small)
                    }
                }

                SettingsPicker("Watch settings page", selection: $page) {
                    ForEach(WatchSettingsPage.allCases) { page in
                        SettingsSearchableText(page.title).tag(page)
                            .accessibilityIdentifier("watch-settings-page-\(page.rawValue)")
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("watch-settings-page")
                SettingsSearchableText(page.summary).watchCaption()
            }
        } header: {
            SettingsLabel("Watch for PRs that need me", systemImage: "eyes")
        }

        // A search shows every page, so a match on a page that is not selected stays reachable
        if showsPage(.schedule) { scheduleSettings }
        if showsPage(.pullRequests) { pullRequestSettings }
        if showsPage(.review) { reviewSettings }
        if showsPage(.posting) { postingSettings }
        if showsPage(.display) { displaySettings }
    }

    /// The levels of the default severity scheme, most severe first, so the choices read in the
    /// words the reviews use (critical… or high, medium, low)
    private var blockFromLevels: [RecommendationSeverity] {
        let levels = SeveritySchemeSettings.appDefault.levels
        return levels.isEmpty ? RecommendationSeverity.allCases : levels
    }

    private func blockFromTitle(_ level: RecommendationSeverity) -> String {
        let levels = blockFromLevels
        let name = SeveritySchemeSettings.appDefault.heading(for: level)
        if level == levels.last, levels.count > 1 { return "Every finding (\(name) and above)" }
        return level == levels.first ? "\(name) only" : "\(name) and above"
    }

    /// A saved level the scheme does not use reads as the scheme's lowest level, which blocks for
    /// the same findings
    private var blockFromSelection: Binding<RecommendationSeverity> {
        Binding(
            get: {
                let levels = blockFromLevels
                return levels.contains(autoPostBlockFrom) ? autoPostBlockFrom
                    : levels.last { $0.sortOrder <= autoPostBlockFrom.sortOrder } ?? levels[levels.count - 1]
            },
            set: { value in
                autoPostBlockFrom = value
                PRWatchSettings.autoPostBlockFrom = value
            }
        )
    }

    private func showsPage(_ candidate: WatchSettingsPage) -> Bool {
        page == candidate || searchScope.isFiltering
    }

    // MARK: Schedule

    private var scheduleSettings: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    SettingsSearchableText("PR duty days")
                        .font(AppTypography.font(.subheadline).weight(.medium))
                    FlowLayout(spacing: 6) {
                        ForEach(Self.weekdays, id: \.number) { day in
                            let isSelected = activeWeekdays.contains(day.number)
                            AppFilterToggleChip(
                                label: day.label,
                                tone: .action,
                                isSelected: isSelected,
                                accessibilityIdentifier: "watcher-duty-day-\(day.number)"
                            ) {
                                let savedDays = PRWatchSettings.toggleWeekday(day.number)
                                guard savedDays != activeWeekdays else { return }
                                activeWeekdays = savedDays
                                watcher.restart()
                            }
                            .help(isSelected && activeWeekdays.count == 1
                                  ? "At least one duty day is required"
                                  : "\(isSelected ? "Do not run" : "Run") automatic checks on \(day.name)")
                        }
                    }
                    SettingsSearchableText("Automatic checks run only on selected days. Check now always runs when the watcher is enabled.")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                }
                .disabled(!enabled)
                HStack {
                    SettingsSearchableText("Check every")
                    TextField("", value: $interval, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 60)
                        .multilineTextAlignment(.trailing)
                    Stepper("", value: $interval, in: PRWatchSettings.minimumInterval...PRWatchSettings.maximumInterval, step: 5)
                        .labelsHidden()
                    SettingsSearchableText("minutes")
                    Spacer()
                    SettingsButton("Check now", systemImage: "arrow.clockwise") { Task { await watcher.check() } }
                        .controlSize(.small)
                        .disabled(watcher.isChecking || !enabled)
                    SettingsButton("Last 24 h", systemImage: "list.bullet.rectangle") { watcher.showRecentDigest() }
                        .controlSize(.small)
                        .accessibilityIdentifier("watcher-recent-digest")
                        .help("Show what the watcher found and reviewed in the last day")
                }
                .disabled(!enabled)
                .onChange(of: interval) { _, value in
                    PRWatchSettings.intervalMinutes = value
                    // Each restart runs a check, so wait until typing has stopped
                    restartDebounce?.cancel()
                    restartDebounce = Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        guard !Task.isCancelled else { return }
                        watcher.restart()
                    }
                }
                if enabled {
                    HStack(spacing: 12) {
                        if watcher.isPaused {
                            SettingsLabel("Paused", systemImage: "pause.circle.fill")
                                .foregroundStyle(Color.appWarning)
                        } else if !PRWatchSettings.isScheduled(on: Date()) {
                            SettingsLabel("Off duty today", systemImage: "calendar.badge.clock")
                        } else if watcher.isChecking {
                            ProgressView().controlSize(.mini)
                            SettingsSearchableText("Checking…")
                        } else if let last = watcher.lastCheck {
                            SettingsRelativeText(prefix: "Last check ", date: last)
                        }
                        if let next = watcher.nextCheck, !watcher.isChecking {
                            SettingsRelativeText(prefix: "· next ", date: next)
                        }
                    }
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                    if !watcher.lastCheckProblems.isEmpty && !watcher.isChecking {
                        AppMessageBanner(
                            message: "The last check could not read every repository. "
                                + watcher.lastCheckProblems.joined(separator: " "),
                            tone: .warning)
                            .accessibilityIdentifier("watcher-check-problems")
                    }
                    if !watcher.log.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(watcher.log.suffix(6).reversed(), id: \.self) { line in
                                SettingsSearchableText(line)
                                    .font(AppTypography.font(.caption2).monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
        } header: {
            SettingsLabel("When the watcher checks", systemImage: "calendar.badge.clock")
        } footer: {
            SettingsSearchableText("A check lists the open PRs of the watched repositories and decides, for each one, to review it, to flag it or to leave it. A PR that was reviewed is reviewed again only for its new commits.")
                .watchCaption()
        }
    }

    // MARK: Which PRs

    private var pullRequestSettings: some View {
        Group {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        SettingsTextField("PRs by these authors", text: $authorsText, prompt: "octocat, release-bot")
                            .textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("watcher-authors")
                            .onChange(of: authorsText) { _, value in
                                PRWatchSettings.watchedAuthors = PRWatchSettings.parseAuthors(value)
                            }
                        SettingsSearchableText(watchedAuthors.isEmpty
                            ? "GitHub logins, separated by commas. Empty: the watcher takes the PRs that need you. With logins here it takes every open PR by those authors, also when nobody asked for your review."
                            : "The watcher takes every open PR by these authors, also when nobody asked for your review. Drafts wait.")
                            .watchCaption()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        SettingsToggle("Also take the PRs that need me", isOn: $authorsAlsoNeedsMe)
                            .toggleStyle(.switch)
                            .accessibilityIdentifier("watcher-authors-also-needs-me")
                            .disabled(watchedAuthors.isEmpty)
                            .onChange(of: authorsAlsoNeedsMe) { _, value in PRWatchSettings.authorsAlsoNeedsMe = value }
                        SettingsSearchableText(watchedAuthors.isEmpty
                            ? "No author is set, so the watcher takes the PRs that need you: your review was requested directly or through a selected team, or you are assigned."
                            : "Off: only the authors above. On: also PRs by other authors that ask for your review.")
                            .watchCaption()
                    }
                }
                .disabled(!enabled)
            } header: {
                SettingsLabel("Which PRs the watcher takes", systemImage: "person.2")
            }
            Section {
                WatchedRepositoriesPicker(configuration: effectiveConfiguration)
            }
            Section {
                NeedsMeTeamsPicker()
            } footer: {
                SettingsSearchableText("Teams count only for the PRs that need you. They have no effect on the PRs by the authors above.")
                    .watchCaption()
            }
        }
    }

    // MARK: Review

    private var reviewSettings: some View {
        Group {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                SettingsToggle("Review them automatically (off: notify only)", isOn: $autoReview)
                    .toggleStyle(.switch)
                    .disabled(!enabled)
                    .onChange(of: autoReview) { _, value in PRWatchSettings.autoReview = value }
                SettingsPicker("Review with", selection: configurationSelection) {
                    SettingsSearchableText("Repository default").tag(WatcherReviewConfiguration.repositoryDefault)
                    ForEach(presetStore.presets) { preset in
                        let isQuick = preset.id == BuiltInPresets.quickID
                        SettingsSearchableText(isQuick ? "\(preset.name) (cheapest)" : preset.name)
                            .tag(WatcherReviewConfiguration.preset(preset.id))
                    }
                }
                .disabled(!enabled || !autoReview)
                .accessibilityIdentifier("watcher-review-configuration")
                .help("Repository default runs what Review runs for each repository: its own configuration, "
                      + "or the one selected in Settings → Review. Quick keeps the cheapest plan at low effort.")
                HStack {
                    SettingsSearchableText("At most")
                    SettingsSearchableText("\(maxPerCheck) review\(maxPerCheck == 1 ? "" : "s") per check")
                    // Beside its value, like "Check every": a labelled Stepper in a Form row
                    // put the arrows at the far edge, away from the number they change.
                    Stepper("Reviews per check", value: $maxPerCheck, in: 1...20)
                        .labelsHidden()
                        .onChange(of: maxPerCheck) { _, value in PRWatchSettings.maxReviewsPerCheck = value }
                    Spacer()
                    if !watcher.queued.isEmpty {
                        SettingsButton("Skip the rest (\(watcher.queued.count))") { watcher.skipAll() }
                            .controlSize(.small)
                    }
                }
                .disabled(!enabled || !autoReview)
                SettingsToggle("Keep the review when a push does not change the PR's own lines", isOn: $skipSameChange)
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("watcher-skip-same-change")
                    .disabled(!enabled || !autoReview)
                    .onChange(of: skipSameChange) { _, value in PRWatchSettings.skipSameChange = value }
                SettingsSearchableText("On: after a push, Verdi compares the PR's added and removed lines with those of your last review, at no model cost. When they are the same, as after a merge of the base branch or a rebase, Verdi does not review again and Activity says so. If GitHub removed your approval for that push and automatic approval is on, Verdi approves again. Off: every push gets a review.")
                    .watchCaption()
                SettingsToggle("Only review PRs that are ready; flag the rest", isOn: $requireReady)
                    .toggleStyle(.switch)
                    .disabled(!enabled || !autoReview)
                    .onChange(of: requireReady) { _, value in PRWatchSettings.requireReady = value }
                    .help("Ready means: every required check passed (every check, when none is required), no merge conflicts, no unresolved review threads (Copilot's included, your own findings excluded) and no changes requested. A PR that falls short is not reviewed; you get one notification per change of its problems, an Activity entry, and a note to the author you can copy. It is reviewed once it is ready.")

                    SettingsSearchableText("A PR that is not ready is flagged in Activity and checked again later. A PR above the size limit is not reviewed automatically; you get a notification.")
                        .watchCaption()
                }
            } header: {
                SettingsLabel("How the watcher reviews", systemImage: "checklist")
            }
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        SettingsToggle("Review their PRs before they are ready", isOn: $authorsSkipReady)
                            .toggleStyle(.switch)
                            .accessibilityIdentifier("watcher-authors-skip-ready")
                            .disabled(!requireReady)
                            .onChange(of: authorsSkipReady) { _, value in PRWatchSettings.authorsSkipReady = value }
                        SettingsSearchableText(requireReady
                            ? "On: reviewed at once, whatever the checks, conflicts and open threads. Off: their PRs wait for the readiness check like every other PR."
                            : "No effect now: the readiness check above is off for every PR.")
                            .watchCaption()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        SettingsToggle("Review their PRs whatever the size", isOn: $authorsSkipSizeLimit)
                            .toggleStyle(.switch)
                            .accessibilityIdentifier("watcher-authors-skip-size")
                            .onChange(of: authorsSkipSizeLimit) { _, value in PRWatchSettings.authorsSkipSizeLimit = value }
                        SettingsSearchableText("On: no size limit for their PRs. Off: a PR above the size limit is not reviewed automatically.")
                            .watchCaption()
                    }
                }
                .disabled(!enabled || !autoReview || watchedAuthors.isEmpty)
            } header: {
                SettingsLabel("Exceptions for the watched authors", systemImage: "person.badge.clock")
            } footer: {
                if watchedAuthors.isEmpty {
                    SettingsSearchableText("Set authors on the Which PRs page to use these.")
                        .watchCaption()
                }
            }
        }
    }

    // MARK: Posting

    private var postingSettings: some View {
        Group {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    SettingsToggle("Post their reviews without my check", isOn: $autoPost)
                        .toggleStyle(.switch)
                        .accessibilityIdentifier("watcher-auto-post")
                        .disabled(!enabled || !autoReview || watchedAuthors.isEmpty)
                        .onChange(of: autoPost) { _, value in PRWatchSettings.autoPost = value }
                    SettingsSearchableText("Off: reviews are saved on this Mac and wait for you. On: for the watched authors only, Verdi checks each new finding a second time and posts the confirmed ones to GitHub with your account. Refuted findings are dropped.")
                        .watchCaption()
                    if watchedAuthors.isEmpty {
                        SettingsSearchableText("Set authors on the Which PRs page to use automatic posting.")
                            .watchCaption()
                    } else if !autoReview {
                        SettingsSearchableText("Turn on automatic reviews on the Review page to use automatic posting.")
                            .watchCaption()
                    }
                }
            } header: {
                SettingsLabel("Automatic posting", systemImage: "paperplane")
            }
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    SettingsToggle("Comment on their PR when it is not ready", isOn: $notReadyComment)
                        .toggleStyle(.switch)
                        .accessibilityIdentifier("watcher-not-ready-comment")
                        .disabled(!enabled || !autoReview || watchedAuthors.isEmpty || !requireReady || authorsSkipReady)
                        .onChange(of: notReadyComment) { _, value in PRWatchSettings.notReadyComment = value }
                    SettingsSearchableText("On: when the readiness check holds back a watched author's PR, Verdi writes one comment with the reasons: failing checks, conflicts, changes requested, or open threads by other people and bots. One comment per push and set of reasons. The dry run below applies.")
                        .watchCaption()
                    if !watchedAuthors.isEmpty && (!requireReady || authorsSkipReady) {
                        SettingsSearchableText("No effect now: on the Review page, turn on the readiness check and turn off \"Review their PRs before they are ready\".")
                            .watchCaption()
                    }
                }
            } header: {
                SettingsLabel("PRs that are not ready", systemImage: "exclamationmark.bubble")
            }
            if (autoPost || notReadyComment) && !watchedAuthors.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        SettingsToggle("Dry run: post nothing, record what would be posted", isOn: $autoPostDryRun)
                            .toggleStyle(.switch)
                            .accessibilityIdentifier("watcher-auto-post-dry-run")
                            .onChange(of: autoPostDryRun) { _, value in PRWatchSettings.autoPostDryRun = value }
                        SettingsSearchableText(autoPostDryRun
                            ? "Nothing is written to GitHub. Activity shows what Verdi would post."
                            : "Live: Verdi writes to GitHub without asking you.")
                            .font(AppTypography.font(.caption))
                            .foregroundStyle(autoPostDryRun ? Color.secondary : Color.appWarning)
                    }
                } header: {
                    SettingsLabel("Safety", systemImage: "hand.raised")
                }
            }
            if autoPost && !watchedAuthors.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            SettingsPicker("Request changes for", selection: blockFromSelection) {
                                ForEach(blockFromLevels, id: \.self) { level in
                                    SettingsSearchableText(blockFromTitle(level)).tag(level)
                                }
                            }
                            .accessibilityIdentifier("watcher-auto-post-block-from")
                            SettingsSearchableText("A confirmed finding at this severity makes the review a request for changes. Findings below it are posted as comments and do not block the PR.")
                                .watchCaption()
                            SettingsSearchableText("The names are those of your default severity scheme. A repository with its own scheme uses the matching level.")
                                .watchCaption()
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            SettingsPicker("A finding that needs a human", selection: $autoPostNeedsHuman) {
                                ForEach(AutoPostNeedsHumanPolicy.allCases, id: \.self) { policy in
                                    SettingsSearchableText(policy.title).tag(policy)
                                }
                            }
                            .accessibilityIdentifier("watcher-auto-post-needs-human")
                            .onChange(of: autoPostNeedsHuman) { _, value in PRWatchSettings.autoPostNeedsHuman = value }
                            SettingsSearchableText("For a finding at a blocking severity whose second check answers \"Needs a human\". Hold for me: the PR waits for you. Check again: Verdi checks that finding one more time, which costs one more agent run, and the PR waits for you when the answer is the same. Treat as a low finding: the finding is not posted and does not hold back the approval.")
                                .watchCaption()
                            SettingsSearchableText("A finding whose check gave no answer always waits for you.")
                                .watchCaption()
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            SettingsToggle("Approve the PR when no finding is left", isOn: $autoPostApprove)
                                .toggleStyle(.switch)
                                .accessibilityIdentifier("watcher-auto-post-approve")
                                .onChange(of: autoPostApprove) { _, value in PRWatchSettings.autoPostApprove = value }
                            SettingsSearchableText("On: Verdi approves when no blocking finding is open or undecided. Off: Verdi never approves; the approval is yours.")
                                .watchCaption()
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            SettingsToggle("Wait for the open threads of other reviewers", isOn: $autoPostWaitForThreads)
                                .toggleStyle(.switch)
                                .accessibilityIdentifier("watcher-auto-post-wait-threads")
                                .disabled(!autoPostApprove)
                                .onChange(of: autoPostWaitForThreads) { _, value in PRWatchSettings.autoPostWaitForThreads = value }
                            SettingsSearchableText("On: Verdi does not approve while a review thread by another person or bot is open. The author resolves it, or answers why it does not apply and resolves it. Off: only Verdi's own findings count.")
                                .watchCaption()
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                SettingsSearchableText("Stop after")
                                SettingsSearchableText("\(autoPostMaxRounds) request\(autoPostMaxRounds == 1 ? "" : "s") for changes per PR")
                                Stepper("Automatic rounds per PR", value: $autoPostMaxRounds, in: 1...20)
                                    .labelsHidden()
                                    .onChange(of: autoPostMaxRounds) { _, value in PRWatchSettings.autoPostMaxRounds = value }
                                Spacer()
                            }
                            SettingsSearchableText("After the limit the PR waits for you. This stops two bots that answer each other.")
                                .watchCaption()
                        }
                    }
                } header: {
                    SettingsLabel("What Verdi posts", systemImage: "list.bullet.clipboard")
                }
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        SettingsTextField("Open each review with", text: $autoPostSignature, prompt: PRWatchSettings.defaultAutoPostSignature)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("watcher-auto-post-signature")
                            .onChange(of: autoPostSignature) { _, value in PRWatchSettings.autoPostSignature = value }
                        SettingsSearchableText("The first words of each automatic review on GitHub. The commit and the number of findings follow them.")
                            .watchCaption()
                    }
                } header: {
                    SettingsLabel("Wording", systemImage: "text.quote")
                } footer: {
                    SettingsSearchableText("Every automatic post, dry run and stop is listed in Activity and in the notification of the check.")
                        .watchCaption()
                }
            }
        }
    }

    // MARK: Display

    private var displaySettings: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                // Both stay available while the watcher is off: they are about where the app
                // shows itself, not about what the watcher does.
                SettingsToggle("Show in menu bar", isOn: $showInMenuBar)
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("watcher-menu-bar-toggle")
                    .onChange(of: showInMenuBar) { _, value in PRWatchSettings.showInMenuBar = value }
                    .help("Keep the watcher in the menu bar: what it is doing, Pause or Resume, Check now, Skip all, and a way back to the window")
                SettingsToggle("Badge the Dock icon", isOn: $badgeDock)
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("watcher-dock-badge-toggle")
                    .onChange(of: badgeDock) { _, value in
                        PRWatchSettings.badgeDock = value
                        watcher.refreshDockBadge()
                    }
                    .help("Show how many PRs are waiting in the queue on the Dock icon")

            }
        } header: {
            SettingsLabel("Where the watcher shows", systemImage: "menubar.rectangle")
        }
    }

    /// A configuration deleted since it was chosen reads as the repository default, which is
    /// what the review falls back to
    private var effectiveConfiguration: WatcherReviewConfiguration {
        if case .preset(let id) = reviewConfiguration, !presetStore.presets.contains(where: { $0.id == id }) {
            return .repositoryDefault
        }
        return reviewConfiguration
    }

    private var configurationSelection: Binding<WatcherReviewConfiguration> {
        Binding(
            get: { effectiveConfiguration },
            set: { value in
                reviewConfiguration = value
                PRWatchSettings.reviewConfiguration = value
            }
        )
    }

    private static let weekdays: [(number: Int, label: String, name: String)] = [
        (2, "Mon", "Monday"), (3, "Tue", "Tuesday"), (4, "Wed", "Wednesday"),
        (5, "Thu", "Thursday"), (6, "Fri", "Friday"), (7, "Sat", "Saturday"),
        (1, "Sun", "Sunday")
    ]
}

// MARK: - Teams picker

/// Which of my GitHub teams count for "needs me": a request to a chosen team is treated like a
/// request to me. Teams come from the cached identity (gh api user/teams), refreshable here.
private struct NeedsMeTeamsPicker: View {
    private var configStore = ConfigurationStore.shared
    @State private var identitiesByRepository: [String: GitHubIdentity] = [:]
    @State private var teamsByRepository: [String: [GitHubTeam]] = [:]
    @State private var failedTeamLoads: Set<String> = []
    @State private var selectedByRepository: [String: Set<String>] = [:]
    @State private var searchText = ""
    @State private var isRefreshing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SettingsSearchableText("Team review requests by repository")
                    .font(AppTypography.font(.subheadline))
                Spacer()
                SettingsButton(isRefreshing ? "Refreshing…" : "Refresh teams", systemImage: "arrow.clockwise") {
                    Task { await refresh() }
                }
                .controlSize(.small)
                .disabled(isRefreshing)
                .help("Asks GitHub again who you are and which teams you are in")
            }

            let repositories = configStore.enabledRepositories.filter { $0.serviceType == .github }
            if repositories.isEmpty {
                SettingsSearchableText("Add and enable a GitHub repository to choose which of your teams' review requests count.")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            } else {
                SettingsTextField("Filter repositories and teams", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("watch-team-filter")
                ForEach(repositories) { repository in
                    let key = repository.repoPath.lowercased()
                    let teams = filteredTeams(for: repository)
                    if matchesSearch(repository, teams: teams) {
                        VStack(alignment: .leading, spacing: 5) {
                            SettingsSearchableText(repository.displayName)
                                .font(AppTypography.font(.callout))
                            if let identity = identitiesByRepository[key] {
                                if let available = teamsByRepository[key] {
                                    if available.isEmpty {
                                        SettingsSearchableText("No teams you belong to can request reviews from this repository.")
                                            .font(AppTypography.font(.caption))
                                            .foregroundStyle(.secondary)
                                    } else if teams.isEmpty {
                                        SettingsSearchableText("No teams match this filter.")
                                            .font(AppTypography.font(.caption))
                                            .foregroundStyle(.secondary)
                                    } else {
                                        ForEach(teams, id: \.path) { team in
                                            SettingsToggle("\(team.name) · \(team.path)", isOn: binding(for: team, repository: repository))
                                                .toggleStyle(.checkbox)
                                                .accessibilityIdentifier("watch-team|\(repository.repoPath)|\(team.path)")
                                        }
                                        HStack(spacing: 8) {
                                            SettingsButton("All") { setAll(available, selected: true, repository: repository) }
                                                .controlSize(.mini)
                                            SettingsButton("None") { setAll(available, selected: false, repository: repository) }
                                                .controlSize(.mini)
                                            SettingsSearchableText("\(selectedByRepository[key, default: []].count) selected for this repository")
                                                .font(AppTypography.font(.caption))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                } else if failedTeamLoads.contains(key) {
                                    SettingsSearchableText("Could not load teams for this repository. Refresh teams to try again.")
                                        .font(AppTypography.font(.caption))
                                        .foregroundStyle(Color.appWarning)
                                } else {
                                    ProgressView("Loading repository teams…").controlSize(.small)
                                }
                                SettingsSearchableText("GitHub account: \(identity.login)")
                                    .font(AppTypography.font(.caption2))
                                    .foregroundStyle(.secondary)
                            } else if failedTeamLoads.contains(key) {
                                SettingsSearchableText("Could not determine the GitHub account for this repository. Refresh teams to try again.")
                                    .font(AppTypography.font(.caption))
                                    .foregroundStyle(Color.appWarning)
                            } else {
                                ProgressView("Loading repository identity…").controlSize(.small)
                            }
                        }
                        .padding(.top, 5)
                        .accessibilityIdentifier("watch-repository-teams-\(repository.repoPath)")
                    }
                }
            }
        }
        .onAppear { reload(); Task { await refreshRepositoryTeams() } }
    }

    private func filteredTeams(for repository: ConfiguredRepository) -> [GitHubTeam] {
        guard let teams = teamsByRepository[repository.repoPath.lowercased()] else { return [] }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty,
              !repository.displayName.localizedCaseInsensitiveContains(query),
              !repository.repoPath.localizedCaseInsensitiveContains(query) else { return teams }
        return teams.filter { $0.name.localizedCaseInsensitiveContains(query) || $0.path.localizedCaseInsensitiveContains(query) }
    }

    private func matchesSearch(_ repository: ConfiguredRepository, teams: [GitHubTeam]) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        return repository.displayName.localizedCaseInsensitiveContains(query)
            || repository.repoPath.localizedCaseInsensitiveContains(query)
            || !teams.isEmpty
    }

    private func binding(for team: GitHubTeam, repository: ConfiguredRepository) -> Binding<Bool> {
        let repoPath = repository.repoPath.lowercased()
        return Binding(
            get: { selectedByRepository[repoPath, default: []].contains(team.path.lowercased()) },
            set: { on in
                guard let identity = identitiesByRepository[repoPath] else { return }
                NeedsMeSettings.setSelected(team.path, on, identity: identity, repoPath: repository.repoPath)
                selectedByRepository[repoPath] = NeedsMeSettings.selectedTeams(for: identity, repoPath: repository.repoPath)
            }
        )
    }

    private func setAll(_ teams: [GitHubTeam], selected shouldSelect: Bool, repository: ConfiguredRepository) {
        let repoPath = repository.repoPath.lowercased()
        guard let identity = identitiesByRepository[repoPath] else { return }
        let selected = shouldSelect ? Set(teams.map { $0.path.lowercased() }) : []
        NeedsMeSettings.setSelected(selected, identity: identity, repoPath: repository.repoPath)
        selectedByRepository[repoPath] = NeedsMeSettings.selectedTeams(for: identity, repoPath: repository.repoPath)
    }

    private func reload() {
        let repositories = configStore.enabledRepositories.filter { $0.serviceType == .github }
        selectedByRepository = Dictionary(repositories.compactMap { repository in
            let key = repository.repoPath.lowercased()
            guard let identity = identitiesByRepository[key] else { return nil }
            return (key, NeedsMeSettings.selectedTeams(for: identity, repoPath: repository.repoPath))
        }, uniquingKeysWith: { _, latest in latest })
    }

    private func refresh() async {
        isRefreshing = true
        defer { isRefreshing = false }
        await refreshRepositoryTeams(forceIdentityRefresh: true)
    }

    private func refreshRepositoryTeams(forceIdentityRefresh: Bool = false) async {
        isRefreshing = true
        defer { isRefreshing = false }
        let repositories = configStore.enabledRepositories.filter { $0.serviceType == .github }
        var fetched: [String: [GitHubTeam]] = [:]
        var identities: [String: GitHubIdentity] = [:]
        var failed = Set<String>()
        for repository in repositories {
            let key = repository.repoPath.lowercased()
            let identity = forceIdentityRefresh
                ? await GitHubIdentityStore.refresh(repoPath: repository.repoPath)
                : await GitHubIdentityStore.currentOrRefresh(repoPath: repository.repoPath)
            guard let identity else {
                failed.insert(key)
                continue
            }
            identities[key] = identity
            guard let teams = await GitHubIdentityStore.repositoryTeams(repoPath: repository.repoPath, identity: identity) else {
                failed.insert(key)
                continue
            }
            fetched[key] = teams
        }
        if failed.isEmpty {
            NeedsMeSettings.migrateLegacySelection(to: fetched, identities: identities)
        }
        identitiesByRepository = identities
        teamsByRepository = fetched
        failedTeamLoads = failed
        reload()
    }
}

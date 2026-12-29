import Foundation

/// App-wide constants for consistency and maintainability
enum Constants {

    // MARK: - Time Intervals

    /// Seconds in one minute
    static let secondsPerMinute: TimeInterval = 60

    /// Seconds in one hour
    static let secondsPerHour: TimeInterval = 3600

    /// Seconds in one day
    static let secondsPerDay: TimeInterval = 86400

    /// Default cache staleness threshold (5 minutes)
    static let defaultCacheMaxAge: TimeInterval = 300

    // MARK: - Pagination

    /// Default page size for API queries
    static let defaultPageSize: Int = 50

    /// Threshold for triggering infinite scroll load (items from end)
    static let loadMoreThreshold: Int = 30

    // MARK: - Text Formatting

    /// Maximum length for truncated descriptions
    static let maxDescriptionLength: Int = 150

    // MARK: - Batch Review

    /// UserDefaults key for batch review concurrency setting
    static let batchReviewConcurrencyKey = "batchReviewConcurrency"

    /// Default concurrent reviews (when setting not configured)
    static let defaultBatchReviewConcurrency: Int = 2

    /// Minimum concurrent reviews
    static let minBatchReviewConcurrency: Int = 1

    /// Maximum concurrent reviews
    static let maxBatchReviewConcurrency: Int = 5

    // MARK: - Multi-Agent Review




}

// MARK: - Batch Review Settings

/// Accessor for batch review concurrency setting
enum BatchReviewSettings {
    static var concurrency: Int {
        get {
            let stored = UserDefaults.standard.integer(forKey: Constants.batchReviewConcurrencyKey)
            if stored == 0 {
                return Constants.defaultBatchReviewConcurrency
            }
            return min(max(stored, Constants.minBatchReviewConcurrency), Constants.maxBatchReviewConcurrency)
        }
        set {
            let clamped = min(max(newValue, Constants.minBatchReviewConcurrency), Constants.maxBatchReviewConcurrency)
            UserDefaults.standard.set(clamped, forKey: Constants.batchReviewConcurrencyKey)
        }
    }

    /// Per-repository cap, falling back to the app-wide overall limit.
    static func concurrency(for repository: ConfiguredRepository?) -> Int {
        guard let override = repository?.batchReviewConcurrencyOverride else { return concurrency }
        return min(max(override, Constants.minBatchReviewConcurrency), Constants.maxBatchReviewConcurrency)
    }
}

// MARK: - Multi-Agent Review Settings

/// Accessor for multi-agent review size threshold setting
// MARK: - Review Worktree Settings

/// User-facing switches for the review worktree pool
enum ReviewWorktreeSettings {
    private static let useWorktreesKey = "review.worktrees.enabled"
    private static let freshNextKey = "review.worktrees.freshNext"

    /// Use local worktrees when a repository has a local clone configured (default on)
    static var useWorktrees: Bool {
        get { UserDefaults.standard.object(forKey: useWorktreesKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: useWorktreesKey) }
    }

    /// One-shot: recreate the slot for the next review, then clear the flag
    static var recreateForNextReview: Bool {
        get { UserDefaults.standard.bool(forKey: freshNextKey) }
        set { UserDefaults.standard.set(newValue, forKey: freshNextKey) }
    }

    /// Read and clear the one-shot flag
    static func consumeRecreateFlag() -> Bool {
        let value = recreateForNextReview
        if value { recreateForNextReview = false }
        return value
    }
}

// MARK: - Review Models

/// Which model each part of a review runs on, stored separately for each provider. An empty
/// string means "inherit the CLI default", i.e. no --model flag is passed.
enum ReviewModelSettings {
    private static let agentModelsKey = "review.models.agents"
    private static let singlePassKey = "review.models.singlePass"
    private static let dedupKey = "review.models.dedup"

    static let inherit = ""

    /// Aliases the Claude Code CLI understands, most capable first, plus the inherit option.
    /// The CLI documents these as aliases for the latest model of each family and also accepts a
    /// full name such as claude-fable-5, which can be typed into the per-area field if a run has
    /// to be pinned to one exact model.
    static let choices: [(id: String, label: String)] =
        ClaudeCodeProvider().modelCatalog.choices.map { ($0.id, $0.label) }

    /// Codex accepts a model id with `codex exec --model`. Keep this list intentionally small
    /// and current; a person can still use the CLI default when their account offers another
    /// model. These are not Claude aliases and must never share their saved settings.
    static let codexChoices: [(id: String, label: String)] =
        CodexProvider().modelCatalog.choices.map { ($0.id, $0.label) }

    static func choices(for provider: PRReviewProviderType, including savedModel: String? = nil,
                        defaults: UserDefaults = .standard) -> [ReviewProviderModelChoice] {
        let catalog = PRReviewProviderRegistry.make(type: provider).modelCatalog.choices
        let custom = ReviewCustomModels.entries(for: provider, defaults: defaults)
            .filter { entry in !catalog.contains { $0.id == entry.id } }
            .map { ReviewProviderModelChoice($0.id, $0.displayLabel) }
        let choices = catalog + custom
        guard let savedModel, !choices.contains(where: { $0.id == savedModel }) else { return choices }
        return [ReviewProviderModelChoice(savedModel, "Saved model not in current catalog: \(savedModel)")] + choices
    }

    /// Every area names its model, so a review never depends on what a Claude configuration
    /// happens to declare. Inheriting was the old default and is still selectable, but it made
    /// the same review run on different models depending on which configuration it used.
    /// Reasoning-heavy areas get the strongest model; pattern work goes to cheaper ones.
    static let defaultAgentModels = ClaudeCodeProvider().modelCatalog.defaultAgentModels

    /// Model for one focus-area agent
    static func model(for area: ReviewFocusArea, provider: PRReviewProviderType = .claudeCode) -> String {
        let stored = UserDefaults.standard.dictionary(forKey: agentModelsKey(for: provider)) as? [String: String]
        return stored?[area.rawValue] ?? defaultAgentModel(for: area, provider: provider)
    }

    static func setModel(_ model: String, for area: ReviewFocusArea, provider: PRReviewProviderType = .claudeCode) {
        var stored = (UserDefaults.standard.dictionary(forKey: agentModelsKey(for: provider)) as? [String: String]) ?? [:]
        stored[area.rawValue] = model
        UserDefaults.standard.set(stored, forKey: agentModelsKey(for: provider))
    }

    /// Forget every per-agent choice and return to the defaults above
    static func resetAgentModels(provider: PRReviewProviderType = .claudeCode) {
        UserDefaults.standard.removeObject(forKey: agentModelsKey(for: provider))
    }

    /// Model for the single-pass strategy. It reviews the whole pull request alone, so it gets
    /// the strongest model by default rather than inheriting one.
    static func singlePassModel(for provider: PRReviewProviderType = .claudeCode) -> String {
        UserDefaults.standard.string(forKey: singlePassKey(for: provider)) ?? defaultSinglePassModel(for: provider)
    }

    static func setSinglePassModel(_ model: String, provider: PRReviewProviderType = .claudeCode) {
        UserDefaults.standard.set(model, forKey: singlePassKey(for: provider))
    }

    static var singlePassModel: String {
        get { singlePassModel(for: .claudeCode) }
        set { setSinglePassModel(newValue, provider: .claudeCode) }
    }

    /// Model for the final duplicate check. Each provider has its own saved choice because a
    /// Claude alias is not a valid Codex model id (and custom commands own model selection).
    static func dedupModel(for provider: PRReviewProviderType = .claudeCode) -> String {
        let key = provider == .claudeCode ? dedupKey : "\(dedupKey).\(provider.rawValue)"
        return UserDefaults.standard.string(forKey: key)
            ?? PRReviewProviderRegistry.make(type: provider).modelCatalog.defaultDeduplicationModel
    }

    static func setDedupModel(_ model: String, provider: PRReviewProviderType = .claudeCode) {
        let key = provider == .claudeCode ? dedupKey : "\(dedupKey).\(provider.rawValue)"
        UserDefaults.standard.set(model, forKey: key)
    }

    /// Compatibility shorthand for the legacy Claude setting.
    static var dedupModel: String {
        get { dedupModel(for: .claudeCode) }
        set { setDedupModel(newValue, provider: .claudeCode) }
    }

    /// Display label for a stored value
    static func label(for model: String, provider: PRReviewProviderType = .claudeCode) -> String {
        choices(for: provider, including: model).first { $0.id == model }?.label ?? model
    }

    /// nil when the CLI default should be used
    static func flagValue(_ model: String) -> String? {
        model.isEmpty ? nil : model
    }

    private static func agentModelsKey(for provider: PRReviewProviderType) -> String {
        provider == .claudeCode ? agentModelsKey : "\(agentModelsKey).\(provider.rawValue)"
    }

    private static func singlePassKey(for provider: PRReviewProviderType) -> String {
        provider == .claudeCode ? singlePassKey : "\(singlePassKey).\(provider.rawValue)"
    }

    private static func defaultSinglePassModel(for provider: PRReviewProviderType) -> String {
        PRReviewProviderRegistry.make(type: provider).modelCatalog.defaultSinglePassModel
    }

    private static func defaultAgentModel(for area: ReviewFocusArea, provider: PRReviewProviderType) -> String {
        PRReviewProviderRegistry.make(type: provider).modelCatalog.defaultAgentModels[area] ?? inherit
    }
}

// MARK: - Review Context

/// How much of the PR the app reads on the agents' behalf before they start
enum ReviewContextSettings {
    private static let inlineFilesKey = "review.context.inlineChangedFiles"

    /// Total characters of changed-file contents pasted into every agent prompt
    static let inlineFilesBudget = 150_000
    /// A single file above this size is left on disk regardless of budget
    static let perFileLimit = 60_000

    /// Paste the full post-change contents of changed files into the prompt (default on).
    /// Saves one model turn per file per agent; above the budget agents read for themselves.
    static var inlineChangedFiles: Bool {
        get { UserDefaults.standard.object(forKey: inlineFilesKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: inlineFilesKey) }
    }

    private static let readDescriptionKey = "review.context.readDescription"

    /// Give agents the PR description with its screenshots and video frames (default on).
    /// Agents cannot fetch them: the app downloads the media before the review starts.
    static var readDescription: Bool {
        get { UserDefaults.standard.object(forKey: readDescriptionKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: readDescriptionKey) }
    }

    /// The app-wide setting, unless the repository overrides it
    static func readsDescription(for guidance: RepositoryReviewGuidance?) -> Bool {
        guidance?.readDescription ?? readDescription
    }

    private static let readStackedPRsKey = "review.context.readStackedPRs"

    /// Give agents the diffs of the open PRs directly below and above in the stack (default on)
    static var readStackedPRs: Bool {
        get { UserDefaults.standard.object(forKey: readStackedPRsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: readStackedPRsKey) }
    }

    static func readsStackedPRs(for guidance: RepositoryReviewGuidance?) -> Bool {
        guidance?.readStackedPRs ?? readStackedPRs
    }
}

// MARK: - Review Effort

/// Reasoning effort derived directly from the review plan. Providers map it to their own
/// option (`--effort` for Claude Code, `model_reasoning_effort` for Codex); empty means their
/// CLI default only when an explicit preset, repository or one-off override requests it.
enum ReviewEffortSettings {
    static let inherit = ""
    /// Levels the CLI accepts, weakest first, plus the inherit option.
    ///
    /// `--effort` takes low, medium, high, xhigh and max. Which of them a model supports
    /// varies, and the CLI says so when one is not available. The app does not interpret the
    /// levels: the chosen id is passed straight through, and `inherit` sends no flag at all.
    /// `ultracode` is deliberately absent, because it asks for xhigh plus a different way of
    /// working, which is more than an effort choice.
    static let choices: [(id: String, label: String)] = [
        (inherit, "CLI default"),
        ("low", "Low"),
        ("medium", "Medium"),
        ("high", "High"),
        ("xhigh", "Extra high"),
        ("max", "Max")
    ]

    /// What the levels mean, for the help text beside every effort control. The CLI documents
    /// the list but not the levels, so this says only what is true.
    static let explanation = "Passed to providers that support reasoning effort (`--effort` for Claude Code), weakest first: Low, Medium, "
        + "High, Extra high, Max. A higher level thinks for longer and costs more. Which "
        + "levels a model supports varies, and the provider reports one it cannot use. CLI "
        + "default sends no flag."

    /// The plan's public level is exactly the Claude effort sent by default. The plan still
    /// separately decides agent groups and tool budgets from PR size.
    static func effort(for tier: ReviewTier) -> String {
        switch tier {
        case .quick: "low"
        case .standard: "medium"
        case .large: "high"
        case .extraLarge: "xhigh"
        }
    }

    /// The effort a review runs at, narrowest choice first: the one made when starting it, then
    /// the repository's, then the preset's, then the plan's direct Claude-effort mapping.
    static func effort(
        for tier: ReviewTier,
        repoPath: String?,
        reviewOverride: String? = nil,
        presetEffort: String? = nil
    ) -> String {
        effort(
            reviewOverride: reviewOverride,
            repositoryEffort: RepositoryOverrideIndex.overrides(forRepoPath: repoPath).reviewEffort,
            presetEffort: presetEffort,
            tierEffort: effort(for: tier)
        )
    }

    /// Pure form, so the precedence can be tested without saved settings.
    static func effort(
        reviewOverride: String?,
        repositoryEffort: String?,
        presetEffort: String?,
        tierEffort: String
    ) -> String {
        reviewOverride ?? repositoryEffort ?? presetEffort ?? tierEffort
    }

    static func label(for effort: String) -> String {
        choices.first { $0.id == effort }?.label ?? effort
    }

    /// nil when the CLI default should be used
    static func flagValue(_ effort: String) -> String? {
        effort.isEmpty ? nil : effort
    }
}

// MARK: - Agent Context

/// Which instruction files an agent loads on every turn
enum InstructionFileScope: String, CaseIterable, Identifiable, Codable, Sendable {
    /// No CLAUDE.md at all: cheapest, no repo conventions
    case none
    /// The repository's own CLAUDE.md and .claude rules (default)
    case project
    /// Repository plus the user's personal ~/.claude files
    case projectAndUser

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: "None"
        case .project: "Repository only"
        case .projectAndUser: "Repository + personal"
        }
    }

    /// Value for `--setting-sources`; user settings also carry the user's MCP servers. The
    /// `project` and `local` sources are never loaded: they are `.claude/settings*.json` in the
    /// checkout, which the PR author controls, and print mode runs their hooks and applies their
    /// `env` without a trust prompt.
    var settingSources: String {
        switch self {
        case .none, .project: ""
        case .projectAndUser: "user"
        }
    }

    /// Whether the checkout's CLAUDE.md, .claude/CLAUDE.md, .claude/rules and CLAUDE.local.md load
    var loadsRepositoryInstructions: Bool { self != .none }
}

/// Files a coding agent reads as instructions from its working directory
enum RepositoryInstructionFiles {
    private static let names: Set<String> = ["claude.md", "claude.local.md", "agents.md", "agents.override.md"]

    /// An instruction file in any folder, or anything under a `.claude` folder (rules, settings,
    /// commands). Compared without case, as the default macOS file system opens them.
    static func contains(_ path: String) -> Bool {
        let components = path.lowercased().split(separator: "/")
        guard let last = components.last else { return false }
        return names.contains(String(last)) || components.dropLast().contains(".claude")
    }

    /// Claude Code follows imports this many files deep; one more here costs nothing
    static let maxImportDepth = 5
    static let maxImportedFiles = 200

    private static let importPattern = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_@])@((?:\\ |[^\s\\`"'<>()\[\]{},;])+)"#)

    /// Repository paths that `text` may import with `@path`. Claude Code resolves a path from the
    /// importing file's folder and skips code spans; this also resolves from the repository root
    /// and reads code spans, because a path too many only costs a run its instructions when the
    /// PR changes that very file. Paths outside the repository are left out.
    static func importedPaths(in text: String, of file: String) -> Set<String> {
        let folder = file.split(separator: "/").dropLast().map(String.init)
        var paths: Set<String> = []
        for match in importPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range(at: 1), in: text) else { continue }
            var path = String(text[range]).replacing("\\ ", with: " ")
            while let last = path.last, ".,:;!?*".contains(last) { path.removeLast() }
            guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("~"), !path.contains("://") else { continue }
            for base in [folder, []] {
                if let resolved = resolve(path, from: base) { paths.insert(resolved) }
            }
        }
        return paths
    }

    private static func resolve(_ path: String, from folder: [String]) -> String? {
        var components = folder
        for component in path.split(separator: "/") where component != "." {
            if component == ".." {
                guard !components.isEmpty else { return nil }
                components.removeLast()
            } else {
                components.append(String(component))
            }
        }
        return components.isEmpty ? nil : components.joined(separator: "/")
    }

    /// Every file that `roots` import, directly or through another import. `read` answers with a
    /// file's text, or nil when there is no such file.
    static func importedFiles(from roots: [String], read: (String) async -> String?) async -> Set<String> {
        var imported: Set<String> = []
        var visited = Set(roots)
        var level = roots
        for _ in 0..<maxImportDepth where !level.isEmpty {
            var next: [String] = []
            for file in level {
                guard visited.count <= maxImportedFiles, let text = await read(file) else { continue }
                for path in importedPaths(in: text, of: file).sorted() where visited.insert(path).inserted {
                    imported.insert(path)
                    next.append(path)
                }
            }
            level = next
        }
        return imported
    }
}

/// A resolved Agent Context: app setting or a repository's override, passed to every Claude process of one review
struct ReviewAgentContextConfiguration: Equatable, Sendable {
    var scope: InstructionFileScope
    var loadMCP: Bool
    var restrictTools: Bool
    /// Set for a run whose PR adds, edits or deletes instruction files. The checkout holds the PR's
    /// version, so loading them would let the PR author instruct its own reviewer.
    var skipsRepositoryInstructions = false

    var cliArguments: [String] {
        ReviewAgentContextSettings.arguments(scope: scope, loadMCP: loadMCP, restrictTools: restrictTools,
                                             skipRepositoryInstructions: skipsRepositoryInstructions)
    }
    var summary: String {
        ReviewAgentContextSettings.summary(scope: scope, loadMCP: loadMCP, restrictTools: restrictTools)
            + (skipsRepositoryInstructions ? " · repository instructions skipped" : "")
    }
}

/// What every agent turn carries besides the prompt. Measured on a real worktree: all of it costs
/// about 27k tokens per turn, repository-only instructions with no MCP and four tools about 19k,
/// and nothing at all about 5k.
enum ReviewAgentContextSettings {
    private static let scopeKey = "review.context.instructionFiles"
    private static let mcpKey = "review.context.loadMCP"
    private static let toolsKey = "review.context.restrictTools"

    /// Tools a reviewer needs; Task and WebFetch are left out unless restriction is off
    static let reviewerTools = ["Bash", "Read", "Grep", "Glob"]

    static var instructionFiles: InstructionFileScope {
        get { UserDefaults.standard.string(forKey: scopeKey).flatMap(InstructionFileScope.init) ?? .project }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: scopeKey) }
    }

    /// Load the user's MCP servers (swift-lsp and friends); off by default, their schemas cost tokens every turn
    static var loadMCPServers: Bool {
        get { UserDefaults.standard.object(forKey: mcpKey) as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: mcpKey) }
    }

    /// Limit built-in tools to the reviewer set. Default on, and only an explicit choice is
    /// stored: off also pre-approves WebFetch and Task, a way for PR text to send data out.
    static var restrictTools: Bool {
        get { UserDefaults.standard.object(forKey: toolsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: toolsKey) }
    }

    static func reset() {
        for key in [scopeKey, mcpKey, toolsKey] { UserDefaults.standard.removeObject(forKey: key) }
    }

    /// CLI flags for the current settings
    static var cliArguments: [String] {
        arguments(scope: instructionFiles, loadMCP: loadMCPServers, restrictTools: restrictTools)
    }

    /// The app-wide settings, with a repository's overrides applied where it has any
    static func configuration(for guidance: RepositoryReviewGuidance? = nil) -> ReviewAgentContextConfiguration {
        ReviewAgentContextConfiguration(
            scope: guidance?.instructionFiles ?? instructionFiles,
            loadMCP: guidance?.loadMCPServers ?? loadMCPServers,
            restrictTools: guidance?.restrictTools ?? restrictTools
        )
    }

    /// Loads instruction files from `--add-dir` directories, which is how the repository's
    /// CLAUDE.md reaches the agent without the `project` setting source. Passed as `--settings`
    /// so the provider's arguments carry it and no shared environment code has to.
    static let repositoryInstructionSettings = #"{"env":{"CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD":"1"}}"#

    /// Review processes run none of the user's hooks and neither read nor write auto memory, in
    /// every scope. Measured with CLI 2.1: auto memory loads even with no setting sources, and the
    /// personal scope runs the user's SessionStart hooks. "Open in Terminal" keeps both.
    static let reviewSessionSettings = #"{"disableAllHooks":true,"autoMemoryEnabled":false}"#
    static let repositoryReviewSettings = #"{"env":{"CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD":"1"},"#
        + #""disableAllHooks":true,"autoMemoryEnabled":false}"#

    /// Pure form, for tests
    static func arguments(scope: InstructionFileScope, loadMCP: Bool, restrictTools: Bool,
                          skipRepositoryInstructions: Bool = false) -> [String] {
        var args = ["--setting-sources", scope.settingSources]
        // "." is the process's working directory: the worktree, or the staged context folder
        if scope.loadsRepositoryInstructions && !skipRepositoryInstructions {
            args += ["--add-dir", ".", "--settings", repositoryReviewSettings]
        } else {
            args += ["--settings", reviewSessionSettings]
        }
        if !loadMCP { args.append("--strict-mcp-config") }
        if restrictTools { args += ["--tools", reviewerTools.joined(separator: ",")] }
        return args
    }

    /// "Repository only instructions · no MCP · tools Bash, Read, Grep, Glob"
    static var summary: String {
        summary(scope: instructionFiles, loadMCP: loadMCPServers, restrictTools: restrictTools)
    }

    static func summary(scope: InstructionFileScope, loadMCP: Bool, restrictTools: Bool) -> String {
        [
            "\(scope.label) instructions",
            loadMCP ? "MCP servers on" : "no MCP",
            restrictTools ? "tools \(reviewerTools.joined(separator: ", "))" : "all tools, web access"
        ].joined(separator: " · ")
    }
}

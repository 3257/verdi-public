import Foundation

// MARK: - PR Review Provider Protocol

/// Protocol defining the interface for PR review providers
/// Sendable: providers are value types handed to concurrent agent tasks
protocol PRReviewProvider: Sendable {
    /// Whether this provider reaches its model through a local CLI or an HTTP API.
    var transport: ReviewProviderTransport { get }

    /// Features the shared settings and execution layers may safely expose.
    var capabilities: ReviewProviderCapabilities { get }

    /// Provider-scoped configuration resolved from app or repository settings.
    var configuration: PRReviewProviderConfiguration { get }

    /// Models, defaults and pricing behavior exposed to shared review settings.
    var modelCatalog: ReviewProviderModelCatalog { get }

    /// Stable provider identity; configuration, models and presets must not borrow another
    /// provider's saved choices.
    var type: PRReviewProviderType { get }
    /// Display name for the provider
    var name: String { get }

    /// Icon name (SF Symbol) for the provider
    var icon: String { get }

    /// Description of the provider
    var description: String { get }

    /// Check if the provider's CLI tool is available
    var isAvailable: Bool { get }

    /// Provider-owned readiness hint for setup surfaces. It describes presence/status, never
    /// exposes credentials or configuration contents.
    var setupStatus: ReviewProviderSetupStatus { get }

    /// Provider-owned, user-invoked setup instructions. Commands are copied, never executed by Verdi.
    var setupGuide: ReviewProviderSetupGuide { get }

    /// Build a transport-neutral invocation for the shared functionality layer.
    func makeInvocation(
        request: ReviewProviderRequest,
        executablePath: URL?,
        workingDirectory: URL?,
        repoPath: String?
    ) -> Result<ReviewProviderInvocation, Error>

    /// Provider-specific setup lines for review logs, without switching on concrete types.
    func reviewEnvironmentSummaries(repoPath: String, agentContext: ReviewAgentContextConfiguration) -> [String]
    /// Resolve the instruction scope for a run, disclosing provider limitations as a warning.
    func resolvedAgentContext(_ configuration: ReviewAgentContextConfiguration) -> (configuration: ReviewAgentContextConfiguration, warning: String?)
    /// Provider-owned lighter alternatives, only for explicit model availability failures.
    func fallbackModels(for request: ReviewProviderRequest, after error: Error) -> [String]
    /// Safe model identity for retry notices; never include raw errors or configuration contents.
    func fallbackSourceLabel(for request: ReviewProviderRequest, after error: Error) -> String
    /// Whether the provider reads repository instruction files from its working directory on its
    /// own, so Verdi cannot leave them out when a PR edits them.
    var loadsRepositoryInstructionsItself: Bool { get }
}

extension PRReviewProvider {
    var loadsRepositoryInstructionsItself: Bool { false }
    var setupGuide: ReviewProviderSetupGuide { .empty }
    func fallbackModels(for request: ReviewProviderRequest, after error: Error) -> [String] { [] }
    func fallbackSourceLabel(for request: ReviewProviderRequest, after error: Error) -> String {
        request.model.flatMap { $0.isEmpty ? nil : $0 } ?? "CLI default"
    }
    func resolvedAgentContext(_ configuration: ReviewAgentContextConfiguration) -> (configuration: ReviewAgentContextConfiguration, warning: String?) {
        (configuration, nil)
    }
    var setupStatus: ReviewProviderSetupStatus {
        guard isAvailable else { return .unavailable("Provider executable is not available.") }
        return .needsConfiguration("Provider is installed. Verify its account or API credentials in its settings.")
    }
}

/// CLI-specific functionality. API providers conform only to `PRReviewProvider` and build an
/// HTTP invocation directly, so they never need to implement unused argument-building methods.
protocol CLIReviewProvider: PRReviewProvider {
    /// The executable name to look for
    var executableName: String { get }

    /// How the CLI writes its output; drives live progress parsing
    var outputFormat: ProviderOutputFormat { get }

    /// Build the command arguments for reviewing a PR
    func buildArguments(prURL: URL, prompt: String) -> [String]
    func buildArguments(prURL: URL, prompt: String, model: String?) -> [String]
    func buildArguments(prURL: URL, prompt: String, model: String?, effort: String?) -> [String]
    func buildArguments(prURL: URL, prompt: String, model: String?, effort: String?, agentContext: ReviewAgentContextConfiguration) -> [String]

    /// Build arguments for a follow-up that resumes a provider session, when supported.
    func buildResumeArguments(sessionId: String, prompt: String, model: String?, effort: String?, agentContext: ReviewAgentContextConfiguration) -> [String]

    /// Build arguments for a follow-up in a copy of a provider session, leaving the original as it was
    func buildForkArguments(sessionId: String, prompt: String, model: String?, effort: String?,
                            agentContext: ReviewAgentContextConfiguration) -> [String]

    /// Build arguments for the small, read-only duplicate-classification pass.
    func buildDeduplicationArguments(prompt: String, model: String?) -> [String]

    /// Arguments for an interactive session that the user drives in a terminal. With a session
    /// id, the session continues a copy of that saved session and leaves the original unchanged.
    /// The caller appends an opening prompt, if any, as the last argument.
    /// Nil when Verdi does not know an interactive mode for this CLI.
    func buildInteractiveArguments(forkingSessionId sessionId: String?) -> [String]?

    /// The same, continuing with the model and effort the review ran with. Without them a fork
    /// starts on the CLI's own defaults, not the reviewing agent's. A CLI that cannot set them on
    /// an interactive session ignores them.
    func buildInteractiveArguments(forkingSessionId sessionId: String?, model: String?, effort: String?) -> [String]?

    /// The same for a session that must not load the checkout's instruction files, as when the
    /// PR changes them. Nil when the CLI has no way to leave them out.
    func buildInteractiveArgumentsWithoutRepositoryInstructions(
        forkingSessionId sessionId: String?, model: String?, effort: String?) -> [String]?

    /// Return an explanation when this CLI cannot faithfully enforce the requested review context.
    func agentContextValidationIssue(for configuration: ReviewAgentContextConfiguration) -> ReviewAgentContextValidationIssue?

    /// Whether the process is handed the repository's GitHub token as `GH_TOKEN`. An agent reads
    /// PR text that can instruct it, and any process can print its own environment, so an agent
    /// gets no token; the app stages everything a review needs from GitHub.
    var receivesGitHubToken: Bool { get }
}

extension CLIReviewProvider {
    func buildInteractiveArguments(forkingSessionId sessionId: String?, model: String?, effort: String?) -> [String]? {
        buildInteractiveArguments(forkingSessionId: sessionId)
    }

    func buildInteractiveArgumentsWithoutRepositoryInstructions(
        forkingSessionId sessionId: String?, model: String?, effort: String?) -> [String]? { nil }

    var type: PRReviewProviderType { .custom }
    /// Providers print the finished review as plain text unless they say otherwise
    var outputFormat: ProviderOutputFormat { .plainText }
    var receivesGitHubToken: Bool { false }

    func agentContextValidationIssue(for configuration: ReviewAgentContextConfiguration) -> ReviewAgentContextValidationIssue? { nil }

    /// Default: the model is not configurable
    func buildArguments(prURL: URL, prompt: String, model: String?) -> [String] {
        buildArguments(prURL: prURL, prompt: prompt)
    }

    /// Default: effort is not configurable either
    func buildArguments(prURL: URL, prompt: String, model: String?, effort: String?) -> [String] {
        buildArguments(prURL: prURL, prompt: prompt, model: model)
    }

    /// Default: the Agent Context is a Claude Code concept; others ignore it
    func buildArguments(prURL: URL, prompt: String, model: String?, effort: String?, agentContext: ReviewAgentContextConfiguration) -> [String] {
        buildArguments(prURL: prURL, prompt: prompt, model: model, effort: effort)
    }

    func buildResumeArguments(sessionId: String, prompt: String, model: String?, effort: String?, agentContext: ReviewAgentContextConfiguration) -> [String] {
        buildArguments(prURL: URL(string: "about:blank")!, prompt: prompt, model: model, effort: effort, agentContext: agentContext)
    }

    /// Default: no session copies, so the follow-up continues the session itself
    func buildForkArguments(sessionId: String, prompt: String, model: String?, effort: String?,
                            agentContext: ReviewAgentContextConfiguration) -> [String] {
        buildResumeArguments(sessionId: sessionId, prompt: prompt, model: model, effort: effort,
                             agentContext: agentContext)
    }

    func buildDeduplicationArguments(prompt: String, model: String?) -> [String] {
        buildArguments(prURL: URL(string: "about:blank")!, prompt: prompt, model: model)
    }

    func buildInteractiveArguments(forkingSessionId sessionId: String?) -> [String]? { nil }
}

/// Shape of a provider's stdout
enum ProviderOutputFormat: Equatable, Sendable {
    /// The whole review arrives as text, usually only when the process exits
    case plainText
    /// Claude Code `--output-format stream-json`: one JSON event per line while the model works
    case claudeStreamJSON
    /// Codex `exec --json`: one JSON event per line while the model works
    case codexJSONL
}

// MARK: - Provider Type Enum

/// Available PR review provider types
enum PRReviewProviderType: String, CaseIterable, Identifiable, Codable, Sendable {
    case claudeCode = "claude_code"
    case codex = "codex"
    case custom = "custom"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex CLI"
        case .custom: return "Custom Command"
        }
    }

    var icon: String {
        switch self {
        case .claudeCode: return "brain.head.profile"
        case .codex: return "terminal"
        case .custom: return "command"
        }
    }

    var description: String {
        switch self {
        case .claudeCode: return "Anthropic's Claude Code CLI"
        case .codex: return "OpenAI Codex CLI"
        case .custom: return "User-defined command"
        }
    }
}

// MARK: - Shared output normalization

/// Text written by a provider while it reads the request is progress, never review prose.
enum ReviewProviderOutputText {
    private static let progressLines: Set<String> = [
        "reading additional input from stdin",
        "reading additional input from stdin..."
    ]

    static func isProgressLine(_ text: String) -> Bool {
        let normalized = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .lowercased()
        return progressLines.contains(normalized)
    }

    /// Preserve final review prose while removing whole-line transport status messages.
    static func persistedReviewContent(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !isProgressLine(String($0)) }
            .joined(separator: "\n")
    }
}

/// One tool invocation reported by the reviewer, reduced to what a person wants to read
struct ReviewToolCall: Equatable, Sendable {
    /// Tool name as reported, e.g. "Bash", "Read", "Grep"
    let name: String
    /// Human-readable summary, e.g. "gh pr diff 9863" or "Read Sources/App.swift"
    let summary: String

    /// Whether this call read a file (used for the "files read" counter)
    var isFileRead: Bool {
        name == "Read"
    }
}

/// Parses Claude Code `--output-format stream-json` output line by line.
///
/// Feed raw stdout chunks with `feed(_:)`; complete lines are parsed into items, partial
/// lines are buffered until the next chunk. Anything that isn't a JSON event is passed
/// through as text so nothing is lost if the CLI prints something unexpected.
// MARK: - Provider Manager

/// The non-UI provider selection rules shared by review execution and subprocess environment setup.
/// Repository overrides are kept in `RepositoryOverrideIndex` so background work never needs to
/// hop to the main actor just to resolve which CLI should run.
enum PRReviewProviderSettings {
    static let selectedProviderKey = "prReview.provider.selected"

    static func appDefaultType(defaults: UserDefaults = .standard) -> PRReviewProviderType {
        defaults.string(forKey: selectedProviderKey)
            .flatMap(PRReviewProviderType.init(rawValue:)) ?? .claudeCode
    }

    static func resolvedType(forRepoPath repoPath: String?, defaults: UserDefaults = .standard) -> PRReviewProviderType {
        RepositoryOverrideIndex.overrides(forRepoPath: repoPath).reviewProvider ?? appDefaultType(defaults: defaults)
    }

    static func customExecutableName(forRepoPath repoPath: String?, defaults: UserDefaults = .standard) -> String? {
        guard resolvedType(forRepoPath: repoPath, defaults: defaults) == .custom else { return nil }
        let configured = RepositoryOverrideIndex.overrides(forRepoPath: repoPath).reviewProviderCommand
            ?? defaults.string(forKey: "prReview.provider.customCommand")
            ?? ""
        return configured.split(whereSeparator: \.isWhitespace).first.map(String.init)
    }
}

/// Codex's equivalent of `CLAUDE_CONFIG_DIR`. The default removes an inherited `CODEX_HOME` so
/// the app-launched review uses the CLI's normal `~/.codex` account/configuration.
struct ProviderAuthenticationStatus: Sendable {
    var loggedIn: Bool?
    var description: String
}

/// Shared setup for the provider `auth status` checks. They run through `AsyncProcessRunner`, so
/// cancelling the checking task (a new path typed in Settings) terminates the CLI.
enum ProviderAuthenticationProbe {
    static let timeout: TimeInterval = 15

    /// The provider environment can read the Keychain, so it is assembled on a GCD thread rather
    /// than on Swift's cooperative pool.
    static func configure(
        _ process: Process,
        repoPath: String?,
        providerType: PRReviewProviderType,
        adjust: @escaping @Sendable (inout [String: String]) -> Void = { _ in }
    ) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .utility).async {
                ExecutableFinder.configureEnvironment(for: process, repoPath: repoPath, providerType: providerType)
                var environment = process.environment ?? [:]
                adjust(&environment)
                process.environment = environment
                continuation.resume()
            }
        }
    }
}

enum CodexConfigSettings {
    /// Bounded CLI-owned authentication check; raw output can contain key details and is never exposed.
    static func authStatus(forRepoPath repoPath: String? = nil) async -> ProviderAuthenticationStatus {
        guard let executable = ExecutableFinder.find("codex") else {
            return .init(loggedIn: nil, description: "Codex executable not found.")
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["login", "status"]
        await ProviderAuthenticationProbe.configure(process, repoPath: repoPath, providerType: .codex)
        let unverified = ProviderAuthenticationStatus(
            loggedIn: nil,
            description: "Could not verify authentication. Run codex login status with the selected CODEX_HOME."
        )
        let output: ProcessOutput
        do {
            output = try await AsyncProcessRunner.shared.run(process, timeout: ProviderAuthenticationProbe.timeout)
        } catch AsyncProcessRunner.Failure.timedOut {
            return unverified
        } catch {
            return .init(loggedIn: nil, description: "Could not launch Codex authentication check.")
        }
        if output.status == 0 {
            return .init(loggedIn: true, description: "Authenticated with Codex using the selected configuration.")
        }
        let text = String(bytes: output.stdout + output.stderr, encoding: .utf8) ?? ""
        if output.status == 1 && text.localizedCaseInsensitiveContains("not logged in") {
            return .init(loggedIn: false,
                         description: "Not authenticated. Run codex login with the selected CODEX_HOME.")
        }
        return unverified
    }
    private static let homeKey = "codex.config.home"

    static var homePath: String {
        get { UserDefaults.standard.string(forKey: homeKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: homeKey) }
    }

    static func resolvedHomePath(forRepoPath repoPath: String?) -> String {
        RepositoryOverrideIndex.overrides(forRepoPath: repoPath).codexHomePath ?? homePath
    }

    static func directoryExists(forRepoPath repoPath: String?) -> Bool {
        let path = resolvedHomePath(forRepoPath: repoPath).trimmingCharacters(in: .whitespaces)
        // Empty deliberately means Codex's own default. Do not claim it is missing: the CLI
        // owns that default and may resolve it differently in a future release.
        guard !path.isEmpty else { return true }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(
            atPath: (path as NSString).expandingTildeInPath,
            isDirectory: &isDirectory
        ) && isDirectory.boolValue
    }

    static func apply(forRepoPath repoPath: String?, to env: inout [String: String]) {
        let path = resolvedHomePath(forRepoPath: repoPath).trimmingCharacters(in: .whitespaces)
        if path.isEmpty {
            env.removeValue(forKey: "CODEX_HOME")
        } else {
            env["CODEX_HOME"] = (path as NSString).expandingTildeInPath
        }
    }
}

/// Manages PR review provider selection and settings
@MainActor
@Observable
final class PRReviewProviderManager {
    static let shared = PRReviewProviderManager()

    // MARK: - Settings Keys

    private enum Keys {
        static let selectedProvider = PRReviewProviderSettings.selectedProviderKey
        static let customCommand = "prReview.provider.customCommand"
        static let customArguments = "prReview.provider.customArguments"
        static let configurations = "prReview.provider.configurations"
    }

    // MARK: - Properties

    /// Currently selected provider type
    var selectedProviderType: PRReviewProviderType {
        didSet { save() }
    }

    /// Custom command for custom provider
    var customCommand: String {
        didSet { save() }
    }

    /// Custom arguments for custom provider (supports {url} and {prompt} placeholders)
    var customArguments: String {
        didSet { save() }
    }

    /// Provider-owned app defaults, keyed by stable provider ID.
    var providerConfigurations: [String: PRReviewProviderConfiguration] {
        didSet { save() }
    }

    private let defaults: UserDefaults

    // MARK: - Initialization

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        // Load saved values
        if let rawValue = defaults.string(forKey: Keys.selectedProvider),
           let type = PRReviewProviderType(rawValue: rawValue) {
            self.selectedProviderType = type
        } else {
            self.selectedProviderType = .claudeCode
        }

        self.customCommand = defaults.string(forKey: Keys.customCommand) ?? ""
        self.customArguments = defaults.string(forKey: Keys.customArguments) ?? "--prompt {prompt}"
        if let data = defaults.data(forKey: Keys.configurations),
           let stored = try? JSONDecoder().decode([String: PRReviewProviderConfiguration].self, from: data) {
            self.providerConfigurations = stored
        } else {
            self.providerConfigurations = [:]
        }
    }

    // MARK: - Provider Access

    /// Get the currently selected provider instance
    var currentProvider: PRReviewProvider {
        provider(for: selectedProviderType)
    }

    /// Provider resolved for one repository: repository override first, then the app default.
    func provider(forRepoPath repoPath: String?) -> PRReviewProvider {
        let overrides = RepositoryOverrideIndex.overrides(forRepoPath: repoPath)
        let type = overrides.reviewProvider ?? selectedProviderType
        let configuration = overrides.providerConfigurations[type.rawValue]
            ?? providerConfigurations[type.rawValue]
            ?? .empty
        return PRReviewProviderRegistry.make(
            type: type,
            customCommand: overrides.reviewProviderCommand ?? customCommand,
            customArguments: overrides.reviewProviderArguments ?? customArguments,
            configuration: configuration
        )
    }

    /// Get a provider instance for a specific type
    func provider(for type: PRReviewProviderType) -> PRReviewProvider {
        PRReviewProviderRegistry.make(
            type: type,
            customCommand: customCommand,
            customArguments: customArguments,
            configuration: providerConfigurations[type.rawValue] ?? .empty
        )
    }

    /// Check if the current provider is available
    var isCurrentProviderAvailable: Bool {
        currentProvider.isAvailable
    }

    /// Get availability status for all providers
    var providerStatuses: [(type: PRReviewProviderType, isAvailable: Bool)] {
        PRReviewProviderType.allCases.map { type in
            (type, provider(for: type).isAvailable)
        }
    }

    // MARK: - Persistence

    private func save() {
        defaults.set(selectedProviderType.rawValue, forKey: Keys.selectedProvider)
        defaults.set(customCommand, forKey: Keys.customCommand)
        defaults.set(customArguments, forKey: Keys.customArguments)
        if let data = try? JSONEncoder().encode(providerConfigurations) {
            defaults.set(data, forKey: Keys.configurations)
        }
    }

    /// Reset to default settings
    func resetToDefaults() {
        selectedProviderType = .claudeCode
        customCommand = ""
        customArguments = "--prompt {prompt}"
        providerConfigurations = [:]
    }
}

// MARK: - Review Prompt Builder

/// Builds the review prompt for PR reviews using configurable presets
// MARK: - Review Code Context

/// Where the reviewer can find the code and the diff without fetching them again
struct ReviewCodeContext: Sendable, Equatable {
    /// Worktree checked out at the PR head, nil when reviewing through the API only
    var checkoutPath: URL?
    var headSha: String?
    var headBranch: String?
    var baseBranch: String?
    /// Merge base for `git diff <base>...HEAD`
    var mergeBaseSha: String?
    /// The full unified diff, pre-fetched by the app
    var diff: String?
    /// Files touched by the PR
    var changedFiles: [String] = []
    /// Absolute folder holding pr.json, pr.diff, changed-files.txt (inside the worktree, or a temp folder)
    var contextDirectory: URL?
    /// Post-change contents of changed files that fit the budget, read once by the app
    var inlinedFiles: [ReviewFileSnapshot] = []
    /// Changed files not inlined (too large, binary, or over budget); agents read these themselves
    var omittedFiles: [String] = []
    /// API mode only: where copies of fetched files live (`<dir>/files/<path>`)
    var filesDirectory: URL?
    /// Set when re-reviewing: `diff`/`changedFiles` then describe only the new commits
    var incremental: IncrementalReviewContext?
    /// Repository rules and guidance files chosen in Settings → Repositories
    var guidance: ReviewGuidanceSnapshot?
    /// Other open PRs touching the same files, from the last listing
    var overlappingPRs: [PROverlap] = []
    /// Existing GitHub discussion captured before the review began
    var conversation: ReviewConversationSnapshot?
    /// The repository has no local clone, so agents saw only the diff and the inlined changed files
    var reviewedWithoutLocalClone = false
    /// The PR description and its staged screenshots and video frames; nil when the option is off
    var descriptionEvidence: ReviewDescriptionEvidence?
    /// The open PRs directly below and above in the stack, with staged diffs; nil when there are
    /// none or the option is off
    var stack: ReviewStackContext?
    /// Checks that failed on the head but that the repository does not require to merge
    var failedNonBlockingChecks: [NonBlockingCheck] = []

    static let withoutLocalCloneNotice = "Reviewed without a local clone: the agent saw only the changed files. "
        + "Clone locally for full context."

    /// Diffs up to this size go straight into the prompt; larger ones are read from disk
    static let inlineDiffLimit = 80_000

    var hasCheckout: Bool { checkoutPath != nil }

    /// Where the CLI runs: the worktree, else the temp context folder, else nil (neutral temp dir)
    var workingDirectory: URL? { checkoutPath ?? contextDirectory }

    /// Whether the diff will be pasted into the prompt rather than read from disk
    var inlinesDiff: Bool {
        guard let diff else { return false }
        return diff.count <= Self.inlineDiffLimit
    }
}

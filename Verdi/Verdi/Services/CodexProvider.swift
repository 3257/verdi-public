import Foundation

// MARK: - Codex Provider

/// PR review provider using OpenAI Codex CLI
struct CodexProvider: CLIReviewProvider {
    let type: PRReviewProviderType = .codex
    let name = "Codex CLI"
    let icon = "terminal"
    let description = "OpenAI Codex CLI for AI-powered code review"
    let executableName = "codex"
    let configuration: PRReviewProviderConfiguration

    var modelCatalog: ReviewProviderModelCatalog { Self.catalog }

    func fallbackModels(for request: ReviewProviderRequest, after error: Error) -> [String] {
        guard case OrchestratorError.providerReportedError(let message) = error else { return [] }
        let text = message.lowercased()
        guard text.contains("model"),
              ["not supported", "unsupported model", "not available", "model_not_found", "does not exist", "model identifier is invalid"].contains(where: text.contains),
              !["unauthorized", "invalid api key", "login", "rate limit", "quota"].contains(where: text.contains) else { return [] }
        // Availability still depends on the account/client; each candidate is attempted once.
        // Do not retry a retired model, escalate to Astra, or change saved preferences.
        switch requestedModel(request) ?? rejectedDefaultModel(after: error) {
        case "gpt-5.6-luna": return []
        case "gpt-6-luna", "gpt-5.6-sol", "gpt-5.6-terra": return ["gpt-5.6-luna"]
        case "gpt-6-sol": return ["gpt-6-luna", "gpt-5.6-luna"]
        case nil: return ["gpt-6-sol", "gpt-6-luna", "gpt-5.6-luna"]
        case "gpt-6.1-sol", "gpt-6-astra": return ["gpt-6-sol", "gpt-6-luna", "gpt-5.6-luna"]
        default: return ["gpt-6-luna", "gpt-5.6-luna"]
        }
    }

    func fallbackSourceLabel(for request: ReviewProviderRequest, after error: Error) -> String {
        if let model = requestedModel(request) { return model }
        if let model = rejectedDefaultModel(after: error) { return "CLI default (\(model))" }
        return "CLI default"
    }

    private func requestedModel(_ request: ReviewProviderRequest) -> String? {
        request.model.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Read only a catalog model ID from a standard rejection, never the user's config or the
    /// surrounding error text. The CLI can resolve an omitted model through several config layers.
    private func rejectedDefaultModel(after error: Error) -> String? {
        guard case OrchestratorError.providerReportedError(let message) = error else { return nil }
        for choice in modelCatalog.choices where !choice.id.isEmpty {
            let model = NSRegularExpression.escapedPattern(for: choice.id)
            let pattern = "(?i)(?:['\"]\(model)['\"]\\s+model|model\\s+['\"]\(model)['\"])\\s+(?:is\\s+)?(?:not supported|not available|does not exist)"
            if message.range(of: pattern, options: .regularExpression) != nil { return choice.id }
        }
        return nil
    }

    /// Release-maintained snapshot from Codex CLI's user-visible bundled model catalog.
    /// `codex debug models` currently exists, but the official CLI reference marks it experimental;
    /// Verdi does not depend on that unstable interface for settings.
    private static let catalog = ReviewProviderModelCatalog(
        choices: [
            ReviewProviderModelChoice("", "Codex default"),
            ReviewProviderModelChoice("gpt-6.1-sol", "GPT-6.1 Sol"),
            ReviewProviderModelChoice("gpt-6-astra", "GPT-6 Astra"),
            ReviewProviderModelChoice("gpt-6-sol", "GPT-6 Sol"),
            ReviewProviderModelChoice("gpt-6-luna", "GPT-6 Luna"),
            ReviewProviderModelChoice("gpt-5.6-sol", "GPT-5.6 Sol"),
            ReviewProviderModelChoice("gpt-5.6-terra", "GPT-5.6 Terra"),
            ReviewProviderModelChoice("gpt-5.6-luna", "GPT-5.6 Luna"),
            ReviewProviderModelChoice("gpt-5.5", "GPT-5.5")
        ],
        defaultSinglePassModel: "",
        defaultAgentModels: [:],
        defaultDeduplicationModel: "",
        pricingPolicy: .estimatedFromTokens
    )

    init(configuration: PRReviewProviderConfiguration = .empty) {
        self.configuration = configuration
    }

    var capabilities: ReviewProviderCapabilities {
        [.modelSelection, .effortSelection, .sessionResume, .duplicateCheck, .liveOutput, .usageReporting, .agentContext,
         .interactiveTerminal]
    }

    var isAvailable: Bool {
        ExecutableFinder.find(executableName) != nil
    }

    var setupStatus: ReviewProviderSetupStatus {
        guard isAvailable else { return .unavailable("Codex CLI was not found.") }
        if CodexConfigSettings.directoryExists(forRepoPath: nil) {
            return .ready("Codex CLI and local configuration folder detected.")
        }
        return .needsConfiguration("Codex CLI found; no local configuration folder detected. Sign in with Codex.")
    }

    var setupGuide: ReviewProviderSetupGuide {
        ReviewProviderSetupGuide(
            installCommand: "npm install -g @openai/codex",
            signInCommand: "codex login",
            configureHint: "Sign in with your OpenAI account in Codex. Verdi checks local configuration metadata only."
        )
    }

    var outputFormat: ProviderOutputFormat { .codexJSONL }
    var loadsRepositoryInstructionsItself: Bool { true }  // AGENTS.md, with no documented switch to skip it
    func reviewEnvironmentSummaries(repoPath: String, agentContext: ReviewAgentContextConfiguration) -> [String] {
        let home = CodexConfigSettings.resolvedHomePath(forRepoPath: repoPath)
        return ["Codex home: \(home.isEmpty ? "CLI default (~/.codex)" : home)", "Agent context: \(agentContext.summary)"]
    }

    func agentContextValidationIssue(for configuration: ReviewAgentContextConfiguration) -> ReviewAgentContextValidationIssue? {
        if configuration.scope != .projectAndUser {
            return .unsupportedInstructionScope(configuration.scope)
        }
        if configuration.restrictTools && configuration.loadMCP {
            return .restrictedMCPTools
        }
        return nil
    }

    /// Codex always combines repository and global AGENTS.md instructions. Use that native scope
    /// for reviews, while returning a warning so the UI can disclose the one-run broadening.
    func applyingNativeInstructionScope(
        to configuration: ReviewAgentContextConfiguration
    ) -> (configuration: ReviewAgentContextConfiguration, warning: String?) {
        guard configuration.scope != .projectAndUser else { return (configuration, nil) }
        var adjusted = configuration
        adjusted.scope = .projectAndUser
        let warning = "Codex loads repository and personal instructions together. This run uses both; your saved \(configuration.scope.label.lowercased()) setting is unchanged."
        return (adjusted, warning)
    }

    func resolvedAgentContext(_ configuration: ReviewAgentContextConfiguration) -> (configuration: ReviewAgentContextConfiguration, warning: String?) {
        applyingNativeInstructionScope(to: configuration)
    }

    func buildArguments(prURL: URL, prompt: String) -> [String] {
        buildArguments(prURL: prURL, prompt: prompt, model: nil, effort: nil)
    }

    func buildArguments(prURL: URL, prompt: String, model: String?) -> [String] {
        buildArguments(prURL: prURL, prompt: prompt, model: model, effort: nil)
    }

    func buildArguments(prURL: URL, prompt: String, model: String?, effort: String?) -> [String] {
        buildArguments(
            prURL: prURL, prompt: prompt, model: model, effort: effort,
            agentContext: ReviewAgentContextSettings.configuration()
        )
    }

    func buildArguments(prURL: URL, prompt: String, model: String?, effort: String?, agentContext: ReviewAgentContextConfiguration) -> [String] {
        // `exec --json` is Codex's non-interactive JSONL mode. Read-only execution keeps the
        // agent aligned with Claude's review contract: it may inspect the checkout, but cannot
        // modify it or ask the user for approval from a background review.
        var arguments = baseArguments(model: model, effort: effort, agentContext: agentContext)
        arguments.append(prompt)
        return arguments
    }

    private func baseArguments(model: String?, effort: String?, agentContext: ReviewAgentContextConfiguration) -> [String] {
        var arguments = [
            "exec", "--json",
            // Reviews run in temporary checkouts/worktrees that Codex may not yet recognize as
            // trusted projects. We still inject the chosen instructions explicitly, keep the
            // sandbox read-only, and never prompt for approval; skip only this repository check.
            "--skip-git-repo-check",
            // Use config keys instead of convenience flags: Codex releases have kept these
            // keys stable while some builds do not accept `--ask-for-approval` on `exec`.
            "--config", "sandbox_mode=\"read-only\"",
            "--config", "approval_policy=\"never\""
        ]
        // Codex inherits MCP servers from its configured CODEX_HOME. Respect the app's default
        // no-MCP review policy instead of silently exposing those external tools to a PR review.
        if !agentContext.loadMCP {
            arguments += ["--config", "mcp_servers={}"]
        }
        if agentContext.restrictTools {
            // Codex has no general CLI tool allowlist. Its review sandbox is read-only; disable
            // the separately configurable web-search tool and reject MCP above when enabled.
            arguments += ["--config", "web_search=\"disabled\""]
        }
        if let model, !model.isEmpty {
            arguments += ["--model", model]
        }
        if let effort, !effort.isEmpty {
            arguments += ["--config", "model_reasoning_effort=\"\(effort)\""]
        }
        return arguments
    }

    func buildResumeArguments(sessionId: String, prompt: String, model: String?, effort: String?, agentContext: ReviewAgentContextConfiguration) -> [String] {
        var arguments = ["exec", "resume", sessionId] + baseArguments(model: model, effort: effort, agentContext: agentContext).dropFirst()
        arguments.append(prompt)
        return arguments
    }

    /// The interactive TUI with the user's own Codex sandbox and approval settings, not the
    /// review's read-only `exec` configuration.
    func buildInteractiveArguments(forkingSessionId sessionId: String?) -> [String]? {
        sessionId.map { ["fork", $0] } ?? []
    }
}

enum ReviewAgentContextValidationIssue: Error, LocalizedError, Equatable, Sendable {
    case unsupportedInstructionScope(InstructionFileScope)
    case restrictedMCPTools

    var errorDescription: String? {
        switch self {
        case .unsupportedInstructionScope(let scope):
            "Codex CLI currently loads project AGENTS.md instructions together with global Codex instructions. It cannot honor the selected \(scope.label.lowercased()) instruction scope; choose ‘Repository + personal’ or review with Codex’s available instruction scope."
        case .restrictedMCPTools:
            "Codex CLI cannot restrict MCP tools to the review allowlist. Turn off MCP servers or disable tool restrictions for this review."
        }
    }

    var supportsOneRunInstructionScopeOverride: Bool {
        if case .unsupportedInstructionScope = self { true } else { false }
    }
}

// MARK: - Codex JSONL Parser

/// Parses `codex exec --json` events. Codex reports the final answer as a completed
/// `agent_message` item and usage on `turn.completed`, so the orchestrator can use the same
/// live log, tool-call counter, and saved usage model as Claude.
struct CodexStreamParser {
    enum Item: Equatable {
        case text(String)
        case progress(String)
        case toolCall(ReviewToolCall)
        case result(String, isError: Bool, usage: ReviewUsage?)
        case session(String)
    }

    private var buffer = ""
    private let model: String?
    private let customRates: [CodexCostRate]

    init(model: String? = nil, customRates: [CodexCostRate] = []) {
        self.model = model
        self.customRates = customRates
    }

    mutating func feed(_ chunk: String) -> [Item] {
        buffer += chunk
        var items: [Item] = []
        while let newline = buffer.firstIndex(of: "\n") {
            let line = String(buffer[buffer.startIndex..<newline])
            buffer.removeSubrange(buffer.startIndex...newline)
            items.append(contentsOf: Self.parseLine(line, model: model, customRates: customRates))
        }
        return items
    }

    mutating func finish() -> [Item] {
        defer { buffer = "" }
        return Self.parseLine(buffer, model: model, customRates: customRates)
    }

    static func parseLine(_ rawLine: String, model: String? = nil, customRates: [CodexCostRate] = []) -> [Item] {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return [] }
        guard let data = line.data(using: .utf8),
              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = event["type"] as? String else {
            if ReviewProviderOutputText.isProgressLine(line) {
                return [.progress(rawLine + "\n")]
            }
            return [.text(rawLine + "\n")]
        }

        switch type {
        case "thread.started":
            guard let id = event["thread_id"] as? String, !id.isEmpty else { return [] }
            return [.session(id)]
        case "item.started":
            return toolCall(from: event["item"] as? [String: Any])
        case "item.completed":
            guard let item = event["item"] as? [String: Any] else { return [] }
            if item["type"] as? String == "agent_message",
               let text = item["text"] as? String, !text.isEmpty {
                // This is the completed review body. Keep it separate from stdout/progress text,
                // which must never become the persisted note if Codex omits a result payload.
                return [.result(text, isError: false, usage: nil)]
            }
            // Tool activity is reported when the item starts; don't count its completion twice.
            return []
        case "turn.completed":
            return [.result("", isError: false, usage: parseUsage(from: event, model: model, customRates: customRates))]
        case "turn.failed", "error":
            let error = (event["error"] as? [String: Any])?["message"] as? String
                ?? event["message"] as? String
                ?? "Codex reported an error"
            return [.result(error, isError: true, usage: nil)]
        default:
            return []
        }
    }

    private static func toolCall(from item: [String: Any]?) -> [Item] {
        guard let item, let type = item["type"] as? String else { return [] }
        switch type {
        case "command_execution":
            let command = item["command"] as? String ?? "shell command"
            return [.toolCall(ReviewToolCall(name: "Bash", summary: command))]
        case "file_change":
            return [.toolCall(ReviewToolCall(name: "FileChange", summary: "Edit files"))]
        default:
            return []
        }
    }

    static func parseUsage(from event: [String: Any], model: String? = nil, customRates: [CodexCostRate] = []) -> ReviewUsage? {
        guard let usage = event["usage"] as? [String: Any] else { return nil }
        func int(_ key: String) -> Int { (usage[key] as? NSNumber)?.intValue ?? 0 }
        // Codex's input_tokens includes the cached ones (codex-rs TokenUsage::non_cached_input).
        // The app counts them apart, as Claude reports them, so neither cost nor totals count them twice.
        let cached = int("cached_input_tokens")
        let input = max(0, int("input_tokens") - cached)
        let output = int("output_tokens")
        let cacheWrites = int("cache_write_input_tokens")
        let estimate = CodexPricing.estimate(
            model: model, customRates: customRates, inputTokens: input, cachedInputTokens: cached, outputTokens: output)
        return ReviewUsage(
            costUSD: estimate?.costUSD ?? 0,
            costIsEstimated: estimate != nil,
            inputTokens: input,
            outputTokens: output,
            cacheReadTokens: cached,
            cacheCreationTokens: cacheWrites,
            durationMs: (event["duration_ms"] as? NSNumber)?.intValue ?? 0,
            turns: 1,
            models: model.map { [$0] } ?? []
        )
    }
}

/// Codex's `exec --json` stream exposes token usage but not a billed USD total or resolved model
/// id. These rates are therefore used only when the app explicitly passed a recognized model;
/// the resulting ReviewUsage is marked estimated. Other models, and the Codex default, get a cost
/// only from a rate typed in Settings (`CodexCostRates`); without one they remain cost
/// unavailable instead of being shown as $0.00.
enum CodexPricing {
    struct Rate: Sendable {
        let input: Double
        let cachedInput: Double
        let output: Double
    }

    struct Estimate: Sendable {
        let costUSD: Double
    }

    /// Rates in USD per million tokens for Codex/ChatGPT Work token-metered usage.
    /// Cache writes are intentionally not charged by Codex and therefore do not enter the sum.
    static func rate(for model: String) -> Rate? {
        let normalized = model.lowercased()
        if normalized.contains("gpt-6-astra") {
            return Rate(input: 10, cachedInput: 1, output: 50)
        }
        // 6.1 Sol must be matched before the generic gpt-6-sol substring check
        if normalized.contains("gpt-6.1-sol") {
            return Rate(input: 2, cachedInput: 0.2, output: 10)
        }
        if normalized.contains("gpt-6-sol") {
            return Rate(input: 2, cachedInput: 0.2, output: 10)
        }
        if normalized.contains("gpt-6-luna") {
            return Rate(input: 0.1, cachedInput: 0.01, output: 0.5)
        }
        if normalized == "gpt-5.6" || normalized.contains("gpt-5.6-sol") {
            return Rate(input: 4, cachedInput: 0.4, output: 20)
        }
        if normalized.contains("gpt-5.6-terra") {
            return Rate(input: 2, cachedInput: 0.2, output: 12)
        }
        if normalized.contains("gpt-5.6-luna") {
            return Rate(input: 0.2, cachedInput: 0.02, output: 1.2)
        }
        if normalized.contains("gpt-5.3-codex") || normalized.contains("gpt-5.2") {
            return Rate(input: 1.75, cachedInput: 0.175, output: 14)
        }
        if normalized.contains("gpt-5.4-mini") {
            return Rate(input: 0.75, cachedInput: 0.075, output: 4.5)
        }
        if normalized.contains("gpt-5.4") {
            return Rate(input: 2.5, cachedInput: 0.25, output: 15)
        }
        return nil
    }

    /// A rate from Settings for exactly this model wins over the table. No model means the Codex
    /// default, which has a rate only when the person typed one.
    static func rate(for model: String?, customRates: [CodexCostRate]) -> Rate? {
        let name = (model ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let custom = customRates.first(where: { $0.id == name.lowercased() }) { return custom.rate }
        return name.isEmpty ? nil : rate(for: name)
    }

    /// `inputTokens` excludes the cached ones, which are priced at their own rate
    static func estimate(model: String?, customRates: [CodexCostRate] = [],
                         inputTokens: Int, cachedInputTokens: Int, outputTokens: Int) -> Estimate? {
        guard let rate = rate(for: model, customRates: customRates) else { return nil }
        let cost = (Double(inputTokens) * rate.input
            + Double(cachedInputTokens) * rate.cachedInput
            + Double(outputTokens) * rate.output) / 1_000_000
        return Estimate(costUSD: cost)
    }
}

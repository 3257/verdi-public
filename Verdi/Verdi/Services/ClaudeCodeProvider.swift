import Foundation

// MARK: - Claude Code Provider

/// PR review provider using Claude Code CLI
struct ClaudeCodeProvider: CLIReviewProvider {
    let type: PRReviewProviderType = .claudeCode
    /// Commands a review must never run, whatever the prompt says. Anything not allowed is
    /// already refused in print mode; these stay as a backstop against allow rules in personal
    /// settings. A review runs no gh at all: the app stages the PR, its diff, its checks and its
    /// discussion, and even a read such as `gh pr view --jq '$ENV.GH_TOKEN'` prints the
    /// process environment. The specific gh entries name why each matters: gh's active account
    /// is global, and the rest write to GitHub. git is left to Claude Code's built-in read-only
    /// analysis, which approves `git log`, `show`, `diff` and `blame` and, unlike a
    /// `Bash(git diff:*)` prefix rule, refuses write flags such as `--output=<file>`. `verdi`
    /// is the app's own command line tool, which can post to GitHub.
    static let deniedTools = [
        "Bash(gh:*)", "Bash(verdi:*)",
        "Bash(gh auth:*)", "Bash(gh config:*)", "Bash(gh api:*)", "Bash(gh extension:*)", "Bash(gh repo:*)",
        "Bash(gh pr merge:*)", "Bash(gh pr review:*)", "Bash(gh pr comment:*)", "Bash(gh pr close:*)",
        "Bash(gh pr edit:*)", "Bash(gh pr create:*)", "Bash(gh pr ready:*)", "Bash(gh pr reopen:*)",
        "Bash(gh pr checkout:*)", "Bash(git push:*)", "Bash(git config:*)", "Bash(git -c:*)"
    ].joined(separator: " ")

    let name = "Claude Code"
    let icon = "brain.head.profile"
    let description = "Anthropic's Claude Code CLI for AI-powered code review"
    let executableName = "claude"
    let configuration: PRReviewProviderConfiguration

    var modelCatalog: ReviewProviderModelCatalog { Self.catalog }

    /// Release-maintained snapshot of supported Claude Code aliases. The CLI resolves family
    /// aliases to the latest model available to the configured account/provider.
    private static let catalog = ReviewProviderModelCatalog(
        choices: [
            ReviewProviderModelChoice("", "CLI default"),
            ReviewProviderModelChoice("best", "Best (Fable or Opus)"),
            ReviewProviderModelChoice("fable", "Fable (latest available)"),
            ReviewProviderModelChoice("opus", "Opus (latest available)"),
            ReviewProviderModelChoice("opus[1m]", "Opus (1M context)"),
            ReviewProviderModelChoice("opusplan", "Opus for planning, Sonnet for execution"),
            ReviewProviderModelChoice("sonnet", "Sonnet (latest available)"),
            ReviewProviderModelChoice("sonnet[1m]", "Sonnet (1M context)"),
            ReviewProviderModelChoice("haiku", "Haiku (latest available)")
        ],
        defaultSinglePassModel: "fable",
        defaultAgentModels: [
            .bugs: "fable",
            .security: "fable",
            .errorHandling: "fable",
            .performance: "fable",
            .style: "sonnet",
            .testing: "sonnet",
            .simplification: "sonnet",
            .documentation: "haiku"
        ],
        defaultDeduplicationModel: "haiku",
        pricingPolicy: .providerReported
    )

    init(configuration: PRReviewProviderConfiguration = .empty) {
        self.configuration = configuration
    }

    var capabilities: ReviewProviderCapabilities {
        [.modelSelection, .effortSelection, .sessionResume, .duplicateCheck, .liveOutput, .usageReporting, .agentContext,
         .interactiveTerminal, .imageInput]
    }

    var isAvailable: Bool {
        ExecutableFinder.find(executableName) != nil
    }

    var setupStatus: ReviewProviderSetupStatus {
        guard isAvailable else { return .unavailable("Claude Code CLI was not found.") }
        if ClaudeConfigSettings.account() != nil {
            return .ready("Claude CLI found; local account metadata detected.")
        }
        return .needsConfiguration("Claude CLI found; no local account metadata detected. Sign in with Claude Code.")
    }

    var setupGuide: ReviewProviderSetupGuide {
        ReviewProviderSetupGuide(
            installCommand: "npm install -g @anthropic-ai/claude-code",
            signInCommand: "claude",
            configureHint: "Run Claude Code and follow its sign-in prompts. Verdi checks local account metadata only."
        )
    }

    /// Claude Code streams JSON events while it works, so progress can be shown live
    var outputFormat: ProviderOutputFormat { .claudeStreamJSON }
    func reviewEnvironmentSummaries(repoPath: String, agentContext: ReviewAgentContextConfiguration) -> [String] {
        ["Agent context: \(agentContext.summary)", "Claude configuration: \(ClaudeConfigSettings.summary(forRepoPath: repoPath))"]
    }

    func buildArguments(prURL: URL, prompt: String) -> [String] {
        buildArguments(prURL: prURL, prompt: prompt, model: nil)
    }

    func buildArguments(prURL: URL, prompt: String, model: String?) -> [String] {
        buildArguments(prURL: prURL, prompt: prompt, model: model, effort: nil)
    }

    func buildArguments(prURL: URL, prompt: String, model: String?, effort: String?) -> [String] {
        buildArguments(prURL: prURL, prompt: prompt, model: model, effort: effort, agentContext: ReviewAgentContextSettings.configuration())
    }

    func buildArguments(prURL: URL, prompt: String, model: String?, effort: String?, agentContext: ReviewAgentContextConfiguration) -> [String] {
        // Pre-approved tools; swift-lsp is listed so it works whenever MCP servers are loaded.
        // Read, Grep and Glob are deliberately absent: an allow rule approves any path, while
        // the CLI on its own approves them inside the working directory (the worktree or the
        // staged context) and refuses every other path in print mode, as it does for `cat` or
        // `git diff --no-index` in Bash. Subagents inherit the same refusal.
        var allowedTools = agentContext.restrictTools ? "" : "WebFetch Task "
        allowedTools += "mcp__swift-lsp__*"

        var arguments = [
            "--print",
            // stream-json emits text, tool calls, and the final result as they happen;
            // --verbose is required by the CLI for stream-json in print mode
            "--output-format", "stream-json",
            "--verbose",
            "-p", prompt,
            "--allowedTools", allowedTools,
            // Enforced, not requested: an agent that could not see a repository was observed
            // running `gh auth switch` to rescue itself, and a line in the prompt is only ever
            // a request.
            "--disallowedTools", Self.deniedTools
        ]
        // Instruction files, MCP servers and built-in tools: the fixed cost of every turn
        arguments += agentContext.cliArguments
        // Alias (opus/sonnet/haiku) or full model id; omitted to inherit the CLI default
        if let model, !model.isEmpty {
            arguments += ["--model", model]
        }
        // low/medium/high; omitted to inherit the CLI default
        if let effort, !effort.isEmpty {
            arguments += ["--effort", effort]
        }
        return arguments
    }

    func buildResumeArguments(sessionId: String, prompt: String, model: String?, effort: String?, agentContext: ReviewAgentContextConfiguration) -> [String] {
        var arguments = buildArguments(prURL: URL(string: "about:blank")!, prompt: prompt, model: model, effort: effort, agentContext: agentContext)
        arguments += ["--resume", sessionId]
        return arguments
    }

    func buildForkArguments(sessionId: String, prompt: String, model: String?, effort: String?,
                            agentContext: ReviewAgentContextConfiguration) -> [String] {
        buildResumeArguments(sessionId: sessionId, prompt: prompt, model: model, effort: effort,
                             agentContext: agentContext) + ["--fork-session"]
    }

    /// No review tool allowlist: the user drives this session and answers permission prompts.
    /// Claude finds a saved session only from the directory it ran in. Settings load as in the
    /// review: the checkout's `.claude/settings*.json` belongs to the PR author, and its hooks
    /// would run unprompted once a reused slot path is trusted. CLAUDE.md still loads.
    func buildInteractiveArguments(forkingSessionId sessionId: String?) -> [String]? {
        let settings = ["--setting-sources", "user", "--add-dir", ".",
                        "--settings", ReviewAgentContextSettings.repositoryInstructionSettings]
        return settings + (sessionId.map { ["--resume", $0, "--fork-session"] } ?? [])
    }

    /// A resumed fork does not keep its session's model: `--model` and `--effort` keep the
    /// reviewing agent's instead of the CLI defaults
    func buildInteractiveArguments(forkingSessionId sessionId: String?, model: String?, effort: String?) -> [String]? {
        (buildInteractiveArguments(forkingSessionId: sessionId) ?? []) + Self.continuationArguments(model: model, effort: effort)
    }

    /// As a review whose PR changes instruction files: without `--add-dir .` and its setting the
    /// CLI loads no CLAUDE.md, `.claude/rules` or CLAUDE.local.md from the checkout, because the
    /// `project` setting source is never passed. The user's own instruction files still load.
    func buildInteractiveArgumentsWithoutRepositoryInstructions(
        forkingSessionId sessionId: String?, model: String?, effort: String?) -> [String]? {
        ["--setting-sources", "user"] + (sessionId.map { ["--resume", $0, "--fork-session"] } ?? [])
            + Self.continuationArguments(model: model, effort: effort)
    }

    private static func continuationArguments(model: String?, effort: String?) -> [String] {
        var arguments: [String] = []
        if let model = model?.trimmingCharacters(in: .whitespaces), !model.isEmpty {
            arguments += ["--model", model]
        }
        if let effort { arguments += ["--effort", effort] }
        return arguments
    }

    func buildDeduplicationArguments(prompt: String, model: String?) -> [String] {
        var arguments = [
            "--print",
            "--output-format", "json",
            "--tools", "",                 // classification only; nothing to run or read
            "--setting-sources", "",       // no instruction files: the prompt is the whole task
            "--strict-mcp-config",         // no MCP schemas either
            "--no-session-persistence",    // do not litter ~/.claude with one-shot sessions
            "-p", prompt
        ]
        if let model, !model.isEmpty {
            arguments += ["--model", model]
        }
        return arguments
    }
}

struct ClaudeStreamParser {
    enum Item: Equatable {
        /// Assistant narration
        case text(String)
        /// Provider transport status, forwarded to live progress but excluded from narration
        case progress(String)
        /// A tool the assistant invoked
        case toolCall(ReviewToolCall)
        /// The final review text; `isError` mirrors the CLI's error flag; `usage` is cost and tokens if reported
        case result(String, isError: Bool, usage: ReviewUsage?)
        /// Claude Code session id from the init event, kept so the agent can be resumed later
        case session(String)
        /// A rate-limit notice from the CLI, already worded for the log
        case rateLimit(String)
    }

    private var buffer = ""

    /// Parse whatever complete lines the chunk finishes
    mutating func feed(_ chunk: String) -> [Item] {
        buffer += chunk
        var items: [Item] = []
        while let newline = buffer.firstIndex(of: "\n") {
            let line = String(buffer[buffer.startIndex..<newline])
            buffer.removeSubrange(buffer.startIndex...newline)
            items.append(contentsOf: Self.parseLine(line))
        }
        return items
    }

    /// Parse any trailing partial line once the process has exited
    mutating func finish() -> [Item] {
        defer { buffer = "" }
        return Self.parseLine(buffer)
    }

    /// Parse one line. Non-JSON lines become text; JSON events map to items or nothing.
    static func parseLine(_ rawLine: String) -> [Item] {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return [] }
        guard line.hasPrefix("{"),
              let data = line.data(using: .utf8),
              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = event["type"] as? String else {
            if ReviewProviderOutputText.isProgressLine(line) {
                return [.progress(rawLine + "\n")]
            }
            return [.text(rawLine + "\n")]
        }

        switch type {
        case "assistant":
            guard let message = event["message"] as? [String: Any],
                  let blocks = message["content"] as? [[String: Any]] else { return [] }
            return blocks.compactMap { block in
                switch block["type"] as? String {
                case "text":
                    guard let text = block["text"] as? String, !text.isEmpty else { return nil }
                    return .text(text.hasSuffix("\n") ? text : text + "\n")
                case "tool_use":
                    let name = block["name"] as? String ?? "tool"
                    let input = block["input"] as? [String: Any] ?? [:]
                    return .toolCall(ReviewToolCall(name: name, summary: summarize(tool: name, input: input)))
                default:
                    return nil
                }
            }
        case "result":
            var text = event["result"] as? String ?? ""
            let isError = event["is_error"] as? Bool ?? false
            // A failed run often has an empty result and only a subtype like error_max_turns
            if isError, text.isEmpty, let subtype = event["subtype"] as? String {
                text = describeErrorSubtype(subtype)
            }
            return [.result(text, isError: isError, usage: parseUsage(from: event))]
        case "rate_limit_event":
            return describeRateLimit(event).map { [.rateLimit($0)] } ?? []
        case "system":
            guard event["subtype"] as? String == "init", let id = event["session_id"] as? String, !id.isEmpty else { return [] }
            return [.session(id)]
        default:
            // system init, user tool results, rate limit notices: not shown
            return []
        }
    }

    /// "error_max_turns" → "Stopped by the CLI: max turns"
    static func describeErrorSubtype(_ subtype: String) -> String {
        let words = subtype.replacing("error_", with: "").replacing("_", with: " ")
        return "Stopped by the CLI: \(words)"
    }

    /// One readable line from a `rate_limit_event`; nil when the notice carries nothing useful
    static func describeRateLimit(_ event: [String: Any]) -> String? {
        let info = event["rate_limit_info"] as? [String: Any] ?? event
        let status = (info["status"] as? String)?.replacing("_", with: " ")
        let kind = (info["rateLimitType"] as? String ?? info["rate_limit_type"] as? String)?.replacing("_", with: " ")
        let utilization = (info["utilization"] as? NSNumber)?.doubleValue
        let resetsAt = (info["resetsAt"] as? NSNumber ?? info["resets_at"] as? NSNumber)?.doubleValue
        guard status != nil || kind != nil || utilization != nil else { return nil }

        var parts: [String] = ["Rate limit"]
        if let kind { parts.append(kind) }
        if let utilization { parts.append("at \(Int((utilization * 100).rounded()))%") }
        if let status { parts.append("(\(status))") }
        if let resetsAt {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US")
            formatter.dateFormat = "HH:mm"
            parts.append("· resets \(formatter.string(from: Date(timeIntervalSince1970: resetsAt)))")
        }
        return parts.joined(separator: " ")
    }

    /// Pull cost and token counts out of a `result` event; nil when the CLI reported none
    static func parseUsage(from event: [String: Any]) -> ReviewUsage? {
        let usage = event["usage"] as? [String: Any]
        let cost = event["total_cost_usd"] as? Double
        guard usage != nil || cost != nil else { return nil }

        func int(_ key: String) -> Int {
            (usage?[key] as? NSNumber)?.intValue ?? 0
        }

        return ReviewUsage(
            costUSD: cost ?? 0,
            inputTokens: int("input_tokens"),
            outputTokens: int("output_tokens"),
            cacheReadTokens: int("cache_read_input_tokens"),
            cacheCreationTokens: int("cache_creation_input_tokens"),
            durationMs: (event["duration_ms"] as? NSNumber)?.intValue ?? 0,
            turns: (event["num_turns"] as? NSNumber)?.intValue ?? 0,
            models: ((event["modelUsage"] as? [String: Any])?.keys).map { Array($0).sorted() } ?? []
        )
    }

    /// Reduce a tool call to a short, readable line
    static func summarize(tool: String, input: [String: Any]) -> String {
        switch tool {
        case "Bash":
            return (input["command"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "shell command"
        case "Read":
            return "Read \(shortPath(input["file_path"] as? String))"
        case "Grep":
            let pattern = input["pattern"] as? String ?? ""
            return "Search \"\(pattern)\"" + ((input["path"] as? String).map { " in \(shortPath($0))" } ?? "")
        case "Glob":
            return "Find \(shortPath(input["pattern"] as? String, keeping: 3))"
        case "WebFetch":
            return "Fetch \(input["url"] as? String ?? "URL")"
        case "Task":
            return input["description"] as? String ?? "Subtask"
        default:
            // MCP tools arrive as mcp__server__tool; show the tool part
            let parts = tool.split(separator: "__")
            return parts.count >= 3 ? "\(parts[1]) \(parts[2...].joined(separator: " "))" : tool
        }
    }

    /// Keep the last path components so long repo paths stay readable
    private static func shortPath(_ path: String?, keeping count: Int = 2) -> String {
        guard let path, !path.isEmpty else { return "file" }
        let parts = path.split(separator: "/")
        return parts.suffix(count).joined(separator: "/")
    }
}

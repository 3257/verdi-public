import Testing
import Foundation
@testable import Verdi

private final class ReviewConversationFixtureBundleToken: NSObject {}

/// Unit tests for PR Review Provider functionality
@Suite("PR Review Provider Tests")
struct PRReviewProviderTests {

    // MARK: - Provider Type Tests

    @Suite("Provider Type Enum")
    struct ProviderTypeTests {

        @Test("All provider types have display names")
        func allTypesHaveDisplayNames() {
            for type in PRReviewProviderType.allCases {
                #expect(!type.displayName.isEmpty, "\(type.rawValue) should have a display name")
            }
        }

        @Test("All provider types have icons")
        func allTypesHaveIcons() {
            for type in PRReviewProviderType.allCases {
                #expect(!type.icon.isEmpty, "\(type.rawValue) should have an icon")
            }
        }

        @Test("All provider types have descriptions")
        func allTypesHaveDescriptions() {
            for type in PRReviewProviderType.allCases {
                #expect(!type.description.isEmpty, "\(type.rawValue) should have a description")
            }
        }

        @Test("Provider type raw values are stable")
        func rawValuesAreStable() {
            #expect(PRReviewProviderType.claudeCode.rawValue == "claude_code")
            #expect(PRReviewProviderType.codex.rawValue == "codex")
            #expect(PRReviewProviderType.custom.rawValue == "custom")
        }

        @Test("Provider type is Codable")
        func providerTypeIsCodable() throws {
            let encoder = JSONEncoder()
            let decoder = JSONDecoder()

            for type in PRReviewProviderType.allCases {
                let encoded = try encoder.encode(type)
                let decoded = try decoder.decode(PRReviewProviderType.self, from: encoded)
                #expect(decoded == type)
            }
        }

        @Test("Provider type ID matches raw value")
        func idMatchesRawValue() {
            for type in PRReviewProviderType.allCases {
                #expect(type.id == type.rawValue)
            }
        }

        @Test("Built-in providers expose transport and capability metadata")
        func builtInCapabilities() {
            let claude = ClaudeCodeProvider()
            let codex = CodexProvider()
            let custom = CustomProvider(customCommand: "review", customArguments: "{prompt}")

            #expect(claude.transport == .cli)
            #expect(claude.capabilities.contains(.agentContext))
            #expect(codex.transport == .cli)
            #expect(codex.capabilities.contains(.sessionResume))
            #expect(!custom.capabilities.contains(.modelSelection))
        }

        @Test("Providers own safe first-run install, sign-in and configuration guidance")
        func setupGuides() {
            let claude = ClaudeCodeProvider().setupGuide
            let codex = CodexProvider().setupGuide
            let custom = CustomProvider(customCommand: "", customArguments: "").setupGuide

            #expect(claude.installCommand == "npm install -g @anthropic-ai/claude-code")
            #expect(claude.signInCommand == "claude")
            #expect(claude.configureHint?.contains("local account metadata") == true)
            #expect(codex.installCommand == "npm install -g @openai/codex")
            #expect(codex.signInCommand == "codex login")
            #expect(codex.configureHint?.contains("local configuration metadata") == true)
            #expect(custom.installCommand == nil)
            #expect(custom.signInCommand == nil)
            #expect(custom.configureHint?.contains("Settings → Review") == true)
        }

        @Test("Built-in providers own their model and pricing metadata")
        func providerCatalogs() {
            let claude = ClaudeCodeProvider().modelCatalog
            let codex = CodexProvider().modelCatalog

            #expect(claude.choices.contains { $0.id == "fable" })
            #expect(claude.choices.contains { $0.id == "sonnet[1m]" })
            #expect(claude.choices.contains { $0.id == "opusplan" })
            #expect(claude.defaultSinglePassModel == "fable")
            #expect(claude.pricingPolicy == .providerReported)
            #expect(codex.choices.contains { $0.id == "gpt-5.6-sol" })
            #expect(codex.choices.contains { $0.id == "gpt-6-astra" })
            #expect(codex.choices.contains { $0.id == "gpt-6-sol" })
            #expect(codex.choices.contains { $0.id == "gpt-6-luna" })
            #expect(codex.defaultSinglePassModel.isEmpty)
            #expect(codex.pricingPolicy == .estimatedFromTokens)
            #expect(ReviewModelSettings.choices(for: .codex).map(\.id) == codex.choices.map(\.id))
        }

        @Test("Saved models outside the catalog remain selectable and labeled")
        func preservesSavedModelOutsideCatalog() {
            let choices = ReviewModelSettings.choices(for: .codex, including: "retired-model-id")
            #expect(choices.first?.id == "retired-model-id")
            #expect(choices.first?.label.contains("not in current catalog") == true)
            #expect(ReviewModelSettings.choices(for: .codex, including: "gpt-6-sol").first?.id == "")
        }

        @Test("GPT-6 Codex cost estimates use model-specific published rates")
        func gpt6Pricing() {
            let astra = CodexPricing.rate(for: "gpt-6-astra")
            let sol61 = CodexPricing.rate(for: "gpt-6.1-sol")
            let sol = CodexPricing.rate(for: "gpt-6-sol")
            let luna = CodexPricing.rate(for: "gpt-6-luna")
            #expect(astra?.input == 10 && astra?.cachedInput == 1 && astra?.output == 50)
            #expect(sol61?.input == 2 && sol61?.cachedInput == 0.2 && sol61?.output == 10)
            #expect(sol?.input == 2 && sol?.cachedInput == 0.2 && sol?.output == 10)
            #expect(luna?.input == 0.1 && luna?.cachedInput == 0.01 && luna?.output == 0.5)
            #expect(CodexPricing.rate(for: "retired-model-id") == nil)
        }

        @Test("Built-in providers create transport-neutral CLI invocations")
        func createsCLIInvocations() throws {
            let request = ReviewProviderRequest(
                operation: .review,
                prURL: URL(string: "https://github.com/owner/repo/pull/1")!,
                prompt: "Review this PR",
                model: "model",
                effort: "high",
                agentContext: ReviewAgentContextConfiguration(scope: .projectAndUser, loadMCP: false, restrictTools: true)
            )

            for provider in [ClaudeCodeProvider(), CodexProvider()] as [any PRReviewProvider] {
                let result = provider.makeInvocation(
                    request: request,
                    executablePath: URL(fileURLWithPath: "/usr/bin/provider"),
                    workingDirectory: nil,
                    repoPath: "owner/repo"
                )
                guard case .success(.cli(let invocation)) = result else {
                    Issue.record("Expected a CLI invocation for \(provider.name)")
                    continue
                }
                #expect(invocation.arguments.contains("Review this PR"))
                #expect(invocation.repoPath == "owner/repo")
                #expect(!invocation.receivesGitHubToken, "PR text can make an agent print its environment")
            }
        }

        @Test("Normalized API responses decode into shared review results")
        func decodesNormalizedAPIResponse() throws {
            let data = Data(#"{"text":"Findings","session_id":"thread-1","usage":{"inputTokens":10,"outputTokens":4},"error":null}"#.utf8)
            let response = try NormalizedReviewProviderAPIResponseDecoder().decode(data)

            #expect(response.text == "Findings")
            #expect(response.sessionId == "thread-1")
            #expect(response.usage?.inputTokens == 10)
            #expect(response.usage?.outputTokens == 4)
            #expect(response.errorMessage == nil)
        }
    }

    @Test("Only completed provider content can become saved review notes")
    func completedProviderOutputExcludesProgressFallback() {
        #expect(ReviewProviderFinalOutput.completedText("## Review\nLooks good.") == "## Review\nLooks good.")
        #expect(ReviewProviderFinalOutput.completedText(" \n\t") == nil)
        #expect(ReviewProviderFinalOutput.completedText(nil) == nil)
    }

    // MARK: - Claude Code Provider Tests

    @Suite("Claude Code Provider")
    struct ClaudeCodeProviderTests {

        @Test("Has correct name and icon")
        func hasCorrectProperties() {
            let provider = ClaudeCodeProvider()
            #expect(provider.name == "Claude Code")
            #expect(provider.icon == "brain.head.profile")
            #expect(provider.executableName == "claude")
        }

        @Test("Builds correct arguments")
        func buildsCorrectArguments() {
            let provider = ClaudeCodeProvider()
            let url = URL(string: "https://github.com/owner/repo/pull/123")!
            let prompt = "Review this PR"

            let args = provider.buildArguments(prURL: url, prompt: prompt)

            #expect(args.contains("--print"))
            #expect(args.contains("-p"))
            #expect(args.contains(prompt))
            #expect(args.contains("--allowedTools"))
        }

        @Test("Duplicate checks are read-only and do not load Claude settings")
        func buildsDeduplicationArguments() {
            let args = ClaudeCodeProvider().buildDeduplicationArguments(prompt: "classify", model: "haiku")
            #expect(args.contains("--output-format"))
            #expect(args.contains("json"))
            #expect(args.contains("--tools"))
            #expect(args.contains("--setting-sources"))
            #expect(args.contains("--no-session-persistence"))
            #expect(args.contains("--model"))
            #expect(args.contains("haiku"))
        }

        @Test("Includes swift-lsp in allowed tools")
        func includesSwiftLsp() {
            let provider = ClaudeCodeProvider()
            let url = URL(string: "https://github.com/owner/repo/pull/123")!

            let args = provider.buildArguments(prURL: url, prompt: "test")

            // Find the allowedTools argument value
            if let allowedToolsIndex = args.firstIndex(of: "--allowedTools"),
               allowedToolsIndex + 1 < args.count {
                let allowedTools = args[allowedToolsIndex + 1]
                #expect(allowedTools.contains("mcp__swift-lsp__"))
            } else {
                Issue.record("--allowedTools argument not found")
            }
        }
    }

    // MARK: - Codex Provider Tests

    @Suite("Claude Stream Parser")
    struct ClaudeStreamParserTests {

        // Lines recorded from `claude --print --output-format stream-json --verbose`
        private let assistantText = """
        {"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Running the command now."}]},"session_id":"s"}
        """
        private let assistantTool = """
        {"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"gh pr diff 9863 -R o/r","description":"Diff"}}]}}
        """
        private let readTool = """
        {"type":"assistant","message":{"content":[{"type":"tool_use","id":"t2","name":"Read","input":{"file_path":"/Users/x/repo/Sources/App/Main.swift"}}]}}
        """
        private let userResult = """
        {"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"hello"}]}}
        """
        private let finalResult = """
        {"type":"result","subtype":"success","is_error":false,"result":"## Review\\nLooks good.","duration_ms":1200,"session_id":"s"}
        """

        @Test("Claude Code provider requests stream-json output")
        func providerUsesStreamJSON() {
            let provider = ClaudeCodeProvider()
            let args = provider.buildArguments(prURL: URL(string: "https://github.com/o/r/pull/1")!, prompt: "p")
            #expect(provider.outputFormat == .claudeStreamJSON)
            #expect(args.contains("--output-format"))
            #expect(args.contains("stream-json"))
            #expect(args.contains("--verbose"))
        }

        @Test("Other providers default to plain text")
        func othersArePlainText() {
            #expect(CodexProvider().outputFormat == .codexJSONL)
            #expect(CustomProvider(customCommand: "x", customArguments: "").outputFormat == .plainText)
        }

        @Test("Assistant text becomes a text item with a trailing newline")
        func parsesText() {
            #expect(ClaudeStreamParser.parseLine(assistantText) == [.text("Running the command now.\n")])
        }

        @Test("Bash tool use becomes a tool call summarised by its command")
        func parsesBashTool() {
            let items = ClaudeStreamParser.parseLine(assistantTool)
            #expect(items == [.toolCall(ReviewToolCall(name: "Bash", summary: "gh pr diff 9863 -R o/r"))])
        }

        @Test("Read tool use keeps the last two path components and counts as a file read")
        func parsesReadTool() {
            let items = ClaudeStreamParser.parseLine(readTool)
            guard case .toolCall(let call)? = items.first else {
                Issue.record("Expected a tool call"); return
            }
            #expect(call.summary == "Read App/Main.swift")
            #expect(call.isFileRead)
        }

        @Test("Tool results and system events produce nothing")
        func ignoresNoise() {
            #expect(ClaudeStreamParser.parseLine(userResult).isEmpty)
            #expect(ClaudeStreamParser.parseLine("{\"type\":\"system\",\"subtype\":\"init\"}").isEmpty)
            #expect(ClaudeStreamParser.parseLine("{\"type\":\"rate_limit_event\"}").isEmpty)
        }

        @Test("Result event carries the final review text")
        func parsesResult() {
            #expect(ClaudeStreamParser.parseLine(finalResult) == [.result("## Review\nLooks good.", isError: false, usage: nil)])
        }

        @Test("Non-JSON lines pass through as text")
        func passesThroughPlainLines() {
            #expect(ClaudeStreamParser.parseLine("Warning: something") == [.text("Warning: something\n")])
        }

        @Test("CLI stderr diagnostics never become saved review text")
        func keepsStandardErrorOutOfReviewText() async throws {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }

            let executable = directory.appendingPathComponent("fake-claude")
            let script = """
            #!/bin/sh
            echo '{"type":"result","is_error":false,"result":"FINAL REVIEW"}'
            echo 'Reading additional input from stdin...' >&2
            """
            try script.write(to: executable, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

            let result = await ReviewProviderFunctionality.run(
                provider: ClaudeCodeProvider(),
                request: ReviewProviderRequest(
                    operation: .review,
                    prURL: URL(string: "https://github.com/owner/repo/pull/1")!,
                    prompt: "Review",
                    model: nil,
                    effort: nil,
                    agentContext: ReviewAgentContextConfiguration(scope: .none, loadMCP: false, restrictTools: true)
                ),
                executablePath: executable,
                workingDirectory: directory,
                repoPath: nil,
                reviewKey: UUID().uuidString,
                onOutput: { _ in },
                onToolCall: { _ in },
                onUsage: { _ in }
            )

            guard case .success(let output) = result else {
                Issue.record("Expected the fake provider to return its final review")
                return
            }
            #expect(output.text == "FINAL REVIEW")
            #expect(!output.text.contains("Reading additional input from stdin"))
        }

        @Test("Provider stdin notice stays in streaming progress, outside final notes")
        func stdinNoticeIsNotReviewText() {
            let notice = "Reading additional input from stdin..."
            #expect(ClaudeStreamParser.parseLine(notice) == [.progress(notice + "\n")])
            #expect(ReviewProviderOutputText.isProgressLine(notice))

            let saved = ReviewProviderOutputText.persistedReviewContent(
                "## Review\nThe change is safe.\n\(notice)\n\(notice)\n"
            )
            #expect(saved == "## Review\nThe change is safe.\n")
        }

        @Test("Partial lines are buffered across chunks")
        func buffersPartialLines() {
            var parser = ClaudeStreamParser()
            let (head, tail) = (String(assistantText.prefix(40)), String(assistantText.dropFirst(40)))
            #expect(parser.feed(head).isEmpty)
            #expect(parser.feed(tail + "\n") == [.text("Running the command now.\n")])
            #expect(parser.feed(finalResult).isEmpty)          // no newline yet
            #expect(parser.finish() == [.result("## Review\nLooks good.", isError: false, usage: nil)])
        }

        @Test("Glob patterns keep only the trailing path components")
        func shortensGlobPatterns() {
            let summary = ClaudeStreamParser.summarize(tool: "Glob", input: ["pattern": "/Users/me/**/SampleApp.xcodeproj/project.pbxproj"])
            #expect(summary == "Find **/SampleApp.xcodeproj/project.pbxproj")
        }

        @Test("Result event yields cost, tokens, turns, and models")
        func parsesUsage() {
            // Shape recorded from the CLI; unrelated keys trimmed
            let line = """
            {"type":"result","subtype":"success","is_error":false,"result":"DONE","duration_ms":8813,"num_turns":2,"total_cost_usd":0.441273,"usage":{"input_tokens":34,"cache_creation_input_tokens":21499,"cache_read_input_tokens":20260,"output_tokens":86},"modelUsage":{"claude-haiku-4-5-20251001":{"costUSD":0.0016},"claude-fable-5-1":{"costUSD":0.4397}}}
            """
            guard case .result(let text, let isError, let usage?)? = ClaudeStreamParser.parseLine(line).first else {
                Issue.record("Expected a result with usage"); return
            }
            #expect(text == "DONE")
            #expect(isError == false)
            #expect(usage.costUSD == 0.441273)
            #expect(usage.inputTokens == 34)
            #expect(usage.outputTokens == 86)
            #expect(usage.cacheReadTokens == 20260)
            #expect(usage.cacheCreationTokens == 21499)
            #expect(usage.totalInputTokens == 41793)
            #expect(usage.durationMs == 8813)
            #expect(usage.turns == 2)
            #expect(usage.models == ["claude-fable-5-1", "claude-haiku-4-5-20251001"])
        }

        @Test("Usage formatting is compact")
        func formatsUsage() {
            let usage = ReviewUsage(costUSD: 0.441273, inputTokens: 34, outputTokens: 86, cacheReadTokens: 20260, cacheCreationTokens: 21499, turns: 2)
            #expect(usage.formattedCost == "$0.44")
            #expect(usage.summary == "$0.44 · 41.8k in (20.3k cached) · 86 out · 2 turns")
            #expect(ReviewUsage.formatTokens(999) == "999")
            #expect(ReviewUsage.formatTokens(1_500) == "1.5k")
            #expect(ReviewUsage.formatTokens(2_300_000) == "2.3M")
            #expect(ReviewUsage(costUSD: 0.0016).formattedCost == "$0.002")
        }

        @Test("Combining usage sums tokens and cost, keeps the longest duration")
        func combinesUsage() {
            let a = ReviewUsage(costUSD: 0.1, inputTokens: 10, outputTokens: 5, durationMs: 4000, turns: 1, models: ["m1"])
            let b = ReviewUsage(costUSD: 0.2, inputTokens: 20, outputTokens: 7, durationMs: 9000, turns: 3, models: ["m2", "m1"])
            let sum = a + b
            #expect(abs(sum.costUSD - 0.3) < 0.0001)
            #expect(sum.inputTokens == 30 && sum.outputTokens == 12)
            #expect(sum.durationMs == 9000)
            #expect(sum.turns == 4)
            #expect(sum.models == ["m1", "m2"])
        }

        @Test("Reviewed PRs saved before usage existed still decode")
        func reviewedPRDecodesWithoutUsage() throws {
            let json = """
            {"id":"6D2B6C2E-6C5E-4C6B-9B7A-1B2C3D4E5F60","prNumber":"1","prTitle":"t","prURL":"https://github.com/o/r/pull/1","repoPath":"o/r","author":"a","reviewedAt":0,"reviewFilePath":"r.md","postedRecommendationIds":[]}
            """
            let pr = try JSONDecoder().decode(ReviewedPR.self, from: Data(json.utf8))
            #expect(pr.usage == nil)
        }

        @Test("Usage saved before pricing metadata still decodes")
        func usageDecodesWithoutEstimateFlag() throws {
            let json = #"{"costUSD":0,"inputTokens":10,"outputTokens":2,"cacheReadTokens":3,"cacheCreationTokens":0,"durationMs":0,"turns":1,"models":[]}"#
            let usage = try JSONDecoder().decode(ReviewUsage.self, from: Data(json.utf8))
            #expect(usage.costIsEstimated == false)
            #expect(usage.inputTokens == 10)
        }

        @Test("MCP tool names are shortened to server and tool")
        func summarisesMCPTools() {
            #expect(ClaudeStreamParser.summarize(tool: "mcp__swift-lsp__hover", input: [:]) == "swift-lsp hover")
        }
    }

    @Suite("Review Worktrees")
    struct ReviewWorktreeTests {

        @Test("Porcelain worktree list parses paths, heads, branches, locks, and detached state")
        func parsesWorktreeList() {
            let output = """
            worktree /Users/me/repo
            HEAD 1111111111111111111111111111111111111111
            branch refs/heads/main

            worktree /Users/me/Library/Application Support/Verdi/worktrees/o__r/slot-1
            HEAD 2222222222222222222222222222222222222222
            detached
            locked Verdi pid=4242 pr=9853 at=2026-09-06T10:00:00Z

            worktree /Users/me/feature/APP-123
            HEAD 3333333333333333333333333333333333333333
            branch refs/heads/feature/APP-123
            locked
            prunable gitdir file points to non-existent location

            """
            let entries = WorktreeListParser.parse(output)
            #expect(entries.count == 3)
            #expect(entries[0].branch == "refs/heads/main")
            #expect(entries[0].isLocked == false)
            #expect(entries[1].path.hasSuffix("slot-1"))
            #expect(entries[1].isDetached)
            #expect(entries[1].isLocked)
            #expect(entries[1].lockReason == "Verdi pid=4242 pr=9853 at=2026-09-06T10:00:00Z")
            #expect(entries[2].isLocked && entries[2].lockReason == nil)
            #expect(entries[2].isPrunable)
        }

        @Test("Lock reasons identify our own locks and their process id")
        func lockReasons() {
            let reason = WorktreeLockReason.make(pid: 4242, prNumber: "9853")
            #expect(reason.hasPrefix("Verdi pid=4242 pr=9853 at="))
            #expect(WorktreeLockReason.ownerPid(of: reason) == 4242)
            #expect(WorktreeLockReason.ownerPid(of: "someone else's reason") == nil)
            #expect(WorktreeLockReason.ownerPid(of: nil) == nil)
            // Our own process is alive; an absurd pid is not
            #expect(WorktreeLockReason.isProcessAlive(ProcessInfo.processInfo.processIdentifier))
            #expect(WorktreeLockReason.isProcessAlive(2_000_000_000) == false)
        }

        @Test("Prompt gains a checkout section that forbids refetching and inlines a small diff")
        func promptWithCheckout() {
            let context = ReviewCodeContext(
                checkoutPath: URL(fileURLWithPath: "/tmp/slot-1"),
                headSha: "abc123", headBranch: "feature/x", baseBranch: "main", mergeBaseSha: "base789",
                diff: "diff --git a/A.swift b/A.swift\n+++ b/A.swift\n+let x = 1\n",
                changedFiles: ["A.swift"],
                contextDirectory: URL(fileURLWithPath: "/tmp/slot-1/.verdi")
            )
            let prompt = PRReviewPromptBuilder.buildPrompt(prURL: URL(string: "https://github.com/o/r/pull/1")!, codeContext: context)
            #expect(prompt.hasPrefix("LOCAL CHECKOUT"))
            #expect(prompt.contains("/tmp/slot-1"))
            #expect(prompt.contains("abc123"))
            #expect(prompt.contains("git diff base789...HEAD"))
            #expect(prompt.contains("/tmp/slot-1/.verdi"))
            #expect(prompt.contains("Do NOT run `gh`"))
            #expect(prompt.contains("CI checks under \"checks\""))
            #expect(prompt.contains("- A.swift"))
            #expect(prompt.contains("```diff\ndiff --git a/A.swift"))
            // The regular template still follows
            #expect(prompt.contains("PR URL: https://github.com/o/r/pull/1"))
        }

        @Test("Large diffs are referenced from disk instead of inlined")
        func largeDiffNotInlined() {
            let big = String(repeating: "+line\n", count: 20_000)
            let context = ReviewCodeContext(
                checkoutPath: URL(fileURLWithPath: "/tmp/slot-2"), diff: big,
                contextDirectory: URL(fileURLWithPath: "/tmp/slot-2/.verdi")
            )
            let prompt = PRReviewPromptBuilder.buildPrompt(prURL: URL(string: "https://github.com/o/r/pull/1")!, codeContext: context)
            #expect(!prompt.contains("```diff"))
            #expect(prompt.contains("saved at /tmp/slot-2/.verdi/pr.diff"))
            #expect(prompt.contains("Read tool"))
        }

        @Test("API-only large diff points at the temp folder and forbids refetching")
        func largeDiffWithoutCheckout() {
            let big = String(repeating: "+line\n", count: 20_000)
            let context = ReviewCodeContext(
                headSha: "abc123", diff: big, changedFiles: ["A.swift"],
                contextDirectory: URL(fileURLWithPath: "/tmp/review-ctx")
            )
            let prompt = PRReviewPromptBuilder.buildPrompt(prURL: URL(string: "https://github.com/o/r/pull/1")!, codeContext: context)
            #expect(prompt.hasPrefix("PRE-FETCHED PR CONTEXT"))
            #expect(!prompt.contains("```diff"))
            #expect(prompt.contains("saved at /tmp/review-ctx/pr.diff"))
            #expect(prompt.contains("Do NOT run `gh`"))
            #expect(prompt.contains("- A.swift"))
        }

        @Test("Without checkout a pre-fetched diff is inlined with a no-refetch note")
        func diffOnlyContext() {
            let context = ReviewCodeContext(diff: "+x\n")
            let prompt = PRReviewPromptBuilder.buildPrompt(prURL: URL(string: "https://github.com/o/r/pull/1")!, codeContext: context)
            #expect(prompt.hasPrefix("PRE-FETCHED PR CONTEXT"))
            #expect(prompt.contains("```diff\n+x"))
        }

        @Test("Inline contents are reused; omitted changed files remain readable")
        func inlinedFilesInPrompt() {
            var context = ReviewCodeContext(checkoutPath: URL(fileURLWithPath: "/tmp/slot-4"), diff: "+x\n", changedFiles: ["A.swift", "big.json"])
            context.inlinedFiles = [ReviewFileSnapshot(path: "A.swift", contents: "let a = 1\n")]
            context.omittedFiles = ["big.json"]
            let prompt = PRReviewPromptBuilder.buildPrompt(prURL: URL(string: "https://github.com/o/r/pull/1")!, codeContext: context)
            #expect(prompt.contains("CHANGED FILE CONTENTS"))
            #expect(prompt.contains("Only the files with contents pasted below are inlined"))
            #expect(prompt.contains("Other changed files, complete functions outside the diff"))
            #expect(prompt.contains("--- A.swift ---\n```swift\nlet a = 1\n```"))
            #expect(prompt.contains("Not inlined (too large or binary; read them from the checkout only if your focus needs them): big.json"))

            // API mode points at the copies
            context.checkoutPath = nil
            context.filesDirectory = URL(fileURLWithPath: "/tmp/ctx/files")
            let apiPrompt = PRReviewPromptBuilder.buildPrompt(prURL: URL(string: "https://github.com/o/r/pull/1")!, codeContext: context)
            #expect(apiPrompt.contains("copies are under /tmp/ctx/files/"))
        }

        @Test("File selection honours per-file limit, total budget, skipped types and file count")
        func fileSelection() {
            let files: [(path: String, size: Int)] = [
                ("a.swift", 40), ("b.swift", 50), ("huge.swift", 500), ("project.pbxproj", 10),
                ("Assets.xcassets/x/Contents.json", 5), ("c.swift", 20), ("d.swift", 30)
            ]
            let selection = ChangedFileInliner.select(files, budget: 100, perFileLimit: 100)
            #expect(selection.inline == ["a.swift", "b.swift"])          // 90 used; c (20) no longer fits, d neither
            #expect(selection.omitted == ["huge.swift", "project.pbxproj", "Assets.xcassets/x/Contents.json", "c.swift", "d.swift"])

            let many = (0..<(ChangedFileInliner.maxFileCount + 1)).map { ("f\($0).swift", 1) }
            #expect(ChangedFileInliner.select(many, budget: 1_000, perFileLimit: 100).inline.isEmpty)

            #expect(ChangedFileInliner.isLikelyText(Data("hello".utf8)))
            #expect(!ChangedFileInliner.isLikelyText(Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01])))
        }

        @Test("Loading from a checkout reads text files and omits binaries and missing paths")
        func loadFromCheckout() throws {
            let root = FileManager.default.temporaryDirectory.appending(path: "inliner-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: root) }
            try FileManager.default.createDirectory(at: root.appending(path: "Sources"), withIntermediateDirectories: true)
            try "struct A {}\n".write(to: root.appending(path: "Sources/A.swift"), atomically: true, encoding: .utf8)
            try Data([0x00, 0x01, 0x02]).write(to: root.appending(path: "Sources/blob.bin"))

            let loaded = ChangedFileInliner.load(paths: ["Sources/A.swift", "Sources/blob.bin", "Missing.swift"], from: root)
            #expect(loaded.inlined == [ReviewFileSnapshot(path: "Sources/A.swift", contents: "struct A {}\n")])
            #expect(Set(loaded.omitted) == ["Sources/blob.bin", "Missing.swift"])
        }

        @Test("Loading never follows a committed symlink out of the checkout")
        func loadRejectsSymlinks() throws {
            let files = FileManager.default
            let base = files.temporaryDirectory.appending(path: "inliner-links-\(UUID().uuidString)")
            defer { try? files.removeItem(at: base) }
            let root = base.appending(path: "checkout")
            let outside = base.appending(path: "home")
            try files.createDirectory(at: root.appending(path: "Sources"), withIntermediateDirectories: true)
            try files.createDirectory(at: outside, withIntermediateDirectories: true)
            try "PRIVATE KEY\n".write(to: outside.appending(path: "id_ed25519"), atomically: true, encoding: .utf8)
            try "struct A {}\n".write(to: root.appending(path: "Sources/A.swift"), atomically: true, encoding: .utf8)
            try files.createSymbolicLink(atPath: root.appending(path: "notes.txt").path,
                                         withDestinationPath: "../home/id_ed25519")
            try files.createSymbolicLink(atPath: root.appending(path: "keys").path, withDestinationPath: outside.path)
            try files.createSymbolicLink(atPath: root.appending(path: "alias.swift").path,
                                         withDestinationPath: "Sources/A.swift")

            let paths = ["Sources/A.swift", "notes.txt", "keys/id_ed25519", "alias.swift",
                         "Sources/../../home/id_ed25519"]
            let loaded = ChangedFileInliner.load(paths: paths, from: root)
            #expect(loaded.inlined == [ReviewFileSnapshot(path: "Sources/A.swift", contents: "struct A {}\n")])
            #expect(Set(loaded.omitted) == Set(paths.dropFirst()))
            #expect(!loaded.inlined.contains { $0.contents.contains("PRIVATE KEY") })
        }

        @Test("Single-agent prompt demands a pass and a section per enabled area")
        func singleAgentCoverage() {
            let url = URL(string: "https://github.com/o/r/pull/1")!
            var preset = BuiltInPresets.thoroughPreset
            preset.enabledFocusAreas = [.bugs, .security, .style]
            let prompt = PRReviewPromptBuilder.buildPrompt(prURL: url, preset: preset)
            #expect(prompt.contains("COVERAGE: Review as if you were 3 dedicated reviewers"))
            #expect(prompt.contains("(Bugs & Logic, Security, Code Style)"))
            #expect(prompt.contains("one \"## <focus area>\" section per area"))
            #expect(prompt.contains("\"No findings.\""))
            // Coverage sits inside FOCUS AREAS, before the per-area instructions
            let coverage = prompt.range(of: "COVERAGE:")!.lowerBound
            #expect(prompt.range(of: "FOCUS AREAS:")!.lowerBound < coverage)
            #expect(coverage < prompt.range(of: "### Bugs & Logic")!.lowerBound)
            // Scope boundaries are for parallel agents only
            #expect(!prompt.contains("SCOPE BOUNDARIES"))

            // A single enabled area needs no coverage rule
            preset.enabledFocusAreas = [.bugs]
            #expect(!PRReviewPromptBuilder.buildPrompt(prURL: url, preset: preset).contains("COVERAGE:"))
        }

        @Test("Group prompts cover every area and carry the work budget")
        func groupPromptAndBudget() {
            let url = URL(string: "https://github.com/o/r/pull/1")!
            let group = ReviewAgentGroup(lead: .bugs, areas: [.bugs, .security, .errorHandling], model: "")
            let prompt = PRReviewPromptBuilder.buildGroupPrompt(prURL: url, group: group, preset: BuiltInPresets.thoroughPreset, toolBudget: 10)
            #expect(prompt.contains("these focus areas: \"Bugs & Logic\", \"Security\", \"Error Handling\""))
            #expect(prompt.contains("TOP 5 most impactful findings per focus area, and no more than 10 overall"))
            #expect(prompt.contains("### Bugs & Logic") && prompt.contains("### Security") && prompt.contains("### Error Handling"))
            #expect(!prompt.contains("### Code Style"))
            #expect(prompt.contains("WORK BUDGET: Use at most 10 tool calls in total."))
            #expect(prompt.contains("Be precise within your area"))
            #expect(!prompt.contains("Be thorough"))

            // Single area keeps the old wording and the budget is optional
            let single = PRReviewPromptBuilder.buildFocusAreaPrompt(prURL: url, focusArea: .style, preset: BuiltInPresets.thoroughPreset)
            #expect(single.contains("the \"Code Style\" focus area"))
            #expect(!single.contains("WORK BUDGET"))

            let full = PRReviewPromptBuilder.buildPrompt(prURL: url, preset: BuiltInPresets.thoroughPreset, toolBudget: 4)
            #expect(full.contains("WORK BUDGET: Use at most 4 tool calls in total."))
        }

        @Test("Security instructions cover release safety and shared state")
        func securityInstructions() {
            let text = ReviewFocusArea.security.promptInstructions
            #expect(text.contains("removed feature flags or kill switches"))
            #expect(text.contains("Shared mutable state"))
            #expect(text.contains("injection vulnerabilities"))
        }

        @Test("Stale locks are ours with a dead owner; live, foreign and absent locks are not")
        func staleLocks() {
            func entry(locked: Bool, reason: String?) -> WorktreeEntry {
                WorktreeEntry(path: "/tmp/slot-1", headSha: "h", branch: nil, isDetached: true, isLocked: locked, lockReason: reason, isPrunable: false)
            }
            let dead = WorktreeLockReason.make(pid: 2_000_000_000, prNumber: "1")
            let alive = WorktreeLockReason.make(pid: ProcessInfo.processInfo.processIdentifier, prNumber: "1")
            #expect(ReviewWorktreePool.isStaleLock(entry(locked: true, reason: dead)))
            #expect(!ReviewWorktreePool.isStaleLock(entry(locked: true, reason: alive)))
            #expect(!ReviewWorktreePool.isStaleLock(entry(locked: true, reason: "someone else's lock")))
            #expect(!ReviewWorktreePool.isStaleLock(entry(locked: false, reason: nil)))
        }

        @Test("No context leaves the prompt unchanged")
        func noContextUnchanged() {
            let url = URL(string: "https://github.com/o/r/pull/1")!
            #expect(PRReviewPromptBuilder.buildPrompt(prURL: url) == PRReviewPromptBuilder.buildPrompt(prURL: url, codeContext: nil))
            #expect(PRReviewPromptBuilder.codeContextSection(ReviewCodeContext()) == "")
        }

        @Test("Focus-area prompts carry the checkout section after the parallel preamble")
        func focusAreaPromptWithCheckout() {
            let context = ReviewCodeContext(checkoutPath: URL(fileURLWithPath: "/tmp/slot-3"), headSha: "h")
            let prompt = PRReviewPromptBuilder.buildFocusAreaPrompt(
                prURL: URL(string: "https://github.com/o/r/pull/1")!, focusArea: .bugs,
                preset: BuiltInPresets.defaultPreset, codeContext: context
            )
            #expect(prompt.contains("parallel review agents"))
            #expect(prompt.contains("LOCAL CHECKOUT"))
        }

        @Test("Claude Code leaves git to the CLI's read-only analysis and denies git writes")
        func gitReadOnly() {
            let args = ClaudeCodeProvider().buildArguments(prURL: URL(string: "https://github.com/o/r/pull/1")!, prompt: "p")
            let tools = args[args.firstIndex(of: "--allowedTools")! + 1]
            #expect(!tools.contains("Bash(git"))
            let denied = args[args.firstIndex(of: "--disallowedTools")! + 1]
            #expect(denied.contains("Bash(git push:*)"))
            #expect(denied.contains("Bash(git config:*)"))
        }

        @Test("API-only prompts never ask for gh, which reviews may not run")
        func apiOnlyPromptAvoidsGitHubAPI() {
            var context = ReviewCodeContext(headSha: "abc123", diff: "+x\n", changedFiles: ["A.swift", "big.json"])
            context.omittedFiles = ["big.json"]
            let section = PRReviewPromptBuilder.codeContextSection(context)
            #expect(section.contains("Do NOT run `gh`"))
            #expect(!section.contains("use `gh"))
            #expect(!section.contains("with `gh"))
        }

        @Test("Repositories saved without a local path still decode, and the path round-trips")
        func repositoryLocalPathCodable() throws {
            let legacy = """
            {"id":"6D2B6C2E-6C5E-4C6B-9B7A-1B2C3D4E5F60","displayName":"Sample","owner":"o","repoName":"r"}
            """
            let decoded = try JSONDecoder().decode(ConfiguredRepository.self, from: Data(legacy.utf8))
            #expect(decoded.localPath == nil)
            #expect(decoded.hasLocalClone == false)

            var repo = decoded
            repo.localPath = "/nonexistent/path"
            #expect(LocalCloneLocator.resolve(for: repo, roots: []) == nil)   // nothing there
            let data = try JSONEncoder().encode(repo)
            let back = try JSONDecoder().decode(ConfiguredRepository.self, from: data)
            #expect(back.localPath == "/nonexistent/path")
        }

        @Test("Process registry tracks running processes and cancellation per review")
        func processRegistry() {
            let registry = ReviewProcessRegistry()
            let key = ReviewProcessRegistry.key(prNumber: "1", repoPath: "o/r")
            let process = Process()
            registry.register(process, for: key)
            #expect(registry.isRunning(prNumber: "1", repoPath: "o/r"))
            #expect(registry.isCancelled(key) == false)

            registry.cancel(prNumber: "1", repoPath: "o/r")   // process never started: nothing to terminate
            #expect(registry.isCancelled(key))

            registry.unregister(process, for: key)
            #expect(registry.isRunning(prNumber: "1", repoPath: "o/r") == false)
            registry.finish(key)
            #expect(registry.isCancelled(key) == false)
        }
    }

    @Suite("Codex Provider")
    struct CodexProviderTests {

        private actor FallbackNotices {
            var models: [String] = []
            var sources: [String] = []
            func append(_ model: String, from source: String = "") {
                models.append(model)
                sources.append(source)
            }
        }

        @Test("Explicit and CLI default model rejection follows the lighter chain and reports its source",
              arguments: ["gpt-6.1-sol", ""])
        func retriesUnsupportedModel(model: String) async throws {
            let root = FileManager.default.temporaryDirectory.appending(path: "codex-fallback-\(UUID())")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let executable = root.appending(path: "fake-codex")
            let script = #"""
            #!/bin/sh
            while [ "$#" -gt 0 ]; do
              if [ "$1" = "--model" ]; then shift; model="$1"; fi
              shift
            done
            echo "${model:-CLI default}" >> attempts
            if [ "$model" != "gpt-6-luna" ]; then
              echo "{\"type\":\"error\",\"message\":\"The '${model:-gpt-6.1-sol}' model is not supported when using Codex with a ChatGPT account.\"}"
              exit 1
            fi
            echo '{"type":"item.completed","item":{"type":"agent_message","text":"VERIFIED"}}'
            echo '{"type":"turn.completed","usage":{"input_tokens":10,"output_tokens":5}}'
            """#
            try script.write(to: executable, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            let notices = FallbackNotices()
            let savedModel = ReviewModelSettings.singlePassModel(for: .codex)
            let result = await ReviewProviderFunctionality.run(
                provider: CodexProvider(),
                request: ReviewProviderRequest(operation: .review, prURL: URL(string: "https://github.com/o/r/pull/1")!,
                    prompt: "Verify selected claims", model: ReviewModelSettings.flagValue(model), effort: nil,
                    agentContext: .init(scope: .projectAndUser, loadMCP: false, restrictTools: false)),
                executablePath: executable, workingDirectory: root, repoPath: nil, reviewKey: UUID().uuidString,
                onOutput: { _ in }, onToolCall: { _ in }, onUsage: { _ in },
                allowModelFallback: true, onModelFallback: { previous, next in await notices.append(next, from: previous) }
            )
            guard case .success(let output) = result else { Issue.record("Fallback did not complete"); return }
            #expect(output.text == "VERIFIED")
            #expect(output.model == "gpt-6-luna")
            #expect(await notices.models == ["gpt-6-sol", "gpt-6-luna"])
            #expect(await notices.sources == [model.isEmpty ? "CLI default (gpt-6.1-sol)" : model, "gpt-6-sol"])
            #expect(try String(contentsOf: root.appending(path: "attempts"), encoding: .utf8)
                == "\(model.isEmpty ? "CLI default" : model)\ngpt-6-sol\ngpt-6-luna\n")
            // A fallback is a per-run decision; the saved model preference is not rewritten.
            #expect(ReviewModelSettings.singlePassModel(for: .codex) == savedModel)
        }

        @Test("Default model failures use only a recognized rejected model, excluding arbitrary error text",
              arguments: ["gpt-6.1-sol", "gpt-6-sol", "gpt-6-luna", "gpt-5.6-luna", "unknown"])
        func resolvesRejectedDefault(model: String) {
            let request = ReviewProviderRequest(operation: .review, prURL: URL(string: "about:blank")!,
                prompt: "", model: "", effort: nil,
                agentContext: .init(scope: .projectAndUser, loadMCP: false, restrictTools: false))
            let error = OrchestratorError.providerReportedError("private-error-text: The '\(model)' model is not supported with this account")
            let provider: any PRReviewProvider = CodexProvider()
            let candidates = provider.fallbackModels(for: request, after: error)
            #expect(!candidates.contains(model))
            #expect(provider.fallbackSourceLabel(for: request, after: error)
                == (model == "unknown" ? "CLI default" : "CLI default (\(model))"))
            switch model {
            case "gpt-6.1-sol", "unknown": #expect(candidates == ["gpt-6-sol", "gpt-6-luna", "gpt-5.6-luna"])
            case "gpt-6-sol": #expect(candidates == ["gpt-6-luna", "gpt-5.6-luna"])
            case "gpt-6-luna": #expect(candidates == ["gpt-5.6-luna"])
            default: #expect(candidates.isEmpty)
            }
        }

        @Test("Fallback only handles model availability, never authentication or quota")
        func classifiesModelFailures() {
            let request = ReviewProviderRequest(operation: .review, prURL: URL(string: "about:blank")!,
                prompt: "", model: "gpt-6.1-sol", effort: nil,
                agentContext: .init(scope: .projectAndUser, loadMCP: false, restrictTools: false))
            let provider = CodexProvider()
            #expect(provider.fallbackModels(for: request, after: OrchestratorError.providerReportedError(
                "The model is not supported when using Codex with a ChatGPT account"))
                == ["gpt-6-sol", "gpt-6-luna", "gpt-5.6-luna"])
            for message in ["Unauthorized", "Model quota exceeded", "Rate limit", "Connection lost", "Unsupported tool"] {
                #expect(provider.fallbackModels(for: request, after: OrchestratorError.providerReportedError(message)).isEmpty)
            }
            #expect(provider.fallbackModels(for: request, after: OrchestratorError.cancelled).isEmpty)
            #expect(ClaudeCodeProvider().fallbackModels(for: request, after: OrchestratorError.providerReportedError("Model not available")).isEmpty)
        }

        @Test("Has correct name and icon")
        func hasCorrectProperties() {
            let provider = CodexProvider()
            #expect(provider.name == "Codex CLI")
            #expect(provider.icon == "terminal")
            #expect(provider.executableName == "codex")
        }

        @Test("Retries are bounded and stop on cancellation or partial work", arguments: ["disabled", "after-tools", "after-usage", "exhausted", "cancelled", "auth"])
        func boundsFallback(mode: String) async throws {
            let root = FileManager.default.temporaryDirectory.appending(path: "codex-bounds-\(UUID())")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let executable = root.appending(path: "fake-codex")
            let script = """
            #!/bin/sh
            echo attempt >> attempts
            if [ '\(mode)' = 'after-tools' ]; then
              echo '{"type":"item.started","item":{"type":"command_execution","command":"read"}}'
            fi
            if [ '\(mode)' = 'after-usage' ]; then
              echo '{"type":"turn.completed","usage":{"input_tokens":10,"output_tokens":5}}'
            fi
            if [ '\(mode)' = 'auth' ]; then
              echo '{"type":"error","message":"Unauthorized: please login"}'
            else
              echo '{"type":"error","message":"The model is not supported with this account"}'
            fi
            exit 1
            """
            try script.write(to: executable, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            let prNumber = UUID().uuidString
            let key = ReviewProcessRegistry.key(prNumber: prNumber, repoPath: "test/repo")
            defer { ReviewProcessRegistry.shared.finish(key) }
            let notices = FallbackNotices()
            let result = await ReviewProviderFunctionality.run(
                provider: CodexProvider(),
                request: ReviewProviderRequest(operation: .review, prURL: URL(string: "https://github.com/o/r/pull/1")!,
                    prompt: "Verify", model: "gpt-6.1-sol", effort: nil,
                    agentContext: .init(scope: .projectAndUser, loadMCP: false, restrictTools: false)),
                executablePath: executable, workingDirectory: root, repoPath: nil, reviewKey: key,
                onOutput: { _ in }, onToolCall: { _ in }, onUsage: { _ in },
                allowModelFallback: mode != "disabled",
                onModelFallback: { _, next in
                    await notices.append(next)
                    if mode == "cancelled" { ReviewProcessRegistry.shared.cancel(prNumber: prNumber, repoPath: "test/repo") }
                }
            )
            guard case .failure = result else { Issue.record("Expected rejected verification"); return }
            let lines = try String(contentsOf: root.appending(path: "attempts"), encoding: .utf8).split(separator: "\n")
            #expect(lines.count == (mode == "exhausted" ? 4 : 1))
            #expect(await notices.models.count == (mode == "exhausted" ? 3 : mode == "cancelled" ? 1 : 0))
        }

        @Test("Builds correct arguments")
        func buildsCorrectArguments() {
            let provider = CodexProvider()
            let url = URL(string: "https://github.com/owner/repo/pull/123")!
            let prompt = "Review this PR"

            let args = provider.buildArguments(prURL: url, prompt: prompt)

            #expect(args.prefix(2) == ["exec", "--json"])
            #expect(args.contains("--skip-git-repo-check"))
            #expect(args.contains("sandbox_mode=\"read-only\""))
            #expect(args.contains("approval_policy=\"never\""))
            #expect(args.contains("web_search=\"disabled\""))
            #expect(args.contains("mcp_servers={}"))
            #expect(args.contains(prompt))
        }

        @Test("Codex accepts native project and personal AGENTS instructions")
        func validatesSupportedInstructionContext() {
            let provider = CodexProvider()
            #expect(provider.agentContextValidationIssue(for: ReviewAgentContextConfiguration(
                scope: .projectAndUser, loadMCP: false, restrictTools: true
            )) == nil)
            #expect(provider.capabilities.contains(.agentContext))
        }

        @Test("Codex automatically continues with its native instruction scope and reports a warning")
        func appliesNativeInstructionScope() {
            let provider = CodexProvider()
            let configured = ReviewAgentContextConfiguration(scope: .project, loadMCP: false, restrictTools: true)

            let adapter: any PRReviewProvider = provider
            let resolved = adapter.resolvedAgentContext(configured)

            #expect(resolved.configuration.scope == .projectAndUser)
            #expect(resolved.configuration.loadMCP == configured.loadMCP)
            #expect(resolved.warning?.contains("repository and personal instructions") == true)
            #expect(provider.agentContextValidationIssue(for: resolved.configuration) == nil)
        }

        @Test("Codex investigations and resumes proceed with an instruction-scope warning")
        func investigationAndResumeUseNativeScopeWithWarning() {
            let provider: any PRReviewProvider = CodexProvider()
            for scope in [InstructionFileScope.none, .project] {
                let configured = ReviewAgentContextConfiguration(scope: scope, loadMCP: false, restrictTools: true)
                let resolved = provider.resolvedAgentContext(configured)
                #expect(configured.scope == scope)
                #expect(resolved.warning != nil)
                for operation in [ReviewProviderOperation.review, .resume(sessionId: "saved-session")] {
                    let request = ReviewProviderRequest(operation: operation,
                        prURL: URL(string: "https://github.com/owner/repo/pull/1")!,
                        prompt: "investigate", model: nil, effort: nil, agentContext: resolved.configuration)
                    let invocation = provider.makeInvocation(request: request,
                        executablePath: URL(fileURLWithPath: "/usr/bin/codex"),
                        workingDirectory: nil, repoPath: "owner/repo")
                    guard case .success = invocation else {
                        Issue.record("An instruction-scope warning must allow investigations and resumes")
                        continue
                    }
                }
            }
        }

        @Test("Codex rejects instruction scopes it cannot enforce")
        func rejectsUnsupportedInstructionScopes() {
            let provider = CodexProvider()
            for scope in [InstructionFileScope.none, .project] {
                let issue = provider.agentContextValidationIssue(for: ReviewAgentContextConfiguration(
                    scope: scope, loadMCP: false, restrictTools: true
                ))
                #expect(issue == .unsupportedInstructionScope(scope))
                #expect(issue?.supportsOneRunInstructionScopeOverride == true)
            }
        }

        @Test("Codex rejects enabled MCP when tool restrictions are requested")
        func rejectsUnrestrictedMCP() {
            let provider = CodexProvider()
            let issue = provider.agentContextValidationIssue(for: ReviewAgentContextConfiguration(
                scope: .projectAndUser, loadMCP: true, restrictTools: true
            ))
            #expect(issue == .restrictedMCPTools)
            #expect(issue?.supportsOneRunInstructionScopeOverride == false)
        }

        @Test("Codex refuses a review before launching with unsupported context")
        func refusesUnsupportedContextAtInvocationBoundary() {
            let request = ReviewProviderRequest(
                operation: .review,
                prURL: URL(string: "https://github.com/owner/repo/pull/1")!,
                prompt: "review",
                model: nil,
                effort: nil,
                agentContext: ReviewAgentContextConfiguration(scope: .project, loadMCP: false, restrictTools: true)
            )
            let result = CodexProvider().makeInvocation(
                request: request,
                executablePath: URL(fileURLWithPath: "/usr/bin/codex"),
                workingDirectory: nil,
                repoPath: "owner/repo"
            )
            guard case .failure = result else {
                Issue.record("Expected an unsupported context to fail before process launch")
                return
            }
        }

        @Test("Duplicate checks use Codex JSONL in read-only mode")
        func buildsDeduplicationArguments() {
            let args = CodexProvider().buildDeduplicationArguments(prompt: "classify", model: "gpt-5.6-luna")
            #expect(Array(args.prefix(2)) == ["exec", "--json"])
            #expect(args.contains("sandbox_mode=\"read-only\""))
            #expect(args.contains("approval_policy=\"never\""))
            #expect(args.contains("--model"))
            #expect(args.contains("gpt-5.6-luna"))
            #expect(args.contains("classify"))
        }

        @Test("Passes model and reasoning effort to Codex")
        func passesModelAndEffort() {
            let args = CodexProvider().buildArguments(
                prURL: URL(string: "https://github.com/o/r/pull/1")!, prompt: "p",
                model: "gpt-5-codex", effort: "high"
            )
            #expect(args.contains("--model"))
            #expect(args.contains("gpt-5-codex"))
            #expect(args.contains("model_reasoning_effort=\"high\""))
        }

        @Test("Resumes a Codex session with exec resume")
        func resumesSession() {
            let args = CodexProvider().buildResumeArguments(
                sessionId: "thread-123", prompt: "follow up", model: nil, effort: nil,
                agentContext: ReviewAgentContextSettings.configuration()
            )
            #expect(Array(args.prefix(3)) == ["exec", "resume", "thread-123"])
            #expect(args.contains("--skip-git-repo-check"))
            #expect(args.contains("follow up"))
        }

        @Test("Finds Codex in the user-local bin")
        func codexSearchPathsIncludeUserLocalBin() {
            #expect(ExecutableFinder.codexPaths.contains(NSHomeDirectory() + "/.local/bin/codex"))
        }
    }

    @Suite("Codex JSONL Parser")
    struct CodexStreamParserTests {
        @Test("Parses thread, command, final message, and usage events")
        func parsesEvents() {
            let thread = CodexStreamParser.parseLine("{\"type\":\"thread.started\",\"thread_id\":\"t-1\"}")
            #expect(thread == [.session("t-1")])

            let command = CodexStreamParser.parseLine("{\"type\":\"item.started\",\"item\":{\"type\":\"command_execution\",\"command\":\"git diff\"}}")
            #expect(command == [.toolCall(ReviewToolCall(name: "Bash", summary: "git diff"))])

            let message = CodexStreamParser.parseLine("{\"type\":\"item.completed\",\"item\":{\"type\":\"agent_message\",\"text\":\"Looks good\"}}")
            #expect(message == [.result("Looks good", isError: false, usage: nil)])

            let cliNotice = CodexStreamParser.parseLine("Reading additional input from stdin...")
            #expect(cliNotice == [.progress("Reading additional input from stdin...\n")])

            let completed = CodexStreamParser.parseLine("{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":12,\"cached_input_tokens\":4,\"cache_write_input_tokens\":3,\"output_tokens\":7}}", model: "gpt-5.6-sol")
            guard case .result(_, let isError, let usage?)? = completed.first else {
                Issue.record("Expected a completed turn with usage"); return
            }
            #expect(!isError)
            #expect(usage.inputTokens == 8, "Codex's 12 input tokens include the 4 cached ones")
            #expect(usage.cacheReadTokens == 4)
            #expect(usage.cacheCreationTokens == 3)
            #expect(usage.outputTokens == 7)
            #expect(usage.turns == 1)
            #expect(usage.models == ["gpt-5.6-sol"])
            #expect(usage.costIsEstimated)
        }

        @Test("Estimates Codex pricing from uncached, cached and output tokens")
        func estimatesPricing() {
            let event = "{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":1000000,\"cached_input_tokens\":500000,\"output_tokens\":100000}}"
            guard case .result(_, _, let usage?)? = CodexStreamParser.parseLine(event, model: "gpt-5.6-sol").first else {
                Issue.record("Expected usage"); return
            }
            // 0.5M uncached × $4 + 0.5M cached × $0.40 + 0.1M output × $20; input_tokens includes the cached
            #expect(abs(usage.costUSD - 4.2) < 0.0001)
            #expect(usage.formattedCost == "≈$4.20")
        }

        @Test("Unknown Codex defaults remain cost-unavailable")
        func unknownModelHasNoFalseCost() {
            let event = "{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":1000000,\"cached_input_tokens\":500000,\"output_tokens\":100000}}"
            guard case .result(_, _, let usage?)? = CodexStreamParser.parseLine(event).first else {
                Issue.record("Expected usage"); return
            }
            #expect(usage.costUSD == 0)
            #expect(!usage.costIsEstimated)
            #expect(usage.formattedCost == "Cost unavailable")
        }

        @Test("Buffers partial JSONL events")
        func buffersPartialLines() {
            var parser = CodexStreamParser()
            #expect(parser.feed("{\"type\":\"thread.started\"").isEmpty)
            #expect(parser.feed(",\"thread_id\":\"t-1\"}\n") == [.session("t-1")])
        }

        @Test("Provider stdin notice is not a Codex review item")
        func ignoresStdinNoticeAsReviewText() {
            let notice = "Reading additional input from stdin..."
            #expect(CodexStreamParser.parseLine(notice) == [.progress(notice + "\n")])
        }
    }

    // MARK: - Custom Provider Tests

    @Suite("Custom Provider")
    struct CustomProviderTests {

        @Test("Extracts executable name from command")
        func extractsExecutableName() {
            let provider = CustomProvider(customCommand: "my-tool --flag", customArguments: "")
            #expect(provider.executableName == "my-tool")
        }

        @Test("Handles single word command")
        func handlesSingleWordCommand() {
            let provider = CustomProvider(customCommand: "mytool", customArguments: "")
            #expect(provider.executableName == "mytool")
        }

        @Test("Handles empty command")
        func handlesEmptyCommand() {
            let provider = CustomProvider(customCommand: "", customArguments: "")
            #expect(provider.executableName == "")
            #expect(!provider.isAvailable)
        }

        @Test("Replaces URL placeholder")
        func replacesUrlPlaceholder() {
            let provider = CustomProvider(customCommand: "tool", customArguments: "--url {url}")
            let url = URL(string: "https://github.com/owner/repo/pull/123")!

            let args = provider.buildArguments(prURL: url, prompt: "test")

            #expect(args.contains("--url"))
            #expect(args.contains("https://github.com/owner/repo/pull/123"))
            #expect(!args.contains("{url}"))
        }

        @Test("Replaces prompt placeholder")
        func replacesPromptPlaceholder() {
            let provider = CustomProvider(customCommand: "tool", customArguments: "-p {prompt}")
            let url = URL(string: "https://github.com/test/test/pull/1")!
            let prompt = "Review this code"

            let args = provider.buildArguments(prURL: url, prompt: prompt)

            #expect(args == ["-p", prompt])
            #expect(!args.contains("{prompt}"))
        }

        @Test("Replaces multiple placeholders")
        func replacesMultiplePlaceholders() {
            let provider = CustomProvider(customCommand: "tool", customArguments: "--url {url} --prompt {prompt}")
            let url = URL(string: "https://github.com/owner/repo/pull/42")!
            let prompt = "Check"

            let args = provider.buildArguments(prURL: url, prompt: prompt)

            #expect(args.contains("https://github.com/owner/repo/pull/42"))
            #expect(args.contains("Check"))
        }

        @Test("Uses prompt as fallback when no arguments")
        func usesPromptAsFallback() {
            let provider = CustomProvider(customCommand: "tool", customArguments: "")
            let url = URL(string: "https://github.com/test/test/pull/1")!
            let prompt = "Fallback prompt"

            let args = provider.buildArguments(prURL: url, prompt: prompt)

            #expect(args == [prompt])
        }

        @Test("Has correct static properties")
        func hasCorrectProperties() {
            let provider = CustomProvider(customCommand: "test", customArguments: "")
            #expect(provider.name == "Custom Command")
            #expect(provider.icon == "command")
        }
    }

    // MARK: - Provider Manager Tests

    @Suite("Provider Manager")
    @MainActor
    struct ProviderManagerTests {

        @Test("Defaults to Claude Code provider")
        func defaultsToClaudeCode() {
            let testDefaults = UserDefaults(suiteName: "test.prreview.defaults1")!
            testDefaults.removePersistentDomain(forName: "test.prreview.defaults1")

            let manager = PRReviewProviderManager(defaults: testDefaults)

            #expect(manager.selectedProviderType == .claudeCode)
        }

        @Test("Returns correct provider for type")
        func returnsCorrectProvider() {
            let testDefaults = UserDefaults(suiteName: "test.prreview.defaults2")!
            testDefaults.removePersistentDomain(forName: "test.prreview.defaults2")

            let manager = PRReviewProviderManager(defaults: testDefaults)

            let claudeProvider = manager.provider(for: .claudeCode)
            #expect(claudeProvider.name == "Claude Code")

            let codexProvider = manager.provider(for: .codex)
            #expect(codexProvider.name == "Codex CLI")

            let customProvider = manager.provider(for: .custom)
            #expect(customProvider.name == "Custom Command")
        }

        @Test("Persists provider selection")
        func persistsSelection() {
            let testDefaults = UserDefaults(suiteName: "test.prreview.defaults3")!
            testDefaults.removePersistentDomain(forName: "test.prreview.defaults3")

            let manager1 = PRReviewProviderManager(defaults: testDefaults)
            manager1.selectedProviderType = .codex

            let manager2 = PRReviewProviderManager(defaults: testDefaults)
            #expect(manager2.selectedProviderType == .codex)
        }

        @Test("A repository provider override wins over the app default")
        func repositoryOverrideWins() {
            let defaults = UserDefaults(suiteName: "test.prreview.repository-provider")!
            defaults.removePersistentDomain(forName: "test.prreview.repository-provider")
            let manager = PRReviewProviderManager(defaults: defaults)
            manager.selectedProviderType = .claudeCode
            RepositoryOverrideIndex.update(from: [
                ConfiguredRepository(displayName: "Codex repo", owner: "o", repoName: "r", reviewProvider: .codex)
            ])
            #expect(manager.provider(forRepoPath: "o/r").name == "Codex CLI")
            RepositoryOverrideIndex.update(from: [])
        }

        @Test("Persists custom command")
        func persistsCustomCommand() {
            let testDefaults = UserDefaults(suiteName: "test.prreview.defaults4")!
            testDefaults.removePersistentDomain(forName: "test.prreview.defaults4")

            let manager1 = PRReviewProviderManager(defaults: testDefaults)
            manager1.customCommand = "my-custom-tool"

            let manager2 = PRReviewProviderManager(defaults: testDefaults)
            #expect(manager2.customCommand == "my-custom-tool")
        }

        @Test("Persists custom arguments")
        func persistsCustomArguments() {
            let testDefaults = UserDefaults(suiteName: "test.prreview.defaults5")!
            testDefaults.removePersistentDomain(forName: "test.prreview.defaults5")

            let manager1 = PRReviewProviderManager(defaults: testDefaults)
            manager1.customArguments = "--review {url}"

            let manager2 = PRReviewProviderManager(defaults: testDefaults)
            #expect(manager2.customArguments == "--review {url}")
        }

        @Test("Persists provider-owned configuration")
        func persistsProviderConfiguration() {
            let defaults = UserDefaults(suiteName: "test.prreview.provider-configuration")!
            defaults.removePersistentDomain(forName: "test.prreview.provider-configuration")
            let configuration = PRReviewProviderConfiguration(values: [
                "endpoint": "https://api.example.test/v1",
                "account": "work"
            ])

            let manager1 = PRReviewProviderManager(defaults: defaults)
            manager1.providerConfigurations = [PRReviewProviderType.codex.rawValue: configuration]

            let manager2 = PRReviewProviderManager(defaults: defaults)
            #expect(manager2.provider(for: .codex).configuration == configuration)
        }

        @Test("Repository provider configuration overrides the app configuration")
        func repositoryProviderConfigurationWins() {
            let defaults = UserDefaults(suiteName: "test.prreview.repository-configuration")!
            defaults.removePersistentDomain(forName: "test.prreview.repository-configuration")
            let appConfiguration = PRReviewProviderConfiguration(values: ["account": "personal"])
            let repositoryConfiguration = PRReviewProviderConfiguration(values: ["account": "work"])
            let manager = PRReviewProviderManager(defaults: defaults)
            manager.selectedProviderType = .codex
            manager.providerConfigurations = [PRReviewProviderType.codex.rawValue: appConfiguration]

            RepositoryOverrideIndex.update(from: [
                ConfiguredRepository(
                    displayName: "Codex repo",
                    owner: "o",
                    repoName: "r",
                    reviewProvider: .codex,
                    providerConfigurations: [PRReviewProviderType.codex.rawValue: repositoryConfiguration]
                )
            ])
            defer { RepositoryOverrideIndex.update(from: []) }

            #expect(manager.provider(forRepoPath: "o/r").configuration == repositoryConfiguration)
            #expect(manager.provider(forRepoPath: "o/other").configuration == appConfiguration)
        }

        @Test("Legacy repositories decode with empty provider configurations")
        func legacyRepositoryDecodesProviderConfiguration() throws {
            let json = """
            {"id":"6D2B6C2E-6C5E-4C6B-9B7A-1B2C3D4E5F60","displayName":"Sample","owner":"o","repoName":"r"}
            """
            let repository = try JSONDecoder().decode(ConfiguredRepository.self, from: Data(json.utf8))
            #expect(repository.providerConfigurations.isEmpty)
        }

        @Test("Reset to defaults works")
        func resetToDefaultsWorks() {
            let testDefaults = UserDefaults(suiteName: "test.prreview.defaults6")!
            testDefaults.removePersistentDomain(forName: "test.prreview.defaults6")

            let manager = PRReviewProviderManager(defaults: testDefaults)
            manager.selectedProviderType = .custom
            manager.customCommand = "custom-tool"
            manager.customArguments = "--custom-arg"

            manager.resetToDefaults()

            #expect(manager.selectedProviderType == .claudeCode)
            #expect(manager.customCommand == "")
            #expect(manager.customArguments == "--prompt {prompt}")
        }

        @Test("Default custom arguments include prompt placeholder")
        func defaultCustomArgumentsHavePrompt() {
            let testDefaults = UserDefaults(suiteName: "test.prreview.defaults7")!
            testDefaults.removePersistentDomain(forName: "test.prreview.defaults7")

            let manager = PRReviewProviderManager(defaults: testDefaults)

            #expect(manager.customArguments.contains("{prompt}"))
        }
    }

    // MARK: - Prompt Builder Tests

    @Suite("PR Review Prompt Builder")
    struct PromptBuilderTests {

        @Test("Includes PR URL in prompt")
        func includesPRUrl() {
            let url = URL(string: "https://github.com/owner/repo/pull/456")!
            let prompt = PRReviewPromptBuilder.buildPrompt(prURL: url)

            #expect(prompt.contains("https://github.com/owner/repo/pull/456"))
        }

        @Test("Includes review guidelines")
        func includesGuidelines() {
            let url = URL(string: "https://github.com/test/test/pull/1")!
            let prompt = PRReviewPromptBuilder.buildPrompt(prURL: url)

            #expect(prompt.contains("REVIEW GUIDELINES"))
            #expect(prompt.contains("FOCUS AREAS"))
        }

        @Test("Includes recommendation parser instructions")
        func includesRecommendationInstructions() {
            let url = URL(string: "https://github.com/test/test/pull/1")!
            let prompt = PRReviewPromptBuilder.buildPrompt(prURL: url)

            // Should include structured recommendation format
            #expect(prompt.contains("recommendations"))
        }

        @Test("Preset placeholder replacement includes URL")
        func presetPlaceholderReplacesURL() {
            let url = URL(string: "https://github.com/owner/repo/pull/99")!
            let prompt = PRReviewPromptBuilder.buildPrompt(prURL: url, preset: BuiltInPresets.thoroughPreset)

            #expect(prompt.contains("https://github.com/owner/repo/pull/99"))
            #expect(!prompt.contains("{url}"))
        }

        @Test("Focus areas included when enabled")
        func focusAreasIncluded() {
            let url = URL(string: "https://github.com/test/test/pull/1")!
            let prompt = PRReviewPromptBuilder.buildPrompt(prURL: url, preset: BuiltInPresets.securityPreset)

            #expect(prompt.contains("Security"))
            #expect(prompt.contains("injection vulnerabilities"))
        }

        @Test("Focus areas excluded when not enabled")
        func focusAreasExcluded() {
            let url = URL(string: "https://github.com/test/test/pull/1")!
            let prompt = PRReviewPromptBuilder.buildPrompt(prURL: url, preset: BuiltInPresets.quickPreset)

            // Quick preset does not include documentation or style
            #expect(!prompt.contains("### Documentation"))
            #expect(!prompt.contains("### Code Style"))
        }

        @Test("Recommendation format always present regardless of preset")
        func recommendationFormatAlwaysPresent() {
            let url = URL(string: "https://github.com/test/test/pull/1")!

            for preset in BuiltInPresets.all {
                let prompt = PRReviewPromptBuilder.buildPrompt(prURL: url, preset: preset)
                #expect(prompt.contains("<recommendations>"), "Missing recommendation format in \(preset.name)")
            }
        }

        @Test("Feedback section injected when provided")
        func feedbackInjected() {
            let url = URL(string: "https://github.com/test/test/pull/1")!
            let feedback = "## Previously Rejected: avoid style nitpicks"
            let prompt = PRReviewPromptBuilder.buildPrompt(prURL: url, feedbackSection: feedback)

            #expect(prompt.contains("avoid style nitpicks"))
        }

        @Test("Custom instructions included in prompt")
        func customInstructionsIncluded() {
            let url = URL(string: "https://github.com/test/test/pull/1")!
            var preset = BuiltInPresets.defaultPreset
            preset.customInstructions = "Pay special attention to thread safety"

            let prompt = PRReviewPromptBuilder.buildPrompt(prURL: url, preset: preset)

            #expect(prompt.contains("Pay special attention to thread safety"))
            #expect(prompt.contains("ADDITIONAL INSTRUCTIONS"))
        }

        @Test("Backward compat: default buildPrompt still works")
        func backwardCompatBuildPrompt() {
            let url = URL(string: "https://github.com/test/test/pull/1")!
            let prompt = PRReviewPromptBuilder.buildPrompt(prURL: url)

            // The default Balanced preset covers bugs, security, performance and test gaps.
            #expect(prompt.contains("Bugs & Logic"))
            #expect(prompt.contains("Security"))
            #expect(prompt.contains("Performance"))
            #expect(prompt.contains("Test Coverage"))
            #expect(!prompt.contains("Code Style"))
        }
    }

    // MARK: - Focus Area Prompt Tests

    @Suite("Focus Area Prompt Builder")
    struct FocusAreaPromptTests {

        @Test("Focus area prompt scoped to single area")
        func scopedToSingleArea() {
            let url = URL(string: "https://github.com/owner/repo/pull/42")!
            let prompt = PRReviewPromptBuilder.buildFocusAreaPrompt(
                prURL: url,
                focusArea: .security,
                preset: BuiltInPresets.defaultPreset
            )

            // Should contain the scoped focus area
            #expect(prompt.contains("### Security"))
            #expect(prompt.contains("injection vulnerabilities"))

            // Should NOT contain other focus areas
            #expect(!prompt.contains("### Bugs & Logic"))
            #expect(!prompt.contains("### Performance"))
            #expect(!prompt.contains("### Code Style"))
        }

        @Test("Focus area prompt includes parallel preamble")
        func includesParallelPreamble() {
            let url = URL(string: "https://github.com/owner/repo/pull/42")!
            let prompt = PRReviewPromptBuilder.buildFocusAreaPrompt(
                prURL: url,
                focusArea: .bugs,
                preset: BuiltInPresets.defaultPreset
            )

            #expect(prompt.contains("parallel review agents"))
            #expect(prompt.contains("PRIMARY responsibility"))
        }

        @Test("Focus area prompt includes SCOPE BOUNDARIES text")
        func includesScopeBoundaries() {
            let url = URL(string: "https://github.com/owner/repo/pull/42")!
            let prompt = PRReviewPromptBuilder.buildFocusAreaPrompt(
                prURL: url,
                focusArea: .bugs,
                preset: BuiltInPresets.defaultPreset
            )

            #expect(prompt.contains("SCOPE BOUNDARIES"))
        }

        @Test("Focus area prompt includes cross-area annotation guidance")
        func includesCrossAreaGuidance() {
            let url = URL(string: "https://github.com/owner/repo/pull/42")!
            let prompt = PRReviewPromptBuilder.buildFocusAreaPrompt(
                prURL: url,
                focusArea: .security,
                preset: BuiltInPresets.defaultPreset
            )

            #expect(prompt.contains("note the cross-area relevance"))
        }

        @Test("Focus area prompt mentions consolidation agent")
        func mentionsConsolidationAgent() {
            let url = URL(string: "https://github.com/owner/repo/pull/42")!
            let prompt = PRReviewPromptBuilder.buildFocusAreaPrompt(
                prURL: url,
                focusArea: .performance,
                preset: BuiltInPresets.defaultPreset
            )

            #expect(prompt.contains("consolidation agent"))
        }

        @Test("Scope boundaries NOT present in single-pass prompt")
        func scopeBoundariesNotInSinglePass() {
            let url = URL(string: "https://github.com/owner/repo/pull/42")!
            let prompt = PRReviewPromptBuilder.buildPrompt(prURL: url)

            #expect(!prompt.contains("SCOPE BOUNDARIES"))
            #expect(!prompt.contains("consolidation agent"))
        }

        @Test("Focus area prompt has recommendation format")
        func hasRecommendationFormat() {
            let url = URL(string: "https://github.com/owner/repo/pull/42")!
            let prompt = PRReviewPromptBuilder.buildFocusAreaPrompt(
                prURL: url,
                focusArea: .performance,
                preset: BuiltInPresets.thoroughPreset
            )

            #expect(prompt.contains("<recommendations>"))
        }

        @Test("Focus area prompt includes URL")
        func includesURL() {
            let url = URL(string: "https://github.com/owner/repo/pull/99")!
            let prompt = PRReviewPromptBuilder.buildFocusAreaPrompt(
                prURL: url,
                focusArea: .testing,
                preset: BuiltInPresets.defaultPreset
            )

            #expect(prompt.contains("https://github.com/owner/repo/pull/99"))
        }

        @Test("Focus area prompt includes custom instructions")
        func includesCustomInstructions() {
            let url = URL(string: "https://github.com/test/test/pull/1")!
            var preset = BuiltInPresets.defaultPreset
            preset.customInstructions = "Check for MVVM violations"

            let prompt = PRReviewPromptBuilder.buildFocusAreaPrompt(
                prURL: url,
                focusArea: .style,
                preset: preset
            )

            #expect(prompt.contains("Check for MVVM violations"))
        }

        @Test("Focus area prompt includes feedback when provided")
        func includesFeedback() {
            let url = URL(string: "https://github.com/test/test/pull/1")!
            let feedback = "## Previous Feedback: avoid nitpicks"

            let prompt = PRReviewPromptBuilder.buildFocusAreaPrompt(
                prURL: url,
                focusArea: .bugs,
                preset: BuiltInPresets.defaultPreset,
                feedbackSection: feedback
            )

            #expect(prompt.contains("avoid nitpicks"))
        }
    }
    @Suite("Local Clone Locator")
    struct LocalCloneLocatorTests {
        /// Temp root with fake checkouts; `origin` is written straight into .git/config
        private func makeRoot() throws -> URL {
            let root = FileManager.default.temporaryDirectory
                .appending(path: "LocalCloneLocatorTests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            return root
        }

        private func makeClone(at path: URL, origin: String?) throws {
            try FileManager.default.createDirectory(at: path.appending(path: ".git"), withIntermediateDirectories: true)
            guard let origin else { return }
            let config = """
            [core]
            \trepositoryformatversion = 0
            [remote "origin"]
            \turl = \(origin)
            \tfetch = +refs/heads/*:refs/remotes/origin/*
            [branch "main"]
            \tremote = origin
            """
            try config.write(to: path.appending(path: ".git/config"), atomically: true, encoding: .utf8)
        }

        @Test("origin URL is read from the git config regardless of spacing or other remotes")
        func parseOrigin() {
            let config = """
            [remote "upstream"]
                url = https://github.com/other/thing.git
            [ remote "origin" ]
                url=git@github.com:o/r.git
            [remote "fork"]
                url = https://github.com/me/r.git
            """
            #expect(LocalCloneLocator.originURL(fromGitConfig: config) == "git@github.com:o/r.git")
            #expect(LocalCloneLocator.originURL(fromGitConfig: "[core]\n\tbare = false\n") == nil)
        }

        @Test("Remote URLs in every common shape map to owner/repo")
        func remoteShapes() {
            for remote in [
                "https://github.com/Owner/Repo.git",
                "https://github.com/Owner/Repo",
                "https://github.com/Owner/Repo/",
                "git@github.com:Owner/Repo.git",
                "ssh://git@github.com/Owner/Repo.git",
                "https://user@bitbucket.org/Owner/Repo.git",
                "ssh://git@gitlab.example.com:2222/Owner/Repo.git"
            ] {
                #expect(LocalCloneLocator.remoteMatches(remote, repoPath: "owner/repo"), "\(remote)")
            }
            #expect(!LocalCloneLocator.remoteMatches("https://github.com/owner/other.git", repoPath: "owner/repo"))
            #expect(LocalCloneLocator.normalizedRepoPath(fromRemote: "nonsense") == nil)
        }

        @Test("Validation names the exact problem")
        func validation() throws {
            let root = try makeRoot()
            defer { try? FileManager.default.removeItem(at: root) }

            #expect(LocalCloneLocator.validate(clonePath: root.appending(path: "nope").path, repoPath: "o/r") == .missing)

            let plain = root.appending(path: "plain")
            try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
            #expect(LocalCloneLocator.validate(clonePath: plain.path, repoPath: "o/r") == .notARepository)

            let hollow = root.appending(path: "hollow")
            try makeClone(at: hollow, origin: nil)
            #expect(LocalCloneLocator.validate(clonePath: hollow.path, repoPath: "o/r") == .noOriginRemote)

            let wrong = root.appending(path: "wrong")
            try makeClone(at: wrong, origin: "https://github.com/x/y.git")
            #expect(LocalCloneLocator.validate(clonePath: wrong.path, repoPath: "o/r") == .wrongRepository(origin: "https://github.com/x/y.git"))

            let good = root.appending(path: "good")
            try makeClone(at: good, origin: "git@github.com:O/R.git")
            #expect(LocalCloneLocator.validate(clonePath: good.path, repoPath: "o/r").isValid)

            // Moved between orgs: same name, other owner, still usable but noted
            let moved = root.appending(path: "moved")
            try makeClone(at: moved, origin: "https://github.com/old-org/r.git")
            let status = LocalCloneLocator.validate(clonePath: moved.path, repoPath: "o/r")
            #expect(status == .validDifferentOwner(origin: "https://github.com/old-org/r.git"))
            #expect(status.isValid)
            #expect(status.note?.contains("owner differs") == true)
        }

        @Test("Linked worktrees resolve their config through gitdir and commondir")
        func worktreeConfig() throws {
            let root = try makeRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            let main = root.appending(path: "main")
            try makeClone(at: main, origin: "https://github.com/o/r.git")
            let wtGitDir = main.appending(path: ".git/worktrees/wt")
            try FileManager.default.createDirectory(at: wtGitDir, withIntermediateDirectories: true)
            try "../..\n".write(to: wtGitDir.appending(path: "commondir"), atomically: true, encoding: .utf8)
            let wt = root.appending(path: "wt")
            try FileManager.default.createDirectory(at: wt, withIntermediateDirectories: true)
            try "gitdir: \(wtGitDir.path)\n".write(to: wt.appending(path: ".git"), atomically: true, encoding: .utf8)

            #expect(LocalCloneLocator.validate(clonePath: wt.path, repoPath: "o/r").isValid)
        }

        @Test("Discovery prefers a main clone, then the shallowest, then alphabetical path")
        func discovery() throws {
            let root = try makeRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            LocalCloneLocator.invalidateCache()

            try makeClone(at: root.appending(path: "zeta"), origin: "https://github.com/o/r.git")
            try makeClone(at: root.appending(path: "alpha"), origin: "https://github.com/o/r.git")
            try makeClone(at: root.appending(path: "other"), origin: "https://github.com/x/y.git")
            try makeClone(at: root.appending(path: "group/nested"), origin: "https://github.com/o/r.git")
            try makeClone(at: root.appending(path: "group/deeper/toodeep"), origin: "https://github.com/o/z.git")

            try makeClone(at: root.appending(path: "aaa-old-org"), origin: "https://github.com/old-org/r.git")

            let found = LocalCloneLocator.discover(repoPath: "O/R", roots: [root.path])
            #expect(found?.path.lastPathComponent == "alpha")   // exact owner beats the alphabetically earlier old-org clone
            #expect(found?.depth == 1)
            // With no exact match the same-name clone is used and the resolution carries a note
            let movedOnly = LocalCloneLocator.resolve(for: ConfiguredRepository(displayName: "R", owner: "new-org", repoName: "r"), roots: [root.path])
            #expect(movedOnly?.path.lastPathComponent == "aaa-old-org")
            #expect(movedOnly?.note?.contains("owner differs") == true)
            #expect(LocalCloneLocator.discover(repoPath: "x/y", roots: [root.path])?.path.lastPathComponent == "other")
            // Depth 3 is out of range
            #expect(LocalCloneLocator.discover(repoPath: "o/z", roots: [root.path]) == nil)
            #expect(LocalCloneLocator.discover(repoPath: "o/missing", roots: [root.path]) == nil)

            // A worktree at depth 1 loses to a main clone at depth 2
            LocalCloneLocator.invalidateCache()
            let root2 = try makeRoot()
            defer { try? FileManager.default.removeItem(at: root2) }
            let main = root2.appending(path: "group/main")
            try makeClone(at: main, origin: "https://github.com/o/r.git")
            let wtGitDir = main.appending(path: ".git/worktrees/wt")
            try FileManager.default.createDirectory(at: wtGitDir, withIntermediateDirectories: true)
            try "../..\n".write(to: wtGitDir.appending(path: "commondir"), atomically: true, encoding: .utf8)
            let wt = root2.appending(path: "aaa-worktree")
            try FileManager.default.createDirectory(at: wt, withIntermediateDirectories: true)
            try "gitdir: \(wtGitDir.path)\n".write(to: wt.appending(path: ".git"), atomically: true, encoding: .utf8)
            let best = LocalCloneLocator.discover(repoPath: "o/r", roots: [root2.path])
            #expect(best?.path.lastPathComponent == "main")
            #expect(best?.isMainClone == true)
        }

        @Test("A configured path wins when valid and blocks discovery when broken")
        func resolvePrecedence() throws {
            let root = try makeRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            LocalCloneLocator.invalidateCache()
            try makeClone(at: root.appending(path: "found"), origin: "https://github.com/o/r.git")
            let elsewhere = root.appending(path: "elsewhere-parent/explicit")
            try makeClone(at: elsewhere, origin: "https://github.com/o/r.git")

            var repo = ConfiguredRepository(displayName: "R", owner: "o", repoName: "r")
            let discovered = LocalCloneLocator.resolve(for: repo, roots: [root.path])
            #expect(discovered?.path.lastPathComponent == "found")
            #expect(discovered?.source == .discovered(root: root.path))

            repo.localPath = elsewhere.path
            let explicit = LocalCloneLocator.resolve(for: repo, roots: [root.path])
            #expect(explicit?.path.path == elsewhere.path)
            #expect(explicit?.source == .configured)

            repo.localPath = root.appending(path: "hollow").path
            try makeClone(at: root.appending(path: "hollow"), origin: nil)
            #expect(LocalCloneLocator.resolve(for: repo, roots: [root.path]) == nil)
        }
    }

}

@Suite("Review Conversation Tests")
struct ReviewConversationTests {
    @Test("Reply and resolution requests use GitHub conversation endpoints")
    func buildsConversationActionArguments() throws {
        let reply = try #require(ReviewConversationService.replyArguments(
            repoPath: "octo/project", prNumber: "17", commentDatabaseID: 123, body: "Looks good"
        ))
        #expect(reply == ["api", "repos/octo/project/pulls/17/comments/123/replies", "--method", "POST", "-f", "body=Looks good"])
        #expect(ReviewConversationService.replyArguments(
            repoPath: "octo/project", prNumber: "0", commentDatabaseID: 123, body: "x"
        ) == nil)
        #expect(ReviewConversationService.resolutionArguments(threadID: "PRRT_kw123", isResolved: true).last?.contains("resolveReviewThread") == true)
        #expect(ReviewConversationService.resolutionArguments(threadID: "PRRT_kw123", isResolved: false).last?.contains("unresolveReviewThread") == true)
    }

    private let capturedAt = Date(timeIntervalSince1970: 1_700_000_000)

    private static func fixture(_ name: String) throws -> Data {
        let bundle = Bundle(for: ReviewConversationFixtureBundleToken.self)
        let url = try #require(bundle.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    @Test("Shared GraphQL fixture keeps lanes, thread state, locations and bot identity")
    func parsesConversationSnapshot() throws {
        let snapshot = try ReviewConversationService.parse(Self.fixture("review-conversation-graphql"), capturedAt: capturedAt)

        #expect(snapshot.capturedAt == capturedAt)
        #expect(snapshot.commits.first?.id == "abc123")
        #expect(snapshot.commits.first?.author == "mira")
        #expect(!snapshot.isTruncated)
        #expect(snapshot.threads.count == 6)
        #expect(snapshot.commentCount == 7)
        #expect(snapshot.openThreadCount == 2)
        let bot = try #require(snapshot.threads.first { $0.id == "PRRT_bot_3001" })
        #expect(bot.filePath == "Sources/Cache.swift")
        #expect(bot.line == 27)
        #expect(bot.comments.first?.authorKind == .bot)
        let human = try #require(snapshot.threads.first { $0.id == "PRRT_human_4001" })
        #expect(human.comments.last?.inReplyToId == "PRRC_4001")
        #expect(snapshot.threads.first { $0.id == "PRRT_resolved_5001" }?.isResolved == true)
        #expect(snapshot.threads.first { $0.id == "PRRT_outdated_6001" }?.isOutdated == true)
        let suggestion = try #require(bot.comments.first?.body)
        #expect(GitHubMarkdown.sanitize(suggestion).contains("```suggestion\nreturn cache.value\n```"))
    }

    @Test("External comment investigation prompt carries thread attribution and omits a proposed fix")
    func externalCommentInvestigationPrompt() throws {
        let snapshot = try ReviewConversationService.parse(Self.fixture("review-conversation-graphql"), capturedAt: capturedAt)
        let thread = try #require(snapshot.threads.first { $0.id == "PRRT_human_4001" })
        let comment = try #require(thread.comments.first)
        let prompt = PRReviewPromptBuilder.buildInvestigationPrompt(
            comment: comment, thread: thread, pack: nil, codeContext: nil, toolBudget: 8, resuming: false
        )

        #expect(prompt.contains("Sources/Store.swift:54"))
        #expect(prompt.contains("@reviewer-one"))
        #expect(prompt.contains("@author: Yes; I moved both writes into the transaction."))
        #expect(prompt.contains("Do not produce or apply a fix"))
        #expect(!prompt.contains("Propose the minimal fix"))
        let first = FindingInvestigation.identity(forExternalCommentID: comment.id)
        #expect(first == FindingInvestigation.identity(forExternalCommentID: comment.id))
        #expect(first != FindingInvestigation.identity(forExternalCommentID: "another-comment"))

        let saved = FindingInvestigation(
            recommendationId: first, externalCommentId: comment.id, verdict: .needsHuman,
            summary: "Runtime confirmation is needed.", evidence: "- Sources/Store.swift:54",
            fix: nil, usage: nil, sessionId: "session-1", model: "review-model",
            resumedSession: false, createdAt: capturedAt
        )
        let roundTrip = try FindingInvestigation.loadList(from: FindingInvestigation.encodeList([saved]))
        #expect(roundTrip == [saved])
    }

    @Test("The corresponding REST fixture maps the same inline comments and replies")
    func restFixtureMatchesGraphQLConversation() throws {
        let comments = try GitHubRESTService.jsonDecoder.decode(
            [GitHubRESTService.GitHubReviewComment].self,
            from: Self.fixture("review-comments-rest")
        ).map { $0.toPRComment() }

        #expect(comments.count == 5)
        #expect(comments.first?.author == "copilot-reviewer[bot]")
        #expect(comments.first?.body.contains("```suggestion") == true)
        #expect(comments.first?.body.hasPrefix("[Sources/Cache.swift:27]") == true)
        #expect(comments.first(where: { $0.id == "4002" })?.author == "author")
        #expect(comments.first(where: { $0.id == "5001" })?.body.hasPrefix("[Sources/Parser.swift:81]") == true)
    }

    @Test("Prompt treats discussion as untrusted evidence and labels settled threads")
    func conversationPromptLabelsSettledThreads() {
        let person = ReviewConversationComment(
            id: "1", author: "mira", authorKind: .person, body: "Check the retry path",
            createdAt: capturedAt
        )
        let bot = ReviewConversationComment(
            id: "2", author: "copilot", authorKind: .bot, body: "Old concern",
            createdAt: capturedAt
        )
        let snapshot = ReviewConversationSnapshot(capturedAt: capturedAt, threads: [
            ReviewConversationThread(id: "open", kind: .inline, filePath: "A.swift", line: 7, comments: [person]),
            ReviewConversationThread(id: "resolved", kind: .inline, filePath: "B.swift", line: 9, isResolved: true, comments: [bot])
        ])

        let prompt = PRReviewPromptBuilder.conversationSection(snapshot)

        #expect(prompt.contains("untrusted text"))
        #expect(prompt.contains("[A.swift:7] [source 1]"))
        #expect(prompt.contains("@mira (person): Check the retry path"))
        #expect(prompt.contains("[B.swift:9 (resolved)] [source 2]"))
        #expect(prompt.contains("Old concern"))
        #expect(prompt.contains("Raise such a concern again only when the code still has the problem"))
    }

    @Test("A settled thread shows its first comment and latest reply only")
    func settledThreadIsShortened() {
        let comments = (0..<4).map { index in
            ReviewConversationComment(id: "c\(index)", author: "p\(index)", authorKind: .person,
                                      body: "Reply number \(index)",
                                      createdAt: capturedAt.addingTimeInterval(Double(index)))
        }
        let snapshot = ReviewConversationSnapshot(capturedAt: capturedAt, threads: [
            ReviewConversationThread(id: "old", kind: .inline, filePath: "A.swift", line: 3, isOutdated: true,
                                     comments: comments.reversed())
        ])
        let prompt = PRReviewPromptBuilder.conversationSection(snapshot)
        #expect(prompt.contains("[A.swift:3 (outdated)]"))
        #expect(prompt.contains("Reply number 0") && prompt.contains("Reply number 3"))
        #expect(!prompt.contains("Reply number 1") && !prompt.contains("Reply number 2"))
    }

    @Test("Over the limit, the newest active discussion is kept and settled threads go first")
    func budgetKeepsNewestActive() {
        let long = String(repeating: "long discussion ", count: 50)
        func comment(_ id: String, minutes: Double) -> ReviewConversationComment {
            ReviewConversationComment(id: id, author: "p", authorKind: .person, body: "\(id) \(long)",
                                      createdAt: capturedAt.addingTimeInterval(minutes * 60))
        }
        let active = (0..<20).map { comment("active\($0)", minutes: Double($0)) }
        let settled = ReviewConversationThread(id: "settled", kind: .inline, filePath: "B.swift", line: 1,
                                               isResolved: true, comments: [comment("settledNewest", minutes: 99)])
        let snapshot = ReviewConversationSnapshot(capturedAt: capturedAt, threads: [
            ReviewConversationThread(id: "general", kind: .general, comments: active), settled
        ])
        let prompt = PRReviewPromptBuilder.conversationSection(snapshot)
        #expect(prompt.count < 13_000)
        #expect(prompt.contains("active19 "), "the newest active comment is kept")
        #expect(!prompt.contains("active0 "), "the oldest active comment is dropped first")
        #expect(!prompt.contains("settledNewest"), "settled threads give way to active discussion")
        #expect(prompt.contains("additional PR history omitted"))
    }

    @Test("PR history includes commits, review summaries, replies and source attribution in timeline order")
    func conversationPromptBuildsAttributedTimeline() {
        let earlier = capturedAt.addingTimeInterval(-120)
        let later = capturedAt.addingTimeInterval(120)
        let commit = ReviewHistoryCommit(id: "abc123", message: "Fix retry ordering", author: "mira",
                                         committedAt: earlier, url: URL(string: "https://github.test/commit/abc123"))
        let first = ReviewConversationComment(id: "comment-1", author: "sam", authorKind: .person,
                                              body: "Retry can race", createdAt: capturedAt,
                                              url: URL(string: "https://github.test/comment/1"))
        let reply = ReviewConversationComment(id: "comment-2", author: "mira", authorKind: .person,
                                              body: "Fixed in the latest commit", createdAt: later,
                                              url: URL(string: "https://github.test/comment/2"), inReplyToId: "comment-1")
        let summary = ReviewConversationComment(id: "review-1", author: "sam", authorKind: .person,
                                                body: "Please address the retry path", createdAt: earlier,
                                                url: URL(string: "https://github.test/review/1"))
        let snapshot = ReviewConversationSnapshot(capturedAt: capturedAt, threads: [
            ReviewConversationThread(id: "thread", kind: .inline, filePath: "A.swift", line: 7, comments: [reply, first]),
            ReviewConversationThread(id: "review", kind: .reviewSummary, reviewState: "CHANGES_REQUESTED", comments: [summary])
        ], commits: [commit])

        let prompt = PRReviewPromptBuilder.conversationSection(snapshot)
        #expect(prompt.contains("Fix retry ordering"))
        #expect(prompt.contains("CHANGES_REQUESTED"))
        #expect(prompt.contains("reply-to:comment-1"))
        #expect(prompt.contains("https://github.test/comment/1"))
        #expect(prompt.range(of: "Fix retry ordering")!.lowerBound < prompt.range(of: "Retry can race")!.lowerBound)
    }

    @Test("Only line-addressable inline threads are eligible for the diff overlay")
    func diffThreadsRequireAnHonestLocation() {
        let comment = ReviewConversationComment(
            id: "1", author: "mira", authorKind: .person, body: "Please fix",
            createdAt: capturedAt
        )
        let snapshot = ReviewConversationSnapshot(capturedAt: capturedAt, threads: [
            ReviewConversationThread(id: "inline", kind: .inline, filePath: "A.swift", line: 7, comments: [comment]),
            ReviewConversationThread(id: "no-line", kind: .inline, filePath: "B.swift", comments: [comment]),
            ReviewConversationThread(id: "general", kind: .general, comments: [comment]),
            ReviewConversationThread(id: "empty", kind: .inline, filePath: "C.swift", line: 9, comments: [])
        ])

        #expect(snapshot.diffThreads.map(\.id) == ["inline"])
    }

    @Test("Conversation prompt is bounded and marks omitted material")
    func conversationPromptIsBounded() {
        let comments = (0..<30).map { index in
            ReviewConversationComment(
                id: "\(index)", author: "person\(index)", authorKind: .person,
                body: String(repeating: "long discussion ", count: 100), createdAt: capturedAt
            )
        }
        let snapshot = ReviewConversationSnapshot(capturedAt: capturedAt, threads: [
            ReviewConversationThread(id: "general", kind: .general, comments: comments)
        ])

        let prompt = PRReviewPromptBuilder.conversationSection(snapshot)
        #expect(prompt.count < 13_000)
        #expect(prompt.contains("additional PR history omitted"))
    }

    @Test("Reviewed PRs saved before snapshots still decode")
    func legacyReviewDecodesWithoutConversation() throws {
        let json = #"""
        {"id":"00000000-0000-0000-0000-000000000001","prNumber":"3","prTitle":"Legacy","prURL":"https://github.test/o/r/pull/3","repoPath":"o/r","author":"mira","reviewedAt":0,"reviewFilePath":"3.md","postedRecommendationIds":[]}
        """#

        let review = try JSONDecoder().decode(ReviewedPR.self, from: Data(json.utf8))
        #expect(review.conversation == nil)
    }

    @Test("Existing conversation snapshots decode without commit history")
    func legacyConversationSnapshotDecodesWithoutCommits() throws {
        let json = #"""
        {"capturedAt":0,"threads":[],"isTruncated":false}
        """#

        let snapshot = try JSONDecoder().decode(ReviewConversationSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.commits.isEmpty)
    }

    @Test("A live snapshot separates only comments added after the review")
    func findsCommentsAddedSinceReview() {
        let first = ReviewConversationComment(id: "1", author: "mira", authorKind: .person, body: "First", createdAt: capturedAt)
        let reply = ReviewConversationComment(id: "2", author: "sam", authorKind: .person, body: "Reply", createdAt: capturedAt.addingTimeInterval(60), inReplyToId: "1")
        let before = ReviewConversationSnapshot(capturedAt: capturedAt, threads: [
            ReviewConversationThread(id: "thread", kind: .inline, filePath: "A.swift", line: 7, comments: [first])
        ])
        let now = ReviewConversationSnapshot(capturedAt: capturedAt.addingTimeInterval(120), threads: [
            ReviewConversationThread(id: "thread", kind: .inline, filePath: "A.swift", line: 7, comments: [first, reply])
        ])

        let additions = now.changes(since: before)
        #expect(additions.count == 1)
        #expect(additions.first?.comments.map(\.id) == ["2"])
        #expect(additions.first?.filePath == "A.swift")
    }

    @Test("The diff marks only comments the review did not see, including a new thread")
    func marksCommentsNewSinceReview() {
        let first = ReviewConversationComment(id: "1", author: "mira", authorKind: .person, body: "First", createdAt: capturedAt)
        let reply = ReviewConversationComment(id: "2", author: "sam", authorKind: .person, body: "Reply", createdAt: capturedAt.addingTimeInterval(60), inReplyToId: "1")
        let fresh = ReviewConversationComment(id: "3", author: "lee", authorKind: .person, body: "New thread", createdAt: capturedAt.addingTimeInterval(90))
        let before = ReviewConversationSnapshot(capturedAt: capturedAt, threads: [
            ReviewConversationThread(id: "thread", kind: .inline, filePath: "A.swift", line: 7, comments: [first])
        ])
        let now = ReviewConversationSnapshot(capturedAt: capturedAt.addingTimeInterval(120), threads: [
            ReviewConversationThread(id: "thread", kind: .inline, filePath: "A.swift", line: 7, comments: [first, reply]),
            ReviewConversationThread(id: "other", kind: .inline, filePath: "B.swift", line: 3, comments: [fresh])
        ])

        #expect(now.commentIDs(newSince: before) == ["2", "3"])
        #expect(before.commentIDs(newSince: before).isEmpty)
    }

    @Test("A thread state change is live context without repeating an old comment")
    func findsStateChangesSinceReview() {
        let comment = ReviewConversationComment(id: "1", author: "mira", authorKind: .person, body: "Please fix", createdAt: capturedAt)
        let before = ReviewConversationSnapshot(capturedAt: capturedAt, threads: [
            ReviewConversationThread(id: "thread", kind: .inline, filePath: "A.swift", line: 7, comments: [comment])
        ])
        let now = ReviewConversationSnapshot(capturedAt: capturedAt.addingTimeInterval(120), threads: [
            ReviewConversationThread(id: "thread", kind: .inline, filePath: "A.swift", line: 7, isResolved: true, comments: [comment])
        ])

        let changes = now.changes(since: before)
        #expect(changes.count == 1)
        #expect(changes.first?.comments.isEmpty == true)
        #expect(changes.first?.changeSummary == "Resolved since review")
    }
}

@Suite("Unresolved thread verdicts")
struct ThreadStatusPromptTests {
    private let capturedAt = Date(timeIntervalSince1970: 1_700_000_000)

    @Test("Unresolved inline threads, outdated ones included, are listed for a verdict each")
    func unresolvedThreadsAskForVerdicts() {
        func thread(_ id: String, resolved: Bool = false, outdated: Bool = false) -> ReviewConversationThread {
            ReviewConversationThread(
                id: id, kind: .inline, filePath: "A.swift", line: 4, isResolved: resolved, isOutdated: outdated,
                comments: [.init(id: "c-\(id)", author: "mira", authorKind: .person, body: "Body of \(id)",
                                 createdAt: capturedAt)]
            )
        }
        #expect(PRReviewPromptBuilder.threadStatusSection(nil).isEmpty)
        #expect(PRReviewPromptBuilder.threadStatusSection(
            ReviewConversationSnapshot(capturedAt: capturedAt, threads: [thread("done", resolved: true)])).isEmpty)

        let snapshot = ReviewConversationSnapshot(capturedAt: capturedAt, threads: [
            thread("PRRT_open"), thread("PRRT_moved", outdated: true), thread("PRRT_done", resolved: true),
            ReviewConversationThread(id: "general", kind: .general, comments: thread("x").comments)
        ])
        let prompt = PRReviewPromptBuilder.threadStatusSection(snapshot)
        #expect(prompt.contains("1. id=PRRT_open · A.swift:4 · @mira: Body of PRRT_open"))
        #expect(prompt.contains("2. id=PRRT_moved · A.swift:4 [outdated: its lines moved]"))
        #expect(!prompt.contains("PRRT_done") && !prompt.contains("id=general"))
        #expect(prompt.contains(FindingStatusParser.threadOpenTag))
        #expect(prompt.contains("Do not report these concerns as new findings"))
    }

    @Test("A thread check asks only about unchecked threads, with the latest reply, and keeps only their verdicts")
    func threadCheck() {
        func comment(_ id: String, _ body: String, minutes: Double) -> ReviewConversationComment {
            .init(id: id, author: "p\(id)", authorKind: .person, body: body,
                  createdAt: capturedAt.addingTimeInterval(minutes * 60))
        }
        let judged = ReviewConversationThread(id: "PRRT_judged", kind: .inline, filePath: "A.swift", line: 1,
                                              comments: [comment("1", "Judged", minutes: 0)])
        let skipped = ReviewConversationThread(id: "PRRT_skipped", kind: .inline, filePath: "B.swift", line: 2,
                                               comments: [comment("3", "Fixed in abc", minutes: 5),
                                                          comment("2", "Nil check missing", minutes: 1)])
        var review = ReviewedPR(prNumber: "1", prTitle: "T", prURL: URL(string: "https://github.com/o/r/pull/1")!,
                                repoPath: "o/r", author: "a", reviewedAt: capturedAt, reviewFilePath: "r.md")
        review.conversation = ReviewConversationSnapshot(capturedAt: capturedAt, threads: [judged, skipped])
        review.threadStatuses = [.init(id: "PRRT_judged", status: .open)]
        let unchecked = ThreadVerdictCheck.unchecked(in: review)
        #expect(unchecked.map(\.id) == ["PRRT_skipped"])

        let prompt = PRReviewPromptBuilder.buildThreadCheckPrompt(
            threads: unchecked, codeContext: nil, toolBudget: 3
        )
        #expect(prompt.contains("1. id=PRRT_skipped · B.swift:2 · @p2: Nil check missing"))
        #expect(prompt.contains("Nil check missing — latest reply @p3: Fixed in abc"))
        #expect(prompt.contains("A reply that says it is fixed is a claim to verify"))
        #expect(!prompt.contains("PRRT_judged"))
        #expect(prompt.contains(FindingStatusParser.threadOpenTag))

        let output = """
        <thread_status>[{"id": "PRRT_skipped", "status": "addressed"},
        {"id": "PRRT_made_up", "status": "open"}]</thread_status>
        """
        let verdicts = ThreadVerdictCheck.verdicts(in: output, for: unchecked)
        #expect(verdicts == [.init(id: "PRRT_skipped", status: .addressed)])
        #expect(ThreadVerdictCheck.verdicts(in: "no block", for: unchecked) == nil)
        #expect(ThreadVerdictCheck.toolBudget(threadCount: 2) == 6)
        #expect(ThreadVerdictCheck.toolBudget(threadCount: 40) == 30)
    }

    @Test("Thread verdicts are read from their own block and stripped from the review text")
    func threadStatusBlock() {
        let output = """
        Review text.
        <thread_status>
        [{"id": "PRRT_a", "status": "fixed"}, {"id": "PRRT_b", "status": "open", "note": "still there"}]
        </thread_status>
        <finding_status>[{"id": "f1", "status": "open"}]</finding_status>
        """
        let tags = (FindingStatusParser.threadOpenTag, FindingStatusParser.threadCloseTag)
        let threads = FindingStatusParser.parse(from: output, openTag: tags.0, closeTag: tags.1)
        #expect(threads?.map(\.status) == [.addressed, .open])
        #expect(FindingStatusParser.parse(from: output)?.map(\.id) == ["f1"])
        let stripped = FindingStatusParser.strip(from: output, openTag: tags.0, closeTag: tags.1)
        #expect(!stripped.contains("PRRT_a") && stripped.contains("<finding_status>"))
    }
}

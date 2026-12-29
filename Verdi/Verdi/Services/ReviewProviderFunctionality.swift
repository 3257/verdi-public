import Foundation
import os

// MARK: - Provider functionality

/// The transport used by a review provider. The review pipeline owns the workflow; providers
/// own how a request reaches their model.
enum ReviewProviderTransport: String, Codable, Sendable {
    case cli
    case api
}

/// Provider-neutral onboarding signal. Providers decide how they establish readiness; the UI
/// presents the supplied status without assuming that every provider uses a CLI or local config.
enum ReviewProviderSetupStatus: Equatable, Sendable {
    case ready(String)
    case needsConfiguration(String)
    case unavailable(String)

    var label: String {
        switch self {
        case .ready: "Ready"
        case .needsConfiguration: "Needs setup"
        case .unavailable: "Not found"
        }
    }

    var detail: String {
        switch self {
        case .ready(let message), .needsConfiguration(let message), .unavailable(let message): message
        }
    }
}

/// Provider-owned next steps shown by first-run setup. Commands are presented for the user to
/// copy and run; Verdi never installs a CLI or starts an interactive sign-in process itself.
struct ReviewProviderSetupGuide: Equatable, Sendable {
    var installCommand: String?
    var signInCommand: String?
    var configureHint: String?

    static let empty = Self()
}

/// Provider-owned settings. Keys are stable provider-defined names; values stay strings so the
/// shared repository model does not need a new field every time an API provider adds a setting.
struct PRReviewProviderConfiguration: Codable, Hashable, Sendable {
    var values: [String: String]

    static let empty = Self(values: [:])

    init(values: [String: String] = [:]) {
        self.values = values
    }

    subscript(_ key: String) -> String? {
        get { values[key] }
        set { values[key] = newValue }
    }
}

struct ReviewProviderModelChoice: Identifiable, Equatable, Sendable {
    let id: String
    let label: String

    init(_ id: String, _ label: String) {
        self.id = id
        self.label = label
    }
}

enum ReviewProviderPricingPolicy: String, Codable, Sendable {
    /// The provider reports a billed total; the app should display it as reported.
    case providerReported
    /// The provider reports tokens and the app estimates cost from its catalog.
    case estimatedFromTokens
    /// The provider does not expose enough information for a meaningful estimate.
    case unavailable
}

/// Model and pricing metadata belongs to the provider, not to a Claude/Codex switch in settings.
struct ReviewProviderModelCatalog: Sendable {
    let choices: [ReviewProviderModelChoice]
    let defaultSinglePassModel: String
    let defaultAgentModels: [ReviewFocusArea: String]
    let defaultDeduplicationModel: String
    let pricingPolicy: ReviewProviderPricingPolicy
}

/// Capabilities exposed by a provider to shared review settings and execution code.
struct ReviewProviderCapabilities: OptionSet, Sendable {
    let rawValue: UInt

    static let modelSelection = Self(rawValue: 1 << 0)
    static let effortSelection = Self(rawValue: 1 << 1)
    static let sessionResume = Self(rawValue: 1 << 2)
    static let duplicateCheck = Self(rawValue: 1 << 3)
    static let liveOutput = Self(rawValue: 1 << 4)
    static let usageReporting = Self(rawValue: 1 << 5)
    static let agentContext = Self(rawValue: 1 << 6)
    /// The CLI can open an interactive session in a terminal, forking a saved review session.
    static let interactiveTerminal = Self(rawValue: 1 << 7)
    /// The agent can open an image file from its working directory and see it
    static let imageInput = Self(rawValue: 1 << 8)
}

/// A single provider operation. Keeping the operation explicit prevents API providers from
/// having to manufacture CLI-shaped arguments just to participate in a follow-up or dedup pass.
enum ReviewProviderOperation: Equatable, Sendable {
    case review
    case resume(sessionId: String)
    /// A new session that starts from a copy of `sessionId`, which stays as it was. A provider that
    /// cannot copy a session resumes it instead.
    case fork(sessionId: String)
    case deduplicate
}

/// Transport-neutral input to a provider.
struct ReviewProviderRequest: Sendable {
    let operation: ReviewProviderOperation
    let prURL: URL
    let prompt: String
    let model: String?
    let effort: String?
    let agentContext: ReviewAgentContextConfiguration
}

/// A CLI invocation made by a provider adapter.
/// What a built-in review agent inherits from the environment the app was started with. An
/// agent can be told by pull request text to print its environment, and the output goes to the
/// provider and can be posted, so tokens and keys exported by a launching shell stay out. The
/// provider's own configuration (`CLAUDE_CONFIG_DIR`, the Claude settings file's `env`,
/// `CODEX_HOME`) is added afterwards by `ExecutableFinder.configureEnvironment`.
enum ReviewAgentEnvironment {
    static let inheritedNames: Set<String> = [
        "PATH", "HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "TERM", "TZ", "__CF_USER_TEXT_ENCODING",
        "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "no_proxy", "all_proxy",
        "SSL_CERT_FILE", "SSL_CERT_DIR", "NODE_EXTRA_CA_CERTS"
    ]
    static let inheritedPrefixes = ["LC_", "XDG_"]
    /// Codex reads its API key and endpoint from the environment when it has no login of its own
    static let codexNames: Set<String> = ["OPENAI_API_KEY", "OPENAI_BASE_URL", "CODEX_API_KEY"]

    static func inherited(from environment: [String: String], provider: PRReviewProviderType) -> [String: String] {
        environment.filter { name, _ in
            inheritedNames.contains(name) || inheritedPrefixes.contains { name.hasPrefix($0) }
                || (provider == .codex && codexNames.contains(name))
        }
    }
}

struct ReviewProviderCLIInvocation: Sendable {
    let executablePath: URL
    let arguments: [String]
    let workingDirectory: URL?
    let repoPath: String?
    let outputFormat: ProviderOutputFormat
    var receivesGitHubToken = false

    /// Claude Code lets an agent read anything under its working directory, so a run with no
    /// checkout or staged context starts in an empty folder rather than the shared temp folder,
    /// which holds other reviews' staged diffs and other programs' files.
    static let emptyDirectory = URL(filePath: "/var/empty", directoryHint: .isDirectory)

    var launchDirectory: URL { workingDirectory ?? Self.emptyDirectory }
}

/// A provider-neutral HTTP request. Providers build their own URL, headers and body, while the
/// shared functionality layer owns URLSession execution and common HTTP failure handling.
struct ReviewProviderAPIInvocation: Sendable {
    let url: URL
    let method: String
    let headers: [String: String]
    let body: Data?
    let decoder: any ReviewProviderAPIResponseDecoder
    /// Upper bound for a provider response; adapters can tighten it for their API.
    var timeoutInterval: TimeInterval = 120
}

enum ReviewProviderInvocation: Sendable {
    case cli(ReviewProviderCLIInvocation)
    case api(ReviewProviderAPIInvocation)
}

/// The normalized response shape API adapters return to the shared review workflow.
struct ReviewProviderAPIResponse: Sendable {
    let text: String
    let sessionId: String?
    let usage: ReviewUsage?
    let errorMessage: String?
}

/// Normalized result returned from either the CLI or API transport.
struct ProviderExecutionOutput: Sendable {
    let text: String
    let sessionId: String?
    var model: String? = nil
}

/// API providers can decode any response format—JSON, SSE collected into a body, or plain text—
/// into the same result consumed by the review pipeline.
protocol ReviewProviderAPIResponseDecoder: Sendable {
    func decode(_ data: Data) throws -> ReviewProviderAPIResponse
}

/// A small default decoder for providers whose API returns the app's normalized response shape.
/// Vendor-specific adapters can provide their own decoder without changing the pipeline.
struct NormalizedReviewProviderAPIResponseDecoder: ReviewProviderAPIResponseDecoder {
    private struct Payload: Decodable {
        let text: String
        let sessionId: String?
        let usage: ReviewUsage?
        let error: String?

        enum CodingKeys: String, CodingKey {
            case text
            case sessionId = "session_id"
            case usage
            case error
        }
    }

    func decode(_ data: Data) throws -> ReviewProviderAPIResponse {
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        return ReviewProviderAPIResponse(
            text: payload.text,
            sessionId: payload.sessionId,
            usage: payload.usage,
            errorMessage: payload.error
        )
    }
}

/// The single execution entry point for provider functionality. CLI execution uses the shared
/// streaming transport, while API execution uses URLSession and a provider-owned decoder.
enum ReviewProviderFunctionality {
    /// Bridges synchronous task-cancellation callbacks to the URLSession task created by the
    /// continuation below. The lock protects only this short-lived task reference and handles
    /// cancellation arriving just before the request is installed.
    private final class APITaskCancellation: @unchecked Sendable {
        private struct State {
            var task: URLSessionTask?
            var isCancelled = false
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        func install(_ task: URLSessionTask) {
            let cancelImmediately = state.withLock { state in
                state.task = task
                return state.isCancelled
            }
            if cancelImmediately { task.cancel() }
        }

        func cancel() {
            let task = state.withLock { state in
                state.isCancelled = true
                return state.task
            }
            task?.cancel()
        }
    }

    /// Bridges synchronous task-cancellation callbacks to the `Process` created by the CLI
    /// continuation below. The CLI path blocks in `waitUntilExit`, so without this bridge a
    /// cancelled task (e.g. the dedup pass timeout) would leave the subprocess running until it
    /// exits on its own — a billable orphan. Mirrors `APITaskCancellation` and the SIGTERM →
    /// SIGKILL escalation used by `ReviewProcessRegistry.cancel`.
    private final class CLITaskCancellation: @unchecked Sendable {
        private struct State {
            var process: Process?
            var isCancelled = false
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        func install(_ process: Process) {
            let terminateImmediately = state.withLock { state in
                state.process = process
                return state.isCancelled
            }
            if terminateImmediately { terminate(process) }
        }

        var isCancelled: Bool {
            state.withLock { $0.isCancelled }
        }

        func cancel() {
            let process = state.withLock { state in
                state.isCancelled = true
                return state.process
            }
            if let process { terminate(process) }
        }

        private func terminate(_ process: Process) {
            guard process.isRunning else { return }
            process.terminateGroup()
            // Escalate for processes that ignore SIGTERM (the Claude CLI sometimes does). The
            // group too: a child still holding the pipes would keep the review "running".
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                process.killGroup()
            }
        }
    }

    static func run(
        provider: PRReviewProvider,
        request: ReviewProviderRequest,
        executablePath: URL?,
        workingDirectory: URL?,
        repoPath: String?,
        reviewKey: String,
        onOutput: @Sendable @escaping (String) -> Void,
        onToolCall: @Sendable @escaping (ReviewToolCall) -> Void,
        onUsage: @Sendable @escaping (ReviewUsage) -> Void,
        onSession: @Sendable @escaping (String) -> Void = { _ in },
        allowModelFallback: Bool = false,
        onModelFallback: @Sendable @escaping (String, String) async -> Void = { _, _ in }
    ) async -> Result<ProviderExecutionOutput, Error> {
        var current = request
        var attempted = Set<String>()
        for _ in 0..<4 {
            guard !Task.isCancelled, !ReviewProcessRegistry.shared.isCancelled(reviewKey) else {
                return .failure(OrchestratorError.cancelled)
            }
            attempted.insert(sentModel(current.model, provider: provider.type))
            let attempt = AttemptActivity()
            let result: Result<ProviderExecutionOutput, Error>
            switch invocation(
                for: provider,
                request: current,
                executablePath: executablePath,
                workingDirectory: workingDirectory,
                repoPath: repoPath
            ) {
            case .failure(let error):
                return .failure(error)
            case .success(let invocation):
                result = await execute(
                    invocation,
                    reviewKey: reviewKey,
                    onOutput: onOutput,
                    onToolCall: { call in attempt.markStarted(); onToolCall(call) },
                    onUsage: { usage in attempt.markStarted(); onUsage(usage) },
                    onSession: onSession
                )
            }
            switch result {
            case .success(var output):
                // The chosen ID, not the mapped one: resumes feed it back through the map
                output.model = current.model
                return .success(output)
            case .failure(let error):
                guard allowModelFallback, !attempt.started,
                      !Task.isCancelled, !ReviewProcessRegistry.shared.isCancelled(reviewKey),
                      let next = nextFallbackModel(provider.fallbackModels(for: current, after: error),
                                                   attemptedSentModels: attempted, provider: provider.type),
                      attempted.count < 4 else { return .failure(error) }
                await onModelFallback(provider.fallbackSourceLabel(for: current, after: error), next)
                // A resume keeps its session and pinned context. Only the requested model changes.
                current = ReviewProviderRequest(operation: current.operation, prURL: current.prURL,
                    prompt: current.prompt, model: next, effort: current.effort, agentContext: current.agentContext)
            }
        }
        return .failure(OrchestratorError.emptyProviderResponse)
    }

    /// The first candidate whose mapped ID the CLI has not rejected yet. Two catalog IDs can map
    /// to one gateway ID, so the comparison runs on what is sent, not on what was chosen.
    static func nextFallbackModel(_ candidates: [String], attemptedSentModels: Set<String>,
                                  provider: PRReviewProviderType, defaults: UserDefaults = .standard) -> String? {
        candidates.first { !attemptedSentModels.contains(sentModel($0, provider: provider, defaults: defaults)) }
    }

    static func sentModel(_ model: String?, provider: PRReviewProviderType, defaults: UserDefaults = .standard) -> String {
        ReviewModelIDMap.resolved(model, provider: provider, defaults: defaults) ?? ""
    }

    /// A model rejected before work starts is safe to retry. Never repeat tool work or billed
    /// usage after a partial attempt; these callbacks can arrive from independent reader queues.
    private final class AttemptActivity: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func markStarted() { lock.withLock { value = true } }
        var started: Bool { lock.withLock { value } }
    }

    private static func execute(
        _ invocation: ReviewProviderInvocation,
        reviewKey: String,
        onOutput: @Sendable @escaping (String) -> Void,
        onToolCall: @Sendable @escaping (ReviewToolCall) -> Void,
        onUsage: @Sendable @escaping (ReviewUsage) -> Void,
        onSession: @Sendable @escaping (String) -> Void
    ) async -> Result<ProviderExecutionOutput, Error> {
        switch invocation {
        case .cli(let cli):
            return await executeCLI(
                cli,
                reviewKey: reviewKey,
                onOutput: onOutput,
                onToolCall: onToolCall,
                onUsage: onUsage,
                onSession: onSession
            )

        case .api(let api):
            return await executeAPI(
                api,
                reviewKey: reviewKey,
                onOutput: onOutput,
                onUsage: onUsage,
                onSession: onSession
            )
        }
    }

    private static func executeAPI(
        _ invocation: ReviewProviderAPIInvocation,
        reviewKey: String,
        onOutput: @Sendable @escaping (String) -> Void,
        onUsage: @Sendable @escaping (ReviewUsage) -> Void,
        onSession: @Sendable @escaping (String) -> Void
    ) async -> Result<ProviderExecutionOutput, Error> {
        guard !ReviewProcessRegistry.shared.isCancelled(reviewKey) else {
            return .failure(OrchestratorError.cancelled)
        }

        var request = URLRequest(url: invocation.url)
        request.httpMethod = invocation.method
        request.httpBody = invocation.body
        for (header, value) in invocation.headers {
            request.setValue(value, forHTTPHeaderField: header)
        }
        request.timeoutInterval = invocation.timeoutInterval

        let taskID = UUID()
        let cancellation = APITaskCancellation()

        do {
            let (data, response) = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation {
                    (continuation: CheckedContinuation<(Data, URLResponse), Error>) in
                    let task = URLSession.shared.dataTask(with: request) { data, response, error in
                        ReviewProcessRegistry.shared.unregister(taskID, for: reviewKey)
                        if let error {
                            continuation.resume(throwing: error)
                        } else if let data, let response {
                            continuation.resume(returning: (data, response))
                        } else {
                            continuation.resume(throwing: URLError(.badServerResponse))
                        }
                    }
                    cancellation.install(task)
                    ReviewProcessRegistry.shared.register(task, id: taskID, for: reviewKey)
                    task.resume()
                }
            } onCancel: {
                cancellation.cancel()
            }
            guard !ReviewProcessRegistry.shared.isCancelled(reviewKey) else {
                return .failure(OrchestratorError.cancelled)
            }

            if let httpResponse = response as? HTTPURLResponse,
               !(200..<300).contains(httpResponse.statusCode) {
                let message = String(data: data, encoding: .utf8) ?? "HTTP \(httpResponse.statusCode)"
                return .failure(OrchestratorError.providerReportedError(message))
            }

            let result = try invocation.decoder.decode(data)
            if let errorMessage = result.errorMessage, !errorMessage.isEmpty {
                return .failure(OrchestratorError.providerReportedError(errorMessage))
            }
            if let usage = result.usage { onUsage(usage) }
            if !result.text.isEmpty { onOutput(result.text) }
            if let sessionId = result.sessionId { onSession(sessionId) }
            return .success(ProviderExecutionOutput(
                text: ReviewProviderOutputText.persistedReviewContent(result.text),
                sessionId: result.sessionId
            ))
        } catch {
            return .failure(error)
        }
    }

    private static func executeCLI(
        _ invocation: ReviewProviderCLIInvocation,
        reviewKey: String,
        onOutput: @Sendable @escaping (String) -> Void,
        onToolCall: @Sendable @escaping (ReviewToolCall) -> Void,
        onUsage: @Sendable @escaping (ReviewUsage) -> Void,
        onSession: @Sendable @escaping (String) -> Void
    ) async -> Result<ProviderExecutionOutput, Error> {
        let cancellation = CLITaskCancellation()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let process = Process()
                    process.executableURL = invocation.executablePath
                    process.arguments = invocation.arguments
                    cancellation.install(process)

                    // A custom command is the person's own tool and may read any variable it
                    // documents, so only the built-in agents get the reduced environment.
                    ExecutableFinder.configureEnvironment(for: process, repoPath: invocation.repoPath,
                                                          forReviewAgent: !invocation.receivesGitHubToken)
                    // configureEnvironment adds the repository's token for the app's own gh calls.
                    // PR text can instruct an agent to print its environment, for example through
                    // `gh pr view --jq '$ENV.GH_TOKEN'` or `env`, so an agent never gets it.
                    if !invocation.receivesGitHubToken {
                        process.environment?.removeValue(forKey: "GH_TOKEN")
                    }
                    process.currentDirectoryURL = invocation.launchDirectory
                    process.standardInput = FileHandle.nullDevice

                    let outputPipe = Pipe()
                    let errorPipe = Pipe()
                    process.standardOutput = outputPipe
                    process.standardError = errorPipe

                    let outputHandle = outputPipe.fileHandleForReading
                    let errorHandle = errorPipe.fileHandleForReading
                    let state = CLIStreamState(
                        codexModel: invocation.outputFormat == .codexJSONL ? codexModel(in: invocation.arguments) : nil,
                        codexRates: invocation.outputFormat == .codexJSONL ? CodexCostRates.entries() : [],
                        onSession: onSession
                    )
                    let readQueue = DispatchQueue(label: "com.verdi.provider.read.\(UUID().uuidString)")
                    let errorReadQueue = DispatchQueue(label: "com.verdi.provider.stderr.\(UUID().uuidString)")

                    // Readers start only after a successful launch: when `run()` throws, the pipe
                    // write ends stay open in this process and a reader would block forever.
                    func startReaders() {
                        // stderr carries CLI diagnostics and progress, not the provider's review text.
                        // Keep it in the live progress channel, and drain it independently so verbose
                        // tools cannot fill the pipe or contaminate saved review Markdown.
                        errorReadQueue.async {
                            var decoder = ProviderOutputDecoder()
                            while true {
                                let data = errorHandle.availableData
                                if data.isEmpty { break }
                                let text = decoder.text(appending: data)
                                if !text.isEmpty { onOutput(text) }
                            }
                            let rest = decoder.flush()
                            if !rest.isEmpty { onOutput(rest) }
                        }

                        readQueue.async {
                            var decoder = ProviderOutputDecoder()
                            func deliver(_ text: String) {
                                guard !text.isEmpty else { return }
                                switch invocation.outputFormat {
                                case .plainText:
                                    state.appendPlain(text)
                                    onOutput(text)
                                case .claudeStreamJSON:
                                    state.feedClaude(text, onOutput: onOutput, onToolCall: onToolCall, onUsage: onUsage)
                                case .codexJSONL:
                                    state.feedCodex(text, onOutput: onOutput, onToolCall: onToolCall, onUsage: onUsage)
                                }
                            }
                            // Process exit closes stdout. Drain to EOF so the final partial JSONL event
                            // is not lost when waitUntilExit has already returned.
                            while true {
                                let data = outputHandle.availableData
                                if data.isEmpty { break }
                                switch invocation.outputFormat {
                                case .plainText:
                                    deliver(decoder.text(appending: data))
                                case .claudeStreamJSON, .codexJSONL:
                                    deliver(decoder.lines(appending: data).map { $0 + "\n" }.joined())
                                }
                            }
                            deliver(decoder.flush())
                            state.finish(
                                format: invocation.outputFormat,
                                onOutput: onOutput,
                                onToolCall: onToolCall,
                                onUsage: onUsage
                            )
                        }
                    }

                    do {
                        ReviewProcessRegistry.shared.register(process, for: reviewKey)
                        defer { ReviewProcessRegistry.shared.unregister(process, for: reviewKey) }
                        guard !cancellation.isCancelled else {
                            CommandLog.notLaunched(process)
                            continuation.resume(returning: .failure(OrchestratorError.cancelled))
                            return
                        }
                        try process.run()
                        startReaders()
                        process.waitUntilExit()

                        state.isReading = false
                        readQueue.sync {}
                        errorReadQueue.sync {}
                        let accumulatedOutput = state.accumulatedOutput
                        let finalResult = state.finalResult
                        let sessionId = state.sessionId

                        if cancellation.isCancelled || ReviewProcessRegistry.shared.isCancelled(reviewKey) {
                            continuation.resume(returning: .failure(OrchestratorError.cancelled))
                            return
                        }

                        switch invocation.outputFormat {
                        case .plainText:
                            if process.terminationStatus == 0 {
                                continuation.resume(returning: .success(ProviderExecutionOutput(
                                    text: ReviewProviderOutputText.persistedReviewContent(accumulatedOutput),
                                    sessionId: nil
                                )))
                            } else {
                                continuation.resume(returning: .failure(OrchestratorError.processExitedWithStatus(Int(process.terminationStatus))))
                            }
                        case .claudeStreamJSON, .codexJSONL:
                            if let finalResult, finalResult.isError {
                                continuation.resume(returning: .failure(OrchestratorError.providerReportedError(finalResult.text)))
                            } else if process.terminationStatus != 0 {
                                continuation.resume(returning: .failure(OrchestratorError.processExitedWithStatus(Int(process.terminationStatus))))
                            } else {
                                // Narration and non-JSON stdout are progress only. Persist only a
                                // completed provider result, or an explicit Codex agent_message.
                                // Falling back to narration put CLI status such as stdin-loading
                                // notices into saved review notes when a final result was absent.
                                guard let text = ReviewProviderFinalOutput.completedText(finalResult?.text) else {
                                    continuation.resume(returning: .failure(OrchestratorError.emptyProviderResponse))
                                    return
                                }
                                let persistedText = ReviewProviderOutputText.persistedReviewContent(text)
                                guard !persistedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                                    continuation.resume(returning: .failure(OrchestratorError.emptyProviderResponse))
                                    return
                                }
                                continuation.resume(returning: .success(ProviderExecutionOutput(
                                    text: persistedText,
                                    sessionId: sessionId
                                )))
                            }
                        }
                    } catch {
                        CommandLog.notLaunched(process)
                        state.isReading = false
                        continuation.resume(returning: .failure(error))
                    }
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    private static func codexModel(in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: "--model"), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }

/// Adapter used by existing CLI providers. API providers implement `makeInvocation` themselves
/// and return `.api` without changing any orchestrator call sites.
    private static func invocation(
        for provider: PRReviewProvider,
        request: ReviewProviderRequest,
        executablePath: URL?,
        workingDirectory: URL?,
        repoPath: String?
    ) -> Result<ReviewProviderInvocation, Error> {
        provider.makeInvocation(
            request: request,
            executablePath: executablePath,
            workingDirectory: workingDirectory,
            repoPath: repoPath
        )
    }
}

/// Selects content that is safe to persist as the completed review. Stream narration remains a
/// separate progress channel and is never a fallback for a missing final result.
enum ReviewProviderFinalOutput {
    static func completedText(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}

// MARK: - CLI stream state

/// The CLI transport owns stream parsing and process output accumulation. The review
/// orchestrator only consumes normalized `ProviderExecutionOutput` and progress callbacks.
private final class CLIStreamState: @unchecked Sendable {
    private let lock = NSLock()
    private let onSession: @Sendable (String) -> Void
    private var claudeParser = ClaudeStreamParser()
    private var codexParser: CodexStreamParser
    private var _accumulatedOutput = ""
    private var _sessionId: String?
    private var lastRateLimit: String?
    private var _finalResult: (text: String, isError: Bool)?
    private var _isReading = true

    init(codexModel: String? = nil, codexRates: [CodexCostRate] = [],
         onSession: @Sendable @escaping (String) -> Void = { _ in }) {
        codexParser = CodexStreamParser(model: codexModel, customRates: codexRates)
        self.onSession = onSession
    }

    var isReading: Bool {
        get { lock.withLock { _isReading } }
        set { lock.withLock { _isReading = newValue } }
    }
    var accumulatedOutput: String { lock.withLock { _accumulatedOutput } }
    var sessionId: String? { lock.withLock { _sessionId } }
    var finalResult: (text: String, isError: Bool)? { lock.withLock { _finalResult } }

    func appendPlain(_ text: String) {
        lock.withLock { _accumulatedOutput += text }
    }

    func feedClaude(_ text: String, onOutput: (String) -> Void, onToolCall: (ReviewToolCall) -> Void, onUsage: (ReviewUsage) -> Void) {
        let items = lock.withLock { claudeParser.feed(text) }
        items.forEach { handle($0, onOutput: onOutput, onToolCall: onToolCall, onUsage: onUsage) }
    }

    func feedCodex(_ text: String, onOutput: (String) -> Void, onToolCall: (ReviewToolCall) -> Void, onUsage: (ReviewUsage) -> Void) {
        let items = lock.withLock { codexParser.feed(text) }
        items.forEach { handle($0, onOutput: onOutput, onToolCall: onToolCall, onUsage: onUsage) }
    }

    func finish(format: ProviderOutputFormat, onOutput: (String) -> Void, onToolCall: (ReviewToolCall) -> Void, onUsage: (ReviewUsage) -> Void) {
        switch format {
        case .plainText:
            return
        case .claudeStreamJSON:
            let items = lock.withLock { claudeParser.finish() }
            items.forEach { handle($0, onOutput: onOutput, onToolCall: onToolCall, onUsage: onUsage) }
        case .codexJSONL:
            let items = lock.withLock { codexParser.finish() }
            items.forEach { handle($0, onOutput: onOutput, onToolCall: onToolCall, onUsage: onUsage) }
        }
    }

    private func handle(_ item: ClaudeStreamParser.Item, onOutput: (String) -> Void, onToolCall: (ReviewToolCall) -> Void, onUsage: (ReviewUsage) -> Void) {
        switch item {
        case .text(let text):
            onOutput(text)
        case .progress(let text):
            onOutput(text)
        case .toolCall(let call):
            onToolCall(call)
        case .result(let text, let isError, let usage):
            if isError || !text.isEmpty {
                lock.withLock { _finalResult = (text, isError) }
            }
            if let usage { onUsage(usage) }
        case .session(let id):
            lock.withLock { _sessionId = id }
            onSession(id)
        case .rateLimit(let message):
            let isNew = lock.withLock { () -> Bool in
                guard message != lastRateLimit else { return false }
                lastRateLimit = message
                return true
            }
            if isNew { onOutput("⚠️ \(message)\n") }
        }
    }

    private func handle(_ item: CodexStreamParser.Item, onOutput: (String) -> Void, onToolCall: (ReviewToolCall) -> Void, onUsage: (ReviewUsage) -> Void) {
        switch item {
        case .text(let text):
            onOutput(text)
        case .progress(let text):
            onOutput(text)
        case .toolCall(let call):
            onToolCall(call)
        case .result(let text, let isError, let usage):
            if isError || !text.isEmpty {
                lock.withLock { _finalResult = (text, isError) }
            }
            if let usage { onUsage(usage) }
        case .session(let id):
            lock.withLock { _sessionId = id }
            onSession(id)
        }
    }
}

// MARK: - Provider defaults and registry

extension CLIReviewProvider {
    var transport: ReviewProviderTransport { .cli }
    var configuration: PRReviewProviderConfiguration { .empty }
    var modelCatalog: ReviewProviderModelCatalog {
        ReviewProviderModelCatalog(
            choices: [ReviewProviderModelChoice("", "Provider default")],
            defaultSinglePassModel: "",
            defaultAgentModels: [:],
            defaultDeduplicationModel: "",
            pricingPolicy: .unavailable
        )
    }

    var capabilities: ReviewProviderCapabilities {
        [.modelSelection, .effortSelection, .sessionResume, .duplicateCheck, .liveOutput, .usageReporting]
    }

    func makeInvocation(
        request: ReviewProviderRequest,
        executablePath: URL?,
        workingDirectory: URL?,
        repoPath: String?
    ) -> Result<ReviewProviderInvocation, Error> {
        guard let executablePath else {
            return .failure(OrchestratorError.providerReportedError("\(name) does not have an executable path"))
        }

        let model = ReviewModelIDMap.resolved(request.model, provider: type)
        let arguments: [String]
        switch request.operation {
        case .review:
            if let issue = agentContextValidationIssue(for: request.agentContext) {
                return .failure(issue)
            }
            arguments = buildArguments(
                prURL: request.prURL,
                prompt: request.prompt,
                model: model,
                effort: request.effort,
                agentContext: request.agentContext
            )
        case .resume(let sessionId):
            if let issue = agentContextValidationIssue(for: request.agentContext) {
                return .failure(issue)
            }
            arguments = buildResumeArguments(
                sessionId: sessionId,
                prompt: request.prompt,
                model: model,
                effort: request.effort,
                agentContext: request.agentContext
            )
        case .fork(let sessionId):
            if let issue = agentContextValidationIssue(for: request.agentContext) {
                return .failure(issue)
            }
            arguments = buildForkArguments(
                sessionId: sessionId,
                prompt: request.prompt,
                model: model,
                effort: request.effort,
                agentContext: request.agentContext
            )
        case .deduplicate:
            arguments = buildDeduplicationArguments(prompt: request.prompt, model: model)
        }

        return .success(.cli(ReviewProviderCLIInvocation(
            executablePath: executablePath,
            arguments: arguments,
            workingDirectory: workingDirectory,
            repoPath: repoPath,
            outputFormat: outputFormat,
            receivesGitHubToken: receivesGitHubToken
        )))
    }
}

extension PRReviewProvider {
    func reviewEnvironmentSummaries(repoPath: String, agentContext: ReviewAgentContextConfiguration) -> [String] { [] }

    /// Nil for API providers; callers use this instead of assuming every provider has a binary.
    var cliExecutableName: String? {
        (self as? any CLIReviewProvider)?.executableName
    }

    var cliExecutablePath: URL? {
        cliExecutableName.flatMap(ExecutableFinder.find)
    }
}

/// Centralized creation of built-in providers. Persisted provider IDs remain in
/// `PRReviewProviderType`; execution and UI code no longer need to duplicate factory switches.
enum PRReviewProviderRegistry {
    static func make(
        type: PRReviewProviderType,
        customCommand: String = "",
        customArguments: String = "--prompt {prompt}",
        configuration: PRReviewProviderConfiguration = .empty
    ) -> PRReviewProvider {
        switch type {
        case .claudeCode:
            ClaudeCodeProvider(configuration: configuration)
        case .codex:
            CodexProvider(configuration: configuration)
        case .custom:
            CustomProvider(customCommand: customCommand, customArguments: customArguments, configuration: configuration)
        }
    }
}

// MARK: - Provider output decoding

// Lossy decoding is the point here: invalid bytes become U+FFFD instead of dropping provider output.
// swiftlint:disable optional_data_string_conversion

/// Turns provider pipe reads into text. `availableData` returns whatever bytes are ready, so a
/// multi-byte UTF-8 character or a JSONL event can straddle two reads; decoding each read on its
/// own dropped or corrupted that chunk. Bytes that cannot form a whole line or character yet stay
/// buffered until the next read or `flush()`.
struct ProviderOutputDecoder {
    private var pending = Data()

    /// Complete lines without their LF or CRLF terminator.
    mutating func lines(appending data: Data) -> [String] {
        pending.append(data)
        var lines: [String] = []
        var lineStart = pending.startIndex
        while let newline = pending[lineStart...].firstIndex(of: 0x0A) {
            var line = pending[lineStart..<newline]
            if line.last == 0x0D { line = line.dropLast() }
            lines.append(String(decoding: line, as: UTF8.self))
            lineStart = pending.index(after: newline)
        }
        pending.removeSubrange(pending.startIndex..<lineStart)
        return lines
    }

    /// Everything up to the last whole character.
    mutating func text(appending data: Data) -> String {
        pending.append(data)
        let end = pending.endIndex - Self.incompleteSuffixLength(of: pending)
        let text = String(decoding: pending[pending.startIndex..<end], as: UTF8.self)
        pending.removeSubrange(pending.startIndex..<end)
        return text
    }

    /// The bytes left at end of stream. Invalid UTF-8 becomes U+FFFD instead of being dropped.
    mutating func flush() -> String {
        defer { pending.removeAll() }
        return String(decoding: pending, as: UTF8.self)
    }

    /// Length of a trailing UTF-8 sequence whose lead byte promises more bytes than are present.
    static func incompleteSuffixLength(of bytes: Data) -> Int {
        var index = bytes.endIndex
        var count = 0
        while index > bytes.startIndex, count < 4 {
            index = bytes.index(before: index)
            count += 1
            let byte = bytes[index]
            if byte & 0xC0 == 0x80 { continue }
            let expected: Int
            switch byte {
            case 0x00...0x7F: expected = 1
            case 0xC0...0xDF: expected = 2
            case 0xE0...0xEF: expected = 3
            case 0xF0...0xF7: expected = 4
            default: return 0
            }
            return expected > count ? count : 0
        }
        return 0
    }
}
// swiftlint:enable optional_data_string_conversion

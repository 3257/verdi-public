import Testing
import Foundation
@testable import Verdi

@Suite("Custom model IDs and model ID map", .serialized)
struct ReviewCustomModelsTests {
    private func makeDefaults() -> UserDefaults {
        let suite = "ReviewCustomModelsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func request(model: String?, operation: ReviewProviderOperation = .review) -> ReviewProviderRequest {
        ReviewProviderRequest(operation: operation, prURL: URL(string: "https://github.com/o/r/pull/1")!, prompt: "p",
            model: model, effort: nil, agentContext: .init(scope: .projectAndUser, loadMCP: false, restrictTools: false))
    }

    private func arguments(of provider: any PRReviewProvider, _ request: ReviewProviderRequest) -> [String] {
        guard case .success(.cli(let invocation)) = provider.makeInvocation(
            request: request, executablePath: URL(fileURLWithPath: "/usr/bin/true"), workingDirectory: nil, repoPath: nil
        ) else {
            Issue.record("Expected a CLI invocation")
            return []
        }
        return invocation.arguments
    }

    private func modelArgument(_ arguments: [String]) -> String? {
        arguments.firstIndex(of: "--model").map { arguments[$0 + 1] }
    }

    @Test("Codex cost rates survive a reload and refuse repeats and unusable prices", TimeLimitTrait.timeLimit(.minutes(1)))
    func codexCostRatesRoundTrip() {
        let defaults = makeDefaults()
        #expect(CodexCostRates.add(model: " global.openai.gpt-6.2-sol ", input: 3, cachedInput: 0.3, output: 15, defaults: defaults))
        #expect(CodexCostRates.add(model: "", input: 2, cachedInput: 0, output: 10, defaults: defaults))
        #expect(!CodexCostRates.add(model: "GLOBAL.openai.gpt-6.2-sol", input: 1, cachedInput: 0, output: 1, defaults: defaults))
        #expect(!CodexCostRates.add(model: "free", input: 0, cachedInput: 0, output: 0, defaults: defaults))
        #expect(!CodexCostRates.add(model: "negative", input: -1, cachedInput: 0, output: 1, defaults: defaults))
        #expect(CodexCostRates.entries(defaults: defaults) == [
            CodexCostRate(model: "global.openai.gpt-6.2-sol", input: 3, cachedInput: 0.3, output: 15),
            CodexCostRate(model: "", input: 2, cachedInput: 0, output: 10),
        ])
        CodexCostRates.remove(model: "", defaults: defaults)
        #expect(CodexCostRates.entries(defaults: defaults).map(\.model) == ["global.openai.gpt-6.2-sol"])
        #expect(CodexCostRates.price(from: " 1,75 ") == 1.75)
        #expect(CodexCostRates.price(from: "abc") == nil)
        #expect(CodexCostRates.price(from: "-1") == nil)
    }

    @Test("A Codex cost rate from Settings prices its model and the Codex default", TimeLimitTrait.timeLimit(.minutes(1)))
    func codexCostRatesPriceUsage() {
        let rates = [
            CodexCostRate(model: "global.openai.gpt-6.2-sol", input: 3, cachedInput: 0.3, output: 15),
            CodexCostRate(model: "", input: 2, cachedInput: 0.2, output: 10),
            CodexCostRate(model: "gpt-6-sol", input: 5, cachedInput: 0.5, output: 25),
        ]
        let event = "{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":1000000,\"cached_input_tokens\":500000,\"output_tokens\":100000}}"
        func cost(model: String?) -> ReviewUsage? {
            guard case .result(_, _, let usage?)? = CodexStreamParser.parseLine(event, model: model, customRates: rates).first else { return nil }
            return usage
        }
        // 0.5M uncached + 0.5M cached + 0.1M output at each rate
        #expect(abs((cost(model: "Global.OpenAI.gpt-6.2-sol")?.costUSD ?? 0) - 3.15) < 0.0001)
        #expect(abs((cost(model: nil)?.costUSD ?? 0) - 2.1) < 0.0001)
        #expect(cost(model: nil)?.costIsEstimated == true)
        // A rate from Settings wins over the built-in table; another model keeps the table's rate
        #expect(abs((cost(model: "gpt-6-sol")?.costUSD ?? 0) - 5.25) < 0.0001)
        #expect(abs((cost(model: "gpt-6-luna")?.costUSD ?? 0) - 0.105) < 0.0001)
        #expect(cost(model: "unknown-model")?.formattedCost == "Cost unavailable")
        #expect(CodexPricing.rate(for: nil, customRates: []) == nil)
    }

    @Test("Custom IDs survive a reload, trimmed", TimeLimitTrait.timeLimit(.minutes(1)))
    func customIDsRoundTripTrimmed() {
        let defaults = makeDefaults()

        let added = ReviewCustomModels.add(id: "  global.openai.gpt-6.3-astra \n", label: " Bedrock Astra ", provider: .codex, defaults: defaults)

        #expect(added)
        #expect(ReviewCustomModels.entries(for: .codex, defaults: defaults)
            == [CustomModelID(id: "global.openai.gpt-6.3-astra", label: "Bedrock Astra")])
    }

    @Test("Empty, repeated and catalog IDs are rejected", TimeLimitTrait.timeLimit(.minutes(1)))
    func rejectsEmptyAndDuplicates() {
        let defaults = makeDefaults()
        ReviewCustomModels.add(id: "global.openai.gpt-6-sol", provider: .codex, defaults: defaults)

        #expect(!ReviewCustomModels.add(id: "   ", provider: .codex, defaults: defaults))
        #expect(!ReviewCustomModels.add(id: "global.openai.gpt-6-sol ", label: "Other", provider: .codex, defaults: defaults))
        #expect(!ReviewCustomModels.add(id: "gpt-6-sol", provider: .codex, defaults: defaults))
        #expect(ReviewCustomModels.entries(for: .codex, defaults: defaults).count == 1)
    }

    @Test("Removing a custom ID leaves the others", TimeLimitTrait.timeLimit(.minutes(1)))
    func removesOneEntry() {
        let defaults = makeDefaults()
        ReviewCustomModels.add(id: "a", provider: .codex, defaults: defaults)
        ReviewCustomModels.add(id: "b", provider: .codex, defaults: defaults)

        ReviewCustomModels.remove(id: "a", provider: .codex, defaults: defaults)

        #expect(ReviewCustomModels.entries(for: .codex, defaults: defaults).map(\.id) == ["b"])
    }

    @Test("Custom IDs follow the catalog for their own provider only", TimeLimitTrait.timeLimit(.minutes(1)))
    func choicesAreProviderScoped() {
        let defaults = makeDefaults()
        ReviewCustomModels.add(id: "global.openai.gpt-6-sol", label: "", provider: .codex, defaults: defaults)
        ReviewCustomModels.add(id: "us.anthropic.claude-x", label: "Claude X", provider: .claudeCode, defaults: defaults)

        let codex = ReviewModelSettings.choices(for: .codex, defaults: defaults)
        let claude = ReviewModelSettings.choices(for: .claudeCode, defaults: defaults)

        #expect(codex.map(\.id) == CodexProvider().modelCatalog.choices.map(\.id) + ["global.openai.gpt-6-sol"])
        #expect(codex.last?.label == "global.openai.gpt-6-sol")
        #expect(!codex.contains { $0.id == "us.anthropic.claude-x" })
        #expect(claude.last == ReviewProviderModelChoice("us.anthropic.claude-x", "Claude X"))
        #expect(!claude.contains { $0.id == "global.openai.gpt-6-sol" })
    }

    @Test("A saved custom ID is not labelled as missing", TimeLimitTrait.timeLimit(.minutes(1)))
    func savedCustomIDIsNotMissing() {
        let defaults = makeDefaults()
        ReviewCustomModels.add(id: "global.openai.gpt-6-sol", provider: .codex, defaults: defaults)

        let known = ReviewModelSettings.choices(for: .codex, including: "global.openai.gpt-6-sol", defaults: defaults)
        let unknown = ReviewModelSettings.choices(for: .codex, including: "retired-model-id", defaults: defaults)

        #expect(known.first?.id == "")
        #expect(!known.contains { $0.label.contains("not in current catalog") })
        #expect(unknown.first?.label.contains("not in current catalog") == true)
    }

    @Test("Map rows reject empty sides and a repeated left-hand ID", TimeLimitTrait.timeLimit(.minutes(1)))
    func mapRejectsInvalidRows() {
        let defaults = makeDefaults()

        #expect(ReviewModelIDMap.add(from: " gpt-6-sol ", to: " global.openai.gpt-6-sol ", provider: .codex, defaults: defaults))
        #expect(!ReviewModelIDMap.add(from: "gpt-6-sol", to: "other", provider: .codex, defaults: defaults))
        #expect(!ReviewModelIDMap.add(from: "", to: "x", provider: .codex, defaults: defaults))
        #expect(!ReviewModelIDMap.add(from: "x", to: " ", provider: .codex, defaults: defaults))
        #expect(ReviewModelIDMap.entries(for: .codex, defaults: defaults)
            == [ModelIDMapping(from: "gpt-6-sol", to: "global.openai.gpt-6-sol")])
        #expect(ReviewModelIDMap.entries(for: .claudeCode, defaults: defaults).isEmpty)
    }

    @Test("The map never rewrites the CLI default", TimeLimitTrait.timeLimit(.minutes(1)))
    func mapKeepsCLIDefault() {
        let defaults = makeDefaults()
        ReviewModelIDMap.add(from: "gpt-6-sol", to: "global.openai.gpt-6-sol", provider: .codex, defaults: defaults)

        #expect(ReviewModelIDMap.resolved("gpt-6-sol", provider: .codex, defaults: defaults) == "global.openai.gpt-6-sol")
        #expect(ReviewModelIDMap.resolved("gpt-6-luna", provider: .codex, defaults: defaults) == "gpt-6-luna")
        #expect(ReviewModelIDMap.resolved("", provider: .codex, defaults: defaults) == "")
        #expect(ReviewModelIDMap.resolved(nil, provider: .codex, defaults: defaults) == nil)
        #expect(ReviewModelIDMap.resolved("gpt-6-sol", provider: .claudeCode, defaults: defaults) == "gpt-6-sol")
    }

    @Test("Provider invocations send the mapped model", TimeLimitTrait.timeLimit(.minutes(1)),
          arguments: [ReviewProviderOperation.review, .resume(sessionId: "s1"), .fork(sessionId: "s1"), .deduplicate])
    func invocationsSendMappedModel(operation: ReviewProviderOperation) {
        let key = ReviewModelIDMap.key(for: .codex)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        ReviewModelIDMap.add(from: "map-test-from", to: "map-test-to", provider: .codex)

        let mapped = arguments(of: CodexProvider(), request(model: "map-test-from", operation: operation))
        let unmapped = arguments(of: CodexProvider(), request(model: "map-test-other", operation: operation))
        let cliDefault = arguments(of: CodexProvider(), request(model: "", operation: operation))

        #expect(modelArgument(mapped) == "map-test-to")
        #expect(modelArgument(unmapped) == "map-test-other")
        #expect(!cliDefault.contains("--model"))
    }

    @Test("Claude invocations send the mapped model", TimeLimitTrait.timeLimit(.minutes(1)))
    func claudeInvocationSendsMappedModel() {
        let key = ReviewModelIDMap.key(for: .claudeCode)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        ReviewModelIDMap.add(from: "map-test-from", to: "map-test-to", provider: .claudeCode)

        #expect(modelArgument(arguments(of: ClaudeCodeProvider(), request(model: "map-test-from"))) == "map-test-to")
        #expect(modelArgument(arguments(of: CodexProvider(), request(model: "map-test-from"))) == "map-test-from")
    }

    @Test("Fallback candidates are mapped when they are sent", TimeLimitTrait.timeLimit(.minutes(1)))
    func fallbackCandidatesAreMapped() {
        let defaults = makeDefaults()
        ReviewModelIDMap.add(from: "gpt-6-luna", to: "global.openai.gpt-6-luna", provider: .codex, defaults: defaults)
        let failed = request(model: "gpt-6-sol")
        let error = OrchestratorError.providerReportedError("The provided model identifier is invalid.")

        let candidates = CodexProvider().fallbackModels(for: failed, after: error)
        let sent = candidates.map { ReviewProviderFunctionality.sentModel($0, provider: .codex, defaults: defaults) }

        #expect(candidates == ["gpt-6-luna", "gpt-5.6-luna"])
        #expect(sent == ["global.openai.gpt-6-luna", "gpt-5.6-luna"])
    }

    @Test(TimeLimitTrait.timeLimit(.minutes(1)))
    func nextFallbackModel_whenACandidateMapsToARejectedID_shouldSkipIt() {
        let defaults = makeDefaults()
        ReviewModelIDMap.add(from: "gpt-6-sol", to: "bedrock-sol", provider: .codex, defaults: defaults)
        ReviewModelIDMap.add(from: "gpt-6-luna", to: "bedrock-sol", provider: .codex, defaults: defaults)
        let rejected: Set<String> = [ReviewProviderFunctionality.sentModel("gpt-6-sol", provider: .codex, defaults: defaults)]

        let next = ReviewProviderFunctionality.nextFallbackModel(
            ["gpt-6-luna", "gpt-5.6-luna"], attemptedSentModels: rejected, provider: .codex, defaults: defaults)

        #expect(next == "gpt-5.6-luna")
    }

    @Test(TimeLimitTrait.timeLimit(.minutes(1)))
    func nextFallbackModel_whenEveryCandidateMapsToARejectedID_shouldReturnNil() {
        let defaults = makeDefaults()
        ReviewModelIDMap.add(from: "gpt-6-luna", to: "bedrock-sol", provider: .codex, defaults: defaults)
        ReviewModelIDMap.add(from: "gpt-5.6-luna", to: "bedrock-sol", provider: .codex, defaults: defaults)

        let next = ReviewProviderFunctionality.nextFallbackModel(
            ["gpt-6-luna", "gpt-5.6-luna"], attemptedSentModels: ["bedrock-sol"], provider: .codex, defaults: defaults)

        #expect(next == nil)
    }

    @Test("A Bedrock invalid model identifier error offers fallbacks; authorization errors do not",
          TimeLimitTrait.timeLimit(.minutes(1)))
    func invalidIdentifierTriggersFallback() {
        let failed = request(model: "gpt-6-sol")
        let bedrock = #"{"error":{"message":"The provided model identifier is invalid.","type":"invalid_request_error","code":"validation_error"}}"#

        #expect(!CodexProvider().fallbackModels(for: failed, after: OrchestratorError.providerReportedError(bedrock)).isEmpty)
        #expect(CodexProvider().fallbackModels(for: failed, after: OrchestratorError.providerReportedError(
            "The provided model identifier is invalid. Unauthorized")).isEmpty)
        #expect(CodexProvider().fallbackModels(for: failed, after: OrchestratorError.providerReportedError("unauthorized")).isEmpty)
    }
}

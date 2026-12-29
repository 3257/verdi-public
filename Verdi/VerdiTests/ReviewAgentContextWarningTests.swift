import Testing
import Foundation
@testable import Verdi

@Suite("Agent context provider warning")
struct ReviewAgentContextWarningTests {
    @Test(TimeLimitTrait.timeLimit(.minutes(1)))
    func text_whenCodexLoadsMCPWithLimitedTools_shouldSayReviewsFail() throws {
        let configuration = ReviewAgentContextConfiguration(scope: .projectAndUser, loadMCP: true, restrictTools: true)

        let text = try #require(ReviewAgentContextWarning.text(for: CodexProvider(), configuration: configuration))

        #expect(text.hasPrefix("\(PRReviewProviderType.codex.displayName) reviews fail with these choices."))
        #expect(text.contains(ReviewAgentContextValidationIssue.restrictedMCPTools.errorDescription ?? "missing"))
    }

    @Test(TimeLimitTrait.timeLimit(.minutes(1)))
    func text_whenCodexGetsANarrowerInstructionScope_shouldSayItLoadsBoth() {
        let configuration = ReviewAgentContextConfiguration(scope: .project, loadMCP: false, restrictTools: true)

        let text = ReviewAgentContextWarning.text(for: CodexProvider(), configuration: configuration)

        #expect(text == "\(PRReviewProviderType.codex.displayName) always loads repository and personal instructions, whatever is chosen here.")
    }

    @Test(
        "Choices the provider runs as chosen need no warning",
        TimeLimitTrait.timeLimit(.minutes(1)),
        arguments: [
            (PRReviewProviderType.codex, InstructionFileScope.projectAndUser, false),
            (.claudeCode, .project, true),
        ]
    )
    func text_whenTheProviderHonoursTheChoices_shouldReturnNil(provider: PRReviewProviderType, scope: InstructionFileScope, loadMCP: Bool) {
        let configuration = ReviewAgentContextConfiguration(scope: scope, loadMCP: loadMCP, restrictTools: true)

        #expect(ReviewAgentContextWarning.text(for: PRReviewProviderRegistry.make(type: provider), configuration: configuration) == nil)
    }
}

import Testing
import Foundation
@testable import Verdi

@Suite("Typed model IDs")
struct ReviewModelIDEntryTests {
    private func makeDefaults() -> UserDefaults {
        let suite = "ReviewModelIDEntryTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test(TimeLimitTrait.timeLimit(.minutes(1)))
    func submit_whenTheIDIsNew_shouldReturnItTrimmedAndListItInEveryPicker() {
        let defaults = makeDefaults()

        let id = ReviewModelIDEntry.submit("  global.openai.gpt-6.3-astra \n", provider: .codex, defaults: defaults)

        #expect(id == "global.openai.gpt-6.3-astra")
        #expect(ReviewModelSettings.choices(for: .codex, defaults: defaults).contains { $0.id == "global.openai.gpt-6.3-astra" })
    }

    @Test(TimeLimitTrait.timeLimit(.minutes(1)))
    func submit_whenTheIDIsInTheCatalog_shouldSelectItWithoutAddingACustomID() {
        let defaults = makeDefaults()
        let catalogID = ReviewModelSettings.choices(for: .codex, defaults: defaults).first { !$0.id.isEmpty }?.id ?? ""

        let id = ReviewModelIDEntry.submit(catalogID, provider: .codex, defaults: defaults)

        #expect(id == catalogID)
        #expect(ReviewCustomModels.entries(for: .codex, defaults: defaults).isEmpty)
    }

    @Test(TimeLimitTrait.timeLimit(.minutes(1)), arguments: ["", "   \n", ReviewModelIDEntry.tag])
    func submit_whenTheInputIsEmptyOrThePickerTag_shouldSelectNothing(input: String) {
        let defaults = makeDefaults()

        let id = ReviewModelIDEntry.submit(input, provider: .codex, defaults: defaults)

        #expect(id == nil)
        #expect(ReviewCustomModels.entries(for: .codex, defaults: defaults).isEmpty)
    }
}

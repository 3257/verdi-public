import Testing
import Foundation
@testable import Verdi

@Suite("Finding verification settings")
struct FindingVerificationSettingsTests {
    private func makeDefaults() -> UserDefaults {
        let suite = "FindingVerificationSettingsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test(TimeLimitTrait.timeLimit(.minutes(1)))
    func saveField_whenOnlyAutomaticRevalidationChanges_shouldLeaveModelAndEffortInherited() {
        let defaults = makeDefaults()
        var settings = FindingVerificationSettings.load(for: .codex, defaults: defaults)
        settings.automaticallyRevalidate = true

        settings.save(.automaticallyRevalidate, for: .codex, defaults: defaults)

        #expect(defaults.bool(forKey: FindingVerificationSettings.automaticKey(for: .codex)))
        #expect(defaults.object(forKey: FindingVerificationSettings.modelKey(for: .codex)) == nil)
        #expect(defaults.object(forKey: FindingVerificationSettings.effortKey(for: .codex)) == nil)
    }

    @Test(TimeLimitTrait.timeLimit(.minutes(1)))
    func saveField_whenTheModelChanges_shouldWriteOnlyTheModel() {
        let defaults = makeDefaults()
        var settings = FindingVerificationSettings.load(for: .codex, defaults: defaults)
        settings.model = "global.openai.gpt-6.3-astra"

        settings.save(.model, for: .codex, defaults: defaults)

        #expect(FindingVerificationSettings.load(for: .codex, defaults: defaults).model == "global.openai.gpt-6.3-astra")
        #expect(defaults.object(forKey: FindingVerificationSettings.effortKey(for: .codex)) == nil)
        #expect(defaults.object(forKey: FindingVerificationSettings.automaticKey(for: .codex)) == nil)
    }
}

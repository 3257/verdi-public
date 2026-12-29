import Testing
@testable import Verdi

@Suite("Repository Effort Note Tests")
struct RepositoryEffortNoteTests {
    @Test(TimeLimitTrait.timeLimit(.minutes(1)))
    func text_whenRepositoryEffortDiffersFromPresetEffort_shouldNameThePreset() {
        let note = RepositoryEffortNote.text(repositoryEffort: "high", presetEffort: "low", presetName: "Quick")

        #expect(note == "This repository's effort replaces the effort that Quick sets.")
    }

    @Test(TimeLimitTrait.timeLimit(.minutes(1)), arguments: [
        (nil as String?, "low" as String?),
        ("low", "low"),
        ("high", nil)
    ])
    func text_whenNothingIsReplaced_shouldReturnNil(repositoryEffort: String?, presetEffort: String?) {
        #expect(RepositoryEffortNote.text(repositoryEffort: repositoryEffort, presetEffort: presetEffort, presetName: "Quick") == nil)
    }
}

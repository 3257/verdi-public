import Foundation
import Testing
@testable import Verdi

/// The ring moves through the findings by index, so the ends of the list and a stale current id
/// are pinned here rather than found by a reviewer whose focus jumped.
@Suite("Finding Keyboard Tests")
struct FindingKeyboardTests {

    private static let ids = (0..<5).map { _ in UUID() }

    @MainActor
    @Test("Retained selection callbacks preserve later selections and comment edits")
    func retainedSelectionCallback() {
        let state = ReviewFindingState()
        let first = PRRecommendation(title: "First", comment: "Original")
        let second = PRRecommendation(title: "Second", comment: "Original")
        state.recommendations = [first, second]
        let toggleFirst = { state.toggleApproval(id: first.id) }
        let toggleSecond = { state.toggleApproval(id: second.id) }
        toggleFirst()
        state.recommendations[0].comment = "Edited after the callback was created"
        toggleSecond()
        #expect(state.recommendations.allSatisfy { $0.isApproved })
        toggleFirst()
        #expect(!state.recommendations[0].isApproved)
        #expect(state.recommendations[1].isApproved)
        #expect(state.recommendations[0].comment == "Edited after the callback was created")
        state.recommendations.removeFirst()
        toggleFirst()
        #expect(state.recommendations.count == 1)
        #expect(state.recommendations[0].isApproved)
    }

    @MainActor
    @Test("Posted findings cannot be selected by a retained keyboard callback")
    func postedFindingSelection() {
        let state = ReviewFindingState()
        let finding = PRRecommendation(title: "Finding", comment: "Original")
        state.recommendations = [finding]
        let toggle = { state.toggleApproval(id: finding.id) }
        state.recommendations[0].isApplied = true
        toggle()
        #expect(!state.recommendations[0].isApproved)
    }

    @Test("An empty review has nowhere to move")
    func empty() {
        #expect(FindingKeyboard.nextId(from: nil, in: [], step: 1) == nil)
        #expect(FindingKeyboard.nextId(from: UUID(), in: [], step: -1) == nil)
    }

    @Test("A single finding stays focused at both ends")
    func single() {
        let only = [UUID()]
        #expect(FindingKeyboard.nextId(from: nil, in: only, step: 1) == only[0])
        #expect(FindingKeyboard.nextId(from: only[0], in: only, step: 1) == only[0])
        #expect(FindingKeyboard.nextId(from: only[0], in: only, step: -1) == only[0])
    }

    @Test("Down starts at the first finding, up at the last")
    func startsAtAnEnd() {
        #expect(FindingKeyboard.nextId(from: nil, in: Self.ids, step: 1) == Self.ids.first)
        #expect(FindingKeyboard.nextId(from: nil, in: Self.ids, step: -1) == Self.ids.last)
    }

    @Test("Moving runs through the list one finding at a time")
    func movesOneStep() {
        #expect(FindingKeyboard.nextId(from: Self.ids[0], in: Self.ids, step: 1) == Self.ids[1])
        #expect(FindingKeyboard.nextId(from: Self.ids[3], in: Self.ids, step: 1) == Self.ids[4])
        #expect(FindingKeyboard.nextId(from: Self.ids[3], in: Self.ids, step: -1) == Self.ids[2])
    }

    @Test("The ends clamp instead of wrapping")
    func clampsAtBothEnds() {
        #expect(FindingKeyboard.nextId(from: Self.ids[4], in: Self.ids, step: 1) == Self.ids[4])
        #expect(FindingKeyboard.nextId(from: Self.ids[0], in: Self.ids, step: -1) == Self.ids[0])
    }

    @Test("A finding deleted under the ring restarts at the nearer end")
    func unknownCurrent() {
        #expect(FindingKeyboard.nextId(from: UUID(), in: Self.ids, step: 1) == Self.ids.first)
        #expect(FindingKeyboard.nextId(from: UUID(), in: Self.ids, step: -1) == Self.ids.last)
    }

    @Test("A step of zero keeps the focused finding")
    func noStep() {
        #expect(FindingKeyboard.nextId(from: Self.ids[2], in: Self.ids, step: 0) == Self.ids[2])
    }

    @Test("An open comment editor owns the keyboard: Return, Space and navigation may not fire")
    func editingIgnoresEveryCommand() {
        // Every command the list handles itself: the letters/arrows, Return (open in diff),
        // Space (select), delete and edit.
        let listCommands: [FindingCommand] = [.next, .previous, .toggleSelection, .openInDiff, .edit, .investigate, .delete]
        for command in listCommands {
            #expect(!FindingKeyboard.shouldHandle(isEditing: true, isAvailable: true),
                    "\(command.rawValue) must not act while a comment is being edited")
        }
    }

    @Test("A key acts only when the list is not editing and the command is available")
    func handleGate() {
        #expect(FindingKeyboard.shouldHandle(isEditing: false, isAvailable: true))
        #expect(!FindingKeyboard.shouldHandle(isEditing: false, isAvailable: false))
    }

    @Test("Opening a finding location sends its file and line to the diff navigator")
    func findingLocationNavigation() {
        var focused = false
        var opened: (String, Int?)?

        FindingFileNavigation.navigate(
            file: "Sources/Feature.swift",
            line: 42,
            onFocus: { focused = true },
            onNavigateToFile: { opened = ($0, $1) }
        )

        #expect(focused)
        #expect(opened?.0 == "Sources/Feature.swift")
        #expect(opened?.1 == 42)
    }

    @Test("A general finding without a file does not navigate")
    func generalFindingDoesNotNavigate() {
        var focused = false
        var didNavigate = false

        FindingFileNavigation.navigate(
            file: nil,
            line: nil,
            onFocus: { focused = true },
            onNavigateToFile: { _, _ in didNavigate = true }
        )

        #expect(!focused)
        #expect(!didNavigate)
    }
}

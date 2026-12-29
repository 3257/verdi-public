import SwiftUI

/// What can be done to the focused finding. One enum for the keys, the Findings menu and the
/// row's accessibility actions, so a new action cannot reach one path and miss another.
enum FindingCommand: String, CaseIterable, Hashable {
    case next
    case previous
    case toggleSelection
    case openInDiff
    case edit
    case investigate
    case delete
    case post

    /// The menu wording. The row's accessibility actions keep the button labels instead, because
    /// they act on their own finding rather than on the focused one.
    var title: String {
        switch self {
        case .next: "Next Finding"
        case .previous: "Previous Finding"
        case .toggleSelection: "Toggle Selection"
        case .openInDiff: "Open in Diff"
        case .edit: "Edit Comment"
        case .investigate: "Investigate"
        case .delete: "Delete Finding"
        case .post: "Post Selected"
        }
    }

    /// Every menu shortcut carries a modifier. The bare keys the findings list handles itself
    /// are letters and arrows: as menu shortcuts they would be taken from every text field in
    /// the app.
    var shortcut: KeyboardShortcut {
        switch self {
        case .next: KeyboardShortcut(.downArrow, modifiers: [.option])
        case .previous: KeyboardShortcut(.upArrow, modifiers: [.option])
        case .toggleSelection: KeyboardShortcut("s", modifiers: [.command, .shift])
        case .openInDiff: KeyboardShortcut("o", modifiers: [.command, .shift])
        case .edit: KeyboardShortcut("e", modifiers: [.command, .shift])
        case .investigate: KeyboardShortcut("i", modifiers: [.command, .shift])
        case .delete: KeyboardShortcut(.delete, modifiers: [.command])
        case .post: KeyboardShortcut(.return, modifiers: [.command])
        }
    }
}

/// What the review on screen lets the menu do. Compared on the commands it offers, not on the
/// closure: two reviews with the same offer are the same menu.
struct FindingCommandActions: Equatable {
    let available: Set<FindingCommand>
    let perform: @MainActor (FindingCommand) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.available == rhs.available }
}

private struct FindingActionsKey: FocusedValueKey {
    typealias Value = FindingCommandActions
}

extension FocusedValues {
    var findingActions: FindingCommandActions? {
        get { self[FindingActionsKey.self] }
        set { self[FindingActionsKey.self] = newValue }
    }
}

/// The Findings menu. It reaches the open review through the focused scene value, so its items
/// are enabled exactly while a review's findings are on screen and greyed out otherwise.
struct FindingsCommands: Commands {
    @FocusedValue(\.findingActions) private var actions

    var body: some Commands {
        CommandMenu("Findings") {
            FindingMenuItem(command: .next, actions: actions)
            FindingMenuItem(command: .previous, actions: actions)
            Divider()
            FindingMenuItem(command: .toggleSelection, actions: actions)
            FindingMenuItem(command: .openInDiff, actions: actions)
            FindingMenuItem(command: .edit, actions: actions)
            FindingMenuItem(command: .investigate, actions: actions)
            Divider()
            FindingMenuItem(command: .delete, actions: actions)
            Divider()
            FindingMenuItem(command: .post, actions: actions)
        }
    }
}

/// One Findings menu item, so the title, the shortcut and the enablement rule are written once.
private struct FindingMenuItem: View {
    let command: FindingCommand
    let actions: FindingCommandActions?

    var body: some View {
        Button(command.title) { actions?.perform(command) }
            .keyboardShortcut(command.shortcut)
            .disabled(actions?.available.contains(command) != true)
    }
}

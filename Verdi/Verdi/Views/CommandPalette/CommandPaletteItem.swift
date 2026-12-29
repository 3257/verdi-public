import SwiftUI

/// One thing the ⌘K palette can do: a review of a pasted PR, an action on the open review, a place
/// to go, or a review to open
struct CommandPaletteItem: Identifiable {
    enum Section: Int, CaseIterable, Comparable {
        case pullRequest, review, goTo, reviews, app

        var title: String {
            switch self {
            case .pullRequest: "Pull request"
            case .review: "This review"
            case .goTo: "Go to"
            case .reviews: "Reviewed PRs"
            case .app: "Verdi"
            }
        }

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    let id: String
    let title: String
    var subtitle: String = ""
    let systemImage: String
    /// The menu shortcut that does the same, shown so the palette also teaches the keys
    var shortcut: String = ""
    let section: Section
    let perform: @MainActor () -> Void
}

/// One query's results grouped as drawn. The palette builds this once per keystroke: computed
/// from `body`, the ~600-item filter ran once per section and once per row.
struct CommandPaletteResults {
    struct Group: Identifiable {
        let section: CommandPaletteItem.Section
        let items: [CommandPaletteItem]
        var id: CommandPaletteItem.Section { section }
    }

    let items: [CommandPaletteItem]
    let groups: [Group]
    /// Item ids in the order the list draws them, for arrow-key movement
    let orderedIds: [String]

    init(items: [CommandPaletteItem]) {
        self.items = items
        groups = CommandPaletteItem.Section.allCases.compactMap { section in
            let sectionItems = items.filter { $0.section == section }
            return sectionItems.isEmpty ? nil : Group(section: section, items: sectionItems)
        }
        orderedIds = groups.flatMap { $0.items.map(\.id) }
    }
}

enum CommandPalette {
    static let maximumResults = 40

    /// The item made from the typed text itself leads, then the matching items
    static func results(_ items: [CommandPaletteItem], query: String,
                        queryItem: CommandPaletteItem?) -> CommandPaletteResults {
        CommandPaletteResults(items: (queryItem.map { [$0] } ?? []) + matches(items, query: query))
    }

    /// Items whose title or subtitle contain every typed word, in section order. An empty query
    /// lists every action and destination but no reviewed PRs.
    static func matches(_ items: [CommandPaletteItem], query: String) -> [CommandPaletteItem] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else {
            let actions = items.enumerated().filter { $0.element.section != .reviews }
            let ordered = actions.sorted { lhs, rhs in
                lhs.element.section != rhs.element.section ? lhs.element.section < rhs.element.section : lhs.offset < rhs.offset
            }
            return Array(ordered.map(\.element).prefix(maximumResults))
        }
        let found = items.filter { item in
            let text = "\(item.title) \(item.subtitle)"
            return words.allSatisfy { text.localizedStandardContains($0) }
        }
        let trimmed = query.trimmingCharacters(in: .whitespaces).lowercased()
        // Grouped by section as drawn; within a section, titles that start with the query lead
        let ranked = found.enumerated().sorted { lhs, rhs in
            if lhs.element.section != rhs.element.section { return lhs.element.section < rhs.element.section }
            let lhsPrefix = lhs.element.title.lowercased().hasPrefix(trimmed)
            let rhsPrefix = rhs.element.title.lowercased().hasPrefix(trimmed)
            if lhsPrefix != rhsPrefix { return lhsPrefix }
            return lhs.offset < rhs.offset
        }.map(\.element)
        return Array(ranked.prefix(maximumResults))
    }

    /// The finding commands the open review offers, worded as in the Findings menu
    static func findingItems(_ actions: FindingCommandActions?) -> [CommandPaletteItem] {
        guard let actions else { return [] }
        return FindingCommand.allCases.filter(actions.available.contains).map { command in
            CommandPaletteItem(id: "finding.\(command.rawValue)", title: command.title,
                               systemImage: command.systemImage, shortcut: command.shortcutLabel,
                               section: .review) { actions.perform(command) }
        }
    }
}

extension FindingCommand {
    var systemImage: String {
        switch self {
        case .next: "chevron.down"
        case .previous: "chevron.up"
        case .toggleSelection: "checkmark.square"
        case .openInDiff: FindingAction.openInDiff.systemImage
        case .edit: FindingAction.edit.systemImage
        case .investigate: FindingAction.investigate.systemImage
        case .delete: FindingAction.delete.systemImage
        case .post: "paperplane"
        }
    }

    /// The shortcut as the menu prints it
    var shortcutLabel: String {
        let modifiers = shortcut.modifiers
        var label = ""
        if modifiers.contains(.option) { label += "⌥" }
        if modifiers.contains(.shift) { label += "⇧" }
        if modifiers.contains(.command) { label += "⌘" }
        switch shortcut.key {
        case .downArrow: label += "↓"
        case .upArrow: label += "↑"
        case .return: label += "↩"
        case .delete: label += "⌫"
        default: label += String(shortcut.key.character).uppercased()
        }
        return label
    }
}

/// The open review's header actions, offered to the palette by the review screen
/// A class with a stable identity, like `OpenCommandPaletteAction`: the items are built when the
/// palette opens, not on every render of the review screen.
@MainActor
final class ReviewPaletteActions {
    private var makeItems: @MainActor () -> [CommandPaletteItem] = { [] }
    var items: [CommandPaletteItem] { makeItems() }

    func updating(_ makeItems: @escaping @MainActor () -> [CommandPaletteItem]) -> Self {
        self.makeItems = makeItems
        return self
    }
}

private struct ReviewPaletteActionsKey: FocusedValueKey {
    typealias Value = ReviewPaletteActions
}

extension FocusedValues {
    var reviewPaletteActions: ReviewPaletteActions? {
        get { self[ReviewPaletteActionsKey.self] }
        set { self[ReviewPaletteActionsKey.self] = newValue }
    }
}

/// Opens the palette in the key window; set only while the palette is turned on in Settings
/// A class so the focused value keeps one identity across renders (see `ReviewClipboardAction`)
@MainActor
final class OpenCommandPaletteAction {
    private(set) var open: @MainActor () -> Void = {}

    func updating(_ open: @escaping @MainActor () -> Void) -> Self {
        self.open = open
        return self
    }
}

private struct OpenCommandPaletteKey: FocusedValueKey {
    typealias Value = OpenCommandPaletteAction
}

extension FocusedValues {
    var openCommandPalette: OpenCommandPaletteAction? {
        get { self[OpenCommandPaletteKey.self] }
        set { self[OpenCommandPaletteKey.self] = newValue }
    }
}

/// View → Quick Actions… (⌘K), present only while the palette is turned on
struct CommandPaletteCommands: Commands {
    @FocusedValue(\.openCommandPalette) private var openPalette

    var body: some Commands {
        CommandGroup(before: .toolbar) {
            Button("Quick Actions…") { openPalette?.open() }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(openPalette == nil)
            Divider()
        }
    }
}

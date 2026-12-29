import Testing
@testable import Verdi

@Suite("Command palette")
@MainActor
struct CommandPaletteTests {
    private func item(_ id: String, _ title: String, _ section: CommandPaletteItem.Section,
                      subtitle: String = "") -> CommandPaletteItem {
        CommandPaletteItem(id: id, title: title, subtitle: subtitle, systemImage: "circle", section: section) {}
    }

    private var items: [CommandPaletteItem] {
        [
            item("settings", "Settings…", .app),
            item("activity", "Activity", .goTo),
            item("review.1", "Update dependencies", .reviews, subtitle: "#3 · o/repo-b · user3"),
            item("post", "Post Selected", .review),
            item("open-pr", "Open PR on GitHub", .review),
        ]
    }

    @Test("An empty query lists actions and places in section order, without reviewed PRs")
    func emptyQuery() {
        #expect(CommandPalette.matches(items, query: "").map(\.id) == ["post", "open-pr", "activity", "settings"])
    }

    @Test("Every typed word must match the title or the subtitle")
    func everyWordMatches() {
        #expect(CommandPalette.matches(items, query: "repo-b user3").map(\.id) == ["review.1"])
        #expect(CommandPalette.matches(items, query: "open github").map(\.id) == ["open-pr"])
        #expect(CommandPalette.matches(items, query: "missing").isEmpty)
    }

    @Test("Within a section, titles that start with the query come first")
    func prefixLeads() {
        let review = [item("a", "Open Diff", .review), item("b", "Post Selected", .review)]
        #expect(CommandPalette.matches(review, query: "p").map(\.id) == ["b", "a"])
    }

    @Test("Finding commands are offered only while the review offers them")
    func findingCommandsFollowAvailability() {
        let actions = FindingCommandActions(available: [.post, .next], perform: { _ in })
        #expect(CommandPalette.findingItems(actions).map(\.title) == ["Next Finding", "Post Selected"])
        #expect(CommandPalette.findingItems(nil).isEmpty)
        #expect(FindingCommand.post.shortcutLabel == "⌘↩")
        #expect(FindingCommand.toggleSelection.shortcutLabel == "⇧⌘S")
    }

    @Test("Results are grouped once per query, with the pasted PR item leading")
    func resultsGroupOncePerQuery() {
        let pasted = item("pasted", "Review owner/repo#7", .pullRequest)
        let results = CommandPalette.results(items, query: "o", queryItem: pasted)
        #expect(results.items.first?.id == "pasted")
        #expect(results.groups.map(\.section) == [.pullRequest, .review, .reviews])
        #expect(results.orderedIds == results.groups.flatMap { $0.items.map(\.id) })
        #expect(results.orderedIds.first == "pasted")

        let empty = CommandPalette.results(items, query: "", queryItem: nil)
        #expect(empty.orderedIds == ["post", "open-pr", "activity", "settings"])
        #expect(CommandPalette.results(items, query: "missing", queryItem: nil).groups.isEmpty)
    }

    /// A focused value that is a new instance on every render is re-published on every render,
    /// which kept the main window updating without end while a review ran.
    @Test("Focused actions keep one instance across renders and run the latest closure")
    func focusedActionsKeepOneInstance() {
        final class Calls { var names: [String] = [] }
        let calls = Calls()

        let palette = OpenCommandPaletteAction()
        #expect(palette.updating { calls.names.append("palette 1") } === palette)
        #expect(palette.updating { calls.names.append("palette 2") } === palette)
        palette.open()

        let clipboard = ReviewClipboardAction()
        #expect(clipboard.updating { calls.names.append("clipboard 1") } === clipboard)
        #expect(clipboard.updating { calls.names.append("clipboard 2") } === clipboard)
        clipboard.open()

        #expect(calls.names == ["palette 2", "clipboard 2"])

        let review = ReviewPaletteActions()
        #expect(review.items.isEmpty)
        #expect(review.updating { [self.item("old", "Old", .review)] } === review)
        #expect(review.updating { [self.item("open-pr", "Open PR on GitHub", .review)] } === review)
        #expect(review.items.map(\.id) == ["open-pr"])
    }
}

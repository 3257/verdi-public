import SwiftUI

/// ⌘K: type to find an action, a destination or a reviewed PR, then press Return
struct CommandPaletteView: View {
    let items: [CommandPaletteItem]
    /// An item made from the typed text itself, such as a review of a pasted PR link
    var itemForQuery: (String) -> CommandPaletteItem? = { _ in nil }
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var highlightedId: String?
    @State private var results: CommandPaletteResults
    @FocusState private var isSearchFocused: Bool

    init(items: [CommandPaletteItem], itemForQuery: @escaping (String) -> CommandPaletteItem? = { _ in nil }) {
        self.items = items
        self.itemForQuery = itemForQuery
        _results = State(initialValue: CommandPalette.results(items, query: "", queryItem: itemForQuery("")))
    }

    private var highlighted: CommandPaletteItem? {
        results.items.first { $0.id == highlightedId } ?? results.items.first
    }

    var body: some View {
        let highlightedItemId = highlighted?.id
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Type a command, a place or a PR", text: $query)
                    .textFieldStyle(.plain)
                    .font(AppTypography.font(.title3))
                    .focused($isSearchFocused)
                    .onSubmit(run)
                    .onKeyPress(.downArrow) { move(1) }
                    .onKeyPress(.upArrow) { move(-1) }
                    .accessibilityIdentifier("command-palette-field")
            }
            .padding(14)

            Divider()

            ScrollViewReader { proxy in
                List {
                    ForEach(results.groups) { group in
                        Section(group.section.title) {
                            ForEach(group.items) { item in
                                row(item, isHighlighted: item.id == highlightedItemId)
                                    .id(item.id)
                            }
                        }
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .onChange(of: highlightedId) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
                .overlay {
                    if results.items.isEmpty {
                        ContentUnavailableView.search(text: query)
                    }
                }
            }
        }
        .frame(width: 560, height: 420)
        .onAppear { isSearchFocused = true }
        .onChange(of: query) { _, newQuery in
            let updated = CommandPalette.results(items, query: newQuery, queryItem: itemForQuery(newQuery))
            results = updated
            highlightedId = updated.items.first?.id
        }
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
    }

    private func row(_ item: CommandPaletteItem, isHighlighted: Bool) -> some View {
        Button {
            perform(item)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: item.systemImage)
                    .frame(width: 18)
                    .foregroundStyle(isHighlighted ? AppPalette.current.onAction : .secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .lineLimit(1)
                    if !item.subtitle.isEmpty {
                        Text(item.subtitle)
                            .font(AppTypography.font(.caption))
                            .foregroundStyle(isHighlighted ? AppPalette.current.onAction.opacity(0.85) : .secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if !item.shortcut.isEmpty {
                    Text(item.shortcut)
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(isHighlighted ? AppPalette.current.onAction.opacity(0.85) : .secondary)
                }
            }
            .padding(.vertical, 3)
            .padding(.horizontal, 6)
            .foregroundStyle(isHighlighted ? AppPalette.current.onAction : .primary)
            .background(isHighlighted ? Color.appAction : .clear, in: .rect(cornerRadius: AppCornerRadius.compact))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("command-palette-item-\(item.id)")
    }

    private func move(_ step: Int) -> KeyPress.Result {
        let ids = results.orderedIds
        guard !ids.isEmpty else { return .ignored }
        let current = highlighted.flatMap { ids.firstIndex(of: $0.id) } ?? 0
        highlightedId = ids[min(max(current + step, 0), ids.count - 1)]
        return .handled
    }

    private func run() {
        if let highlighted { perform(highlighted) }
    }

    private func perform(_ item: CommandPaletteItem) {
        dismiss()
        // After the sheet closes, so an action that opens its own sheet is not refused
        Task { @MainActor in
            await Task.yield()
            item.perform()
        }
    }
}

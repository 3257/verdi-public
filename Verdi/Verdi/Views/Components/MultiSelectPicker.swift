import SwiftUI

/// A multi-select dropdown picker with optional chip display
struct MultiSelectPicker<T: Hashable>: View {
    let title: String
    let options: [T]
    @Binding var selection: Set<T>
    let labelForOption: (T) -> String
    var showChips: Bool = true
    var showAllOption: Bool = false
    var allOptionLabel: String = "All"

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Menu dropdown
            Menu {
                // "All" option at the top if enabled
                if showAllOption {
                    Button {
                        selection.removeAll()
                    } label: {
                        HStack {
                            Text(allOptionLabel)
                            if selection.isEmpty {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    Divider()
                }

                ForEach(options, id: \.self) { option in
                    Button {
                        toggleSelection(option)
                    } label: {
                        HStack {
                            Text(labelForOption(option))
                            if selection.contains(option) {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack {
                    Text(title)
                    Spacer()
                    Text(selectionLabel)
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(backgroundColor)
                .clipShape(.rect(cornerRadius: AppCornerRadius.control, style: .continuous))
            }
            .onHover { hovering in
                withAnimation(.easeInOut(duration: 0.15)) {
                    isHovered = hovering
                }
            }

            // Chips (if enabled and has selection)
            if showChips && !selection.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(Array(selection), id: \.self) { item in
                        FilterChip(label: labelForOption(item)) {
                            selection.remove(item)
                        }
                    }
                }
            }
        }
    }

    private var backgroundColor: Color {
        isHovered ? Color.secondary.opacity(0.15) : Color.secondary.opacity(0.1)
    }

    private var selectionLabel: String {
        if selection.isEmpty {
            return "All"
        } else if selection.count == 1, let first = selection.first {
            return labelForOption(first)
        } else {
            return "\(selection.count) selected"
        }
    }

    private func toggleSelection(_ option: T) {
        if selection.contains(option) {
            selection.remove(option)
        } else {
            selection.insert(option)
        }
    }
}

/// Team selector shared by the inline query controls and the saved-query editor.
/// It uses the signed-in account's memberships, because those are the teams GitHub can request
/// this person to review for.
struct GitHubTeamFilterPicker: View {
    @Binding var selection: Set<String>
    @State private var identity: GitHubIdentity? = GitHubIdentityStore.current()
    @State private var isLoading = false
    @State private var isPresented = false
    @State private var searchText = ""

    private var teamPaths: [String] {
        let known = identity?.teams.map(\.path) ?? []
        return Array(Set(known).union(selection)).sorted {
            teamLabel($0).localizedStandardCompare(teamLabel($1)) == .orderedAscending
        }
    }

    private var filteredTeamPaths: [String] {
        guard !searchText.isEmpty else { return teamPaths }
        return teamPaths.filter { path in
            teamLabel(path).localizedStandardContains(searchText) || path.localizedStandardContains(searchText)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !teamPaths.isEmpty {
                Button {
                    isPresented.toggle()
                } label: {
                    HStack(spacing: 8) {
                        Text("Requested team")
                        Spacer()
                        Text(selectionSummary)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(AppTypography.font(.caption))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Color.secondary.opacity(0.1))
                    .clipShape(.rect(cornerRadius: AppCornerRadius.control, style: .continuous))
                }
                .buttonStyle(.plain)
                .popover(isPresented: $isPresented, arrowEdge: .bottom) {
                    teamPopover
                }
            } else if isLoading {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Loading your GitHub teams…")
                }
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    Text("No GitHub teams available")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                    Button("Refresh teams") { Task { await loadTeams(force: true) } }
                        .buttonStyle(.link)
                }
            }

            Text("Matches PRs where one of these teams is requested to review.")
                .font(AppTypography.font(.caption2))
                .foregroundStyle(.tertiary)
        }
        .task { await loadTeams(force: false) }
    }

    private var teamPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Requested teams")
                    .font(AppTypography.font(.headline))
                Spacer()
                if !selection.isEmpty {
                    Button("Clear") { selection.removeAll() }
                        .buttonStyle(.link)
                }
            }

            TextField("Find a team", text: $searchText)
                .textFieldStyle(.roundedBorder)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(filteredTeamPaths, id: \.self) { path in
                        Button {
                            toggle(path)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: selection.contains(path) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selection.contains(path) ? Color.appAction : .secondary)
                                    .frame(width: 18)
                                Text(teamLabel(path))
                                    .lineLimit(1)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                        .help(path)
                    }

                    if filteredTeamPaths.isEmpty {
                        Text("No matching teams")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                    }
                }
            }
            // Keep the popover height stable while the search and selection change.
            .frame(height: 300)

            Text("\(teamPaths.count) teams")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(width: 360)
    }

    private var selectionSummary: String {
        if selection.isEmpty { return "Any team" }
        if selection.count == 1, let path = selection.first { return teamLabel(path) }
        return "\(selection.count) teams"
    }

    private func teamLabel(_ path: String) -> String {
        TeamFilterLabel.label(for: path, in: identity?.teams ?? [])
    }

    private func toggle(_ path: String) {
        if selection.contains(path) {
            selection.remove(path)
        } else {
            selection.insert(path)
        }
    }

    @MainActor
    private func loadTeams(force: Bool) async {
        guard !isLoading else { return }
        isLoading = true
        identity = force ? await GitHubIdentityStore.refresh() : await GitHubIdentityStore.currentOrRefresh()
        isLoading = false
    }
}

// MARK: - Flow Layout

/// Simple flow layout that wraps content horizontally
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let result = computeLayout(proposal: proposal, subviews: subviews)
        return result.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        // Placement must use the width SwiftUI actually assigned. Reusing an unspecified
        // measurement proposal here can produce different wrapping between measurement and
        // placement, which makes parent layouts repeatedly invalidate one another.
        let layout = computeLayout(
            proposal: ProposedViewSize(width: bounds.width, height: proposal.height),
            subviews: subviews
        )

        for (index, subview) in subviews.enumerated() {
            if index < layout.positions.count {
                let position = layout.positions[index]
                subview.place(
                    at: CGPoint(
                        x: bounds.minX + position.x,
                        y: bounds.minY + position.y
                    ),
                    proposal: .unspecified
                )
            }
        }
    }

    private func computeLayout(proposal: ProposedViewSize, subviews: Subviews) -> (size: CGSize, positions: [CGPoint]) {
        let measuredSizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let naturalWidth = measuredSizes.enumerated().reduce(CGFloat.zero) { partial, item in
            partial + item.element.width + (item.offset == 0 ? 0 : spacing)
        }
        let proposedWidth = proposal.width.flatMap { width in
            width.isFinite && width > 0 ? width : nil
        }
        let maxWidth = proposedWidth ?? naturalWidth
        var positions: [CGPoint] = []
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        var contentWidth: CGFloat = 0

        for size in measuredSizes {

            // Check if we need to wrap to next line
            if currentX + size.width > maxWidth && currentX > 0 {
                currentX = 0
                currentY += lineHeight + spacing
                totalHeight = currentY
                lineHeight = 0
            }

            positions.append(CGPoint(x: currentX, y: currentY))
            contentWidth = max(contentWidth, currentX + size.width)
            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
            totalHeight = max(totalHeight, currentY + lineHeight)
        }

        return (CGSize(width: proposedWidth ?? contentWidth, height: totalHeight), positions)
    }
}

import SwiftUI

/// The actions one finding offers right now, each with what it does. An action missing from
/// the set is not offered, so a surface never draws a button that would do nothing.
struct FindingActionSet {
    private var handlers: [FindingAction: () -> Void] = [:]
    /// The finding already has a verdict, so Investigate runs again
    var hasInvestigation = false

    init(hasInvestigation: Bool = false) {
        self.hasInvestigation = hasInvestigation
    }

    subscript(action: FindingAction) -> (() -> Void)? {
        get { handlers[action] }
        set { handlers[action] = newValue }
    }

    func offers(_ action: FindingAction) -> Bool { handlers[action] != nil }

    @MainActor
    func perform(_ action: FindingAction) { handlers[action]?() }

    /// The offered actions among `actions`, in their order, split where the group changes
    func groups(of actions: [FindingAction]) -> [[FindingAction]] {
        actions.filter(offers).reduce(into: [[FindingAction]]()) { groups, action in
            if let last = groups.last?.last, last.group == action.group {
                groups[groups.count - 1].append(action)
            } else {
                groups.append([action])
            }
        }
    }

    /// Investigate's title, which says when it runs again
    func title(for action: FindingAction) -> String {
        action == .investigate && hasInvestigation ? "Investigate Again" : action.title
    }
}

/// A labelled bordered button for one action, with its key cap where the keys apply
struct FindingActionButton: View {
    let action: FindingAction
    var title: String?
    var showsKey = false
    var showsTitle = true
    var isEmphasized = false
    let perform: () -> Void

    var body: some View {
        Button(action: perform) {
            HStack(spacing: 6) {
                if showsKey {
                    FindingKeyCap(key: action.key)
                }
                if showsTitle {
                    Label(title ?? action.title, systemImage: action.systemImage)
                } else {
                    Image(systemName: action.systemImage)
                }
            }
            .foregroundStyle(action.isDestructive ? Color.appError : (isEmphasized ? Color.appAction : .primary))
            .fixedSize()
        }
        .buttonStyle(.bordered)
        .fixedSize()
        .tint(isEmphasized ? Color.appAction : nil)
        .accessibilityLabel(title ?? action.title)
        .help(showsKey ? action.helpWithKey : action.help)
        .accessibilityIdentifier("finding-action-\(action.rawValue)")
    }
}

/// A key as printed on the keyboard, so the keys are learnt by looking
struct FindingKeyCap: View {
    let key: String

    var body: some View {
        Text(key)
            .font(AppTypography.font(.caption2).weight(.semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: AppCornerRadius.control)
                .stroke(Color.secondary.opacity(0.5), lineWidth: AppStroke.hairline))
            .accessibilityHidden(true)
    }
}

/// An icon that shows its title while the pointer is over it. Small enough for a finding's title
/// line, so the line keeps its height. The title floats above the icon instead of widening it:
/// inserted beside it, it took width from the finding's title, which then wrapped and moved the
/// rows below.
struct FindingActionIcon: View {
    let action: FindingAction
    var title: String?
    let perform: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: perform) {
            Image(systemName: action.systemImage)
                .frame(width: 14, height: 14)
                .font(AppTypography.font(.caption).weight(.medium))
                .foregroundStyle(action.isDestructive ? Color.appError : (isHovered ? .primary : .secondary))
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
                .background(isHovered ? Color.appQuietHoverFill : .clear, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        // Trailing-aligned, so near the window's edge the label grows to the left
        .overlay(alignment: .topTrailing) {
            if isHovered {
                Text(title ?? action.title)
                    .font(AppTypography.font(.caption).weight(.medium))
                    .foregroundStyle(action.isDestructive ? Color.appError : .primary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.appControlBackground, in: .capsule)
                    .overlay(Capsule().stroke(Color.secondary.opacity(0.3), lineWidth: AppStroke.hairline))
                    .alignmentGuide(.top) { $0[.bottom] + 2 }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                    .accessibilityHidden(true)
            }
        }
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) { isHovered = hovering }
        }
        .accessibilityLabel(title ?? action.title)
        .help(action.helpWithKey)
        .accessibilityIdentifier("finding-action-\(action.rawValue)")
    }
}

/// A thin line between groups of actions
private struct FindingActionDivider: View {
    var height: CGFloat = 14

    var body: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.3))
            .frame(width: AppStroke.hairline, height: height)
            .accessibilityHidden(true)
    }
}

/// Card strip: the finding's actions as icons on its title line, grouped
struct FindingActionStrip: View {
    let set: FindingActionSet
    var actions: [FindingAction] = [.investigate, .ask, .edit, .delete]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(set.groups(of: actions).enumerated()), id: \.offset) { index, group in
                if index > 0 { FindingActionDivider().padding(.horizontal, 3) }
                ForEach(group) { action in
                    FindingActionIcon(action: action, title: set.title(for: action)) { set.perform(action) }
                }
            }
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("finding-action-strip")
    }
}

/// Agent menu: Investigate, Resume reviewer and Ask in one menu that says what each costs
struct FindingAgentMenu: View {
    let set: FindingActionSet

    var body: some View {
        let agents = FindingActionsLayout.agentActions.filter(set.offers)
        if !agents.isEmpty {
            Menu {
                ForEach(agents) { action in
                    Button {
                        set.perform(action)
                    } label: {
                        Label(menuTitle(for: action), systemImage: action.systemImage)
                    }
                    .help(action.help)
                }
            } label: {
                Label("Agent", systemImage: "brain")
                    .font(AppTypography.font(.caption).weight(.medium))
            }
            .menuStyle(.button)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
            .help("Ask an agent about this finding: Investigate (I), Resume reviewer (R) or Ask (A)")
            .accessibilityIdentifier("finding-agent-menu")
        }
    }

    private func menuTitle(for action: FindingAction) -> String {
        let title = set.title(for: action)
        return action.costNote.map { "\(title) · \($0)" } ?? title
    }
}

/// Agent menu with Edit and Delete beside it, for a finding's title line
struct FindingAgentMenuStrip: View {
    let set: FindingActionSet

    var body: some View {
        HStack(spacing: 2) {
            FindingAgentMenu(set: set)
            let changes = set.groups(of: [.edit, .delete]).flatMap { $0 }
            if !changes.isEmpty {
                if FindingActionsLayout.agentActions.contains(where: set.offers) {
                    FindingActionDivider().padding(.horizontal, 3)
                }
                ForEach(changes) { action in
                    FindingActionIcon(action: action) { set.perform(action) }
                }
            }
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
    }
}

/// One bar: every action as a labelled button, grouped. Narrow, the titles go and the icons stay.
struct FindingActionBar: View {
    let set: FindingActionSet
    var actions: [FindingAction] = [.investigate, .ask, .edit, .delete, .openInDiff]
    var showsKeys = false
    /// Set by a host that already chooses between widths. Nil lets the bar choose, which costs a
    /// second measurement of every button on each layout pass, so a host's own `ViewThatFits`
    /// must pass it rather than nest a second one.
    var showsTitles: Bool?

    var body: some View {
        Group {
            if let showsTitles {
                row(showsTitles: showsTitles)
            } else {
                ViewThatFits(in: .horizontal) {
                    row(showsTitles: true)
                    row(showsTitles: false)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("finding-action-bar")
    }

    private func row(showsTitles: Bool) -> some View {
        HStack(spacing: 6) {
            ForEach(Array(set.groups(of: actions).enumerated()), id: \.offset) { index, group in
                if index > 0 { FindingActionDivider(height: 18).padding(.horizontal, 2) }
                ForEach(group) { action in
                    FindingActionButton(action: action, title: set.title(for: action), showsKey: showsKeys,
                                        showsTitle: showsTitles) { set.perform(action) }
                }
            }
        }
        .controlSize(.small)
        .fixedSize()
    }
}

/// The keys a deck answers to that are not on its bar, as one quiet line
struct FindingKeyHint: View {
    let set: FindingActionSet
    let actions: [FindingAction]

    var body: some View {
        let offered = actions.filter(set.offers)
        if !offered.isEmpty {
            Text(offered.map { "\($0.key) \(set.title(for: $0))" }.joined(separator: " · "))
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .accessibilityHidden(true)
        }
    }
}

import SwiftUI

/// A state a filter chip can stand for. One conformance per enum that names PR states, so the
/// same word is always the same chip in the same colour, wherever the app filters by it.
protocol StateChipOption: Hashable {
    var chipLabel: String { get }
    var chipTone: AppStatusTone { get }
}

/// Multi-select state filter: one chip per state, plus "All" for no filter at all.
///
/// Chips, not a menu: the choice is multi-select over a few fixed values. A menu has to hide the
/// chosen states behind a click and then show them again as removable chips underneath, which is
/// two controls for one filter.
struct StateChips<Option: StateChipOption>: View {
    let options: [Option]
    @Binding var selection: Set<Option>
    var allLabel = "All"
    var allHelp = "Show pull requests in any state"
    /// How many items each state holds, shown after its word. Counts are taken before the state
    /// filter is applied, as the activity chips do, so a number never changes because of a click
    /// on the chip beside it. Omit it where nothing is fetched yet.
    var count: ((Option) -> Int)?
    /// Names each chip for automation, as "<prefix>-state-<label>". Without it the chips inherit
    /// whatever identifier an ancestor carries.
    var accessibilityPrefix: String?

    var body: some View {
        FlowLayout(spacing: 6) {
            AppFilterToggleChip(label: allLabel, tone: .action, isSelected: selection.isEmpty) {
                selection.removeAll()
            }
            .help(allHelp)
            .accessibilityIdentifier(identifier(for: allLabel))

            ForEach(options, id: \.self) { option in
                let isSelected = selection.contains(option)
                AppFilterToggleChip(label: chipLabel(for: option), tone: option.chipTone, isSelected: isSelected) {
                    if isSelected { selection.remove(option) } else { selection.insert(option) }
                }
                .help(isSelected ? "Click to stop filtering by \(option.chipLabel)" : "Show only \(option.chipLabel)")
                .accessibilityIdentifier(identifier(for: option.chipLabel))
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// The state's word, with its count when the caller provides one
    private func chipLabel(for option: Option) -> String {
        guard let count else { return option.chipLabel }
        return "\(option.chipLabel) (\(count(option)))"
    }

    private func identifier(for label: String) -> String {
        guard let accessibilityPrefix else { return "" }
        return "\(accessibilityPrefix)-state-\(label)"
    }
}

extension SavedGitHubQuery.QueryState: StateChipOption {
    var chipLabel: String { rawValue }

    var chipTone: AppStatusTone {
        switch self {
        case .open: .action
        case .merged: .success
        case .closed, .all: .neutral
        }
    }

    /// Listed in the order a PR passes through them, and without `all`, which the "All" chip is
    static var chipOptions: [Self] { [.open, .merged, .closed] }
}

extension PRFate.State: StateChipOption {
    var chipLabel: String { label }

    var chipTone: AppStatusTone {
        switch self {
        case .open: .action
        case .merged: .success
        case .closed: .neutral
        }
    }

    static var chipOptions: [Self] { [.open, .merged, .closed] }
}

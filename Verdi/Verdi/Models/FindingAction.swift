import Foundation

/// Everything a reader can do to one finding, with the one title, symbol and key each action has
/// wherever it is drawn: the triage deck, the findings list, the diff window and the menus.
/// A surface picks which actions to show and how; it never picks its own symbol.
enum FindingAction: String, CaseIterable, Identifiable, Sendable {
    case keep
    case skip
    case investigate
    case resumeReviewer
    case ask
    case edit
    case delete
    case openInDiff
    case previous
    case next

    var id: String { rawValue }

    /// Actions in the same group sit together and are separated from the next group
    enum Group: Sendable {
        /// Triage decisions: keep or skip the finding for posting
        case decide
        /// Work an agent does, which costs money
        case agent
        /// Changes to the finding itself
        case change
        /// Moving somewhere else
        case goTo
    }

    var title: String {
        switch self {
        case .keep: "Keep"
        case .skip: "Skip"
        case .investigate: "Investigate"
        case .resumeReviewer: "Resume Reviewer"
        case .ask: "Ask"
        case .edit: "Edit"
        case .delete: "Delete"
        case .openInDiff: "Open in Diff"
        case .previous: "Previous"
        case .next: "Next"
        }
    }

    var systemImage: String {
        switch self {
        case .keep: "checkmark"
        case .skip: "xmark"
        case .investigate: "magnifyingglass"
        case .resumeReviewer: "arrow.uturn.backward"
        // Not the speech pair: that one marks GitHub threads
        case .ask: "questionmark.bubble"
        case .edit: "pencil"
        case .delete: "trash"
        // Not a magnifier: that one means Investigate
        case .openInDiff: "arrow.turn.down.right"
        case .previous: "chevron.left"
        case .next: "chevron.right"
        }
    }

    /// The key the findings list and the deck answer to, as printed on a key cap
    var key: String {
        switch self {
        case .keep: "Space"
        case .skip: "X"
        case .investigate: "I"
        case .resumeReviewer: "R"
        case .ask: "A"
        case .edit: "E"
        case .delete: "⌫"
        case .openInDiff: "↩"
        case .previous: "←"
        case .next: "→"
        }
    }

    var group: Group {
        switch self {
        case .keep, .skip: .decide
        case .investigate, .resumeReviewer, .ask: .agent
        case .edit, .delete: .change
        case .openInDiff, .previous, .next: .goTo
        }
    }

    /// Delete is red on every surface; nothing else is
    var isDestructive: Bool { self == .delete }

    /// What the action does and roughly what it costs, for tooltips and menus
    var help: String {
        switch self {
        case .keep: "Select this finding for posting and move to the next one"
        case .skip: "Leave this finding out of the post and move to the next one"
        case .investigate:
            "Fresh agent with the saved review context and the checkout. Typically well under a dollar."
        case .resumeReviewer:
            "Continues the original reviewer's session. It remembers what it read, "
                + "but the whole review transcript is re-sent first, so it costs more."
        case .ask: "Ask the reviewing agent about this finding. Each question resumes the same session."
        case .edit: "Edit the comment before posting"
        case .delete: "Delete this finding"
        case .openInDiff: "Show the finding at its line in the diff"
        case .previous: "Previous finding"
        case .next: "Next finding"
        }
    }

    /// The short cost note an agent menu shows beside the title
    var costNote: String? {
        switch self {
        case .investigate: "cheaper"
        case .resumeReviewer: "full context, costs more"
        case .ask: "chat"
        default: nil
        }
    }

    /// The tooltip: what it does, then its key
    var helpWithKey: String { "\(help) (\(key))" }
}

/// How the actions on a finding are arranged. Settings → Layout; classic stays the default.
enum FindingActionsLayout: String, CaseIterable, Identifiable {
    /// The arrangement each surface had before the catalog: deck key buttons, list icons, diff buttons
    case classic
    /// One labelled bar under the finding on every surface; the deck's bar adds the decisions
    case bar
    /// One icon strip on the finding's title line; the deck's bar holds only decisions and movement
    case strip
    /// Investigate, Resume reviewer and Ask fold into one Agent menu; Edit and Delete stay as icons
    case agentMenu

    var id: String { rawValue }

    /// The agent actions an Agent menu or a strip offers, in order
    static let agentActions: [FindingAction] = [.investigate, .resumeReviewer, .ask]
}

import Foundation

/// Layout choices from Settings → Layout. Every new layout sits beside the classic one,
/// and the classic one stays the default, so a choice is never final.
enum LayoutOptions {
    static let windowKey = "layout.window"
    static let reviewScreenKey = "layout.reviewScreen"
    static let findingsKey = "layout.findings"
    static let diffToolbarKey = "layout.diffToolbar"
    static let commandPaletteKey = "layout.commandPalette"
    static let findingActionsKey = "layout.findingActions"
    static let reviewHeaderKey = "layout.reviewHeader"
}

/// How the main window splits into columns
enum WindowLayout: String, CaseIterable, Identifiable {
    /// Sidebar, list and detail
    case threeColumns
    /// List and detail; the sidebar's destinations move into a menu over the list
    case twoColumns

    var id: String { rawValue }
}

/// How a saved review lists its findings
enum ReviewScreenLayout: String, CaseIterable, Identifiable {
    case classic
    /// One line per finding until it is focused; filters fold into a segmented control and a menu
    case tidy

    var id: String { rawValue }
}

/// How findings are worked through on the review screen
enum FindingsPresentation: String, CaseIterable, Identifiable {
    case list
    /// One finding at a time, decided from the keyboard
    case deck

    var id: String { rawValue }
}

/// How the diff window's toolbar and inline cards are drawn
enum DiffToolbarLayout: String, CaseIterable, Identifiable {
    case classic
    /// One View menu instead of two segmented controls, and inline findings with their actions on one line
    case compact

    var id: String { rawValue }
}

/// How the review header arranges its actions: going somewhere, handing off, and spending money
enum ReviewHeaderLayout: String, CaseIterable, Identifiable {
    /// Icon buttons for Open PR, Continue in Terminal, Review changes and Re-review, then Open Diff
    case classic
    /// The same buttons in three groups, with the two that cost money labelled
    case grouped
    /// Terminal, one Review again button and Open Diff; the PR number opens GitHub
    case merged
    /// One Actions menu beside Open Diff; the PR number opens GitHub
    case menu

    var id: String { rawValue }

    /// Every layout but the classic one makes the PR number the link to GitHub
    var linksPRNumber: Bool { self != .classic }
}

/// What a click on Review again runs
enum ReviewAgainChoice: Equatable {
    /// Only the commits since the review; costs nothing when there are none
    case changes
    /// A full review, when there is no reviewed commit or context to start from
    case full

    static func forClick(canReviewChanges: Bool) -> ReviewAgainChoice {
        canReviewChanges ? .changes : .full
    }
}

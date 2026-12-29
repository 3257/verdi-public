import SwiftUI

/// Starts a batch review of the pull requests on the clipboard, in the key main window
/// A class so the focused value keeps one identity: a struct holding a closure is new on every
/// render, and SwiftUI cannot compare closures, so it re-published the value on every update.
@MainActor
final class ReviewClipboardAction {
    private(set) var open: @MainActor () -> Void = {}

    /// The same instance with this render's closure, so the action never runs on a stale view
    func updating(_ open: @escaping @MainActor () -> Void) -> Self {
        self.open = open
        return self
    }
}

private struct ReviewClipboardKey: FocusedValueKey {
    typealias Value = ReviewClipboardAction
}

extension FocusedValues {
    var reviewClipboardPRs: ReviewClipboardAction? {
        get { self[ReviewClipboardKey.self] }
        set { self[ReviewClipboardKey.self] = newValue }
    }
}

/// File → Review PRs from Clipboard… (⇧⌘V). Available whether or not Quick Actions is on.
struct ClipboardReviewCommands: Commands {
    @FocusedValue(\.reviewClipboardPRs) private var reviewClipboard

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Review PRs from Clipboard…") { reviewClipboard?.open() }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(reviewClipboard == nil)
        }
    }
}

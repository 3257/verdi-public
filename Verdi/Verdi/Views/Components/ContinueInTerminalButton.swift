import SwiftUI

/// Opens the review's checkout in a terminal with an AI CLI. A click continues a copy of the
/// default reviewer session; a right-click offers each saved session and a new session per CLI.
///
/// Like `ReviewActionButton`, it is an `ExpandableIconButton` with a context menu, not a `Menu`,
/// so it keeps the look of the buttons beside it.
struct ContinueInTerminalButton: View {
    let review: ReviewedPR
    let pack: ReviewContextPack?
    let store: ReviewedPRStore
    var center = ReviewTerminalCenter.shared

    var body: some View {
        let options = center.options(for: pack)
        let unavailable = center.unavailableReason(for: review, pack: pack)
        if center.isPreparing(review) {
            ProgressView()
                .controlSize(.small)
                .help("Checking out the reviewed commit…")
                .accessibilityLabel("Preparing the terminal session")
        } else {
            ExpandableIconButton("Continue in Terminal", systemImage: "terminal",
                                 accessibilityIdentifier: "continue-in-terminal") {
                if let first = options.first { center.start(first, review: review, store: store) }
            }
            .disabled(unavailable != nil || options.isEmpty)
            .help(unavailable ?? helpText(for: options.first))
            .contextMenu {
                if unavailable == nil {
                    ForEach(options) { option in
                        Button(option.title) { center.start(option, review: review, store: store) }
                    }
                }
            }
            .task { center.refreshAvailableProviders() }
        }
    }

    private func helpText(for option: ReviewTerminalOption?) -> String {
        guard let option else { return "" }
        let what = option.sessionId == nil
            ? "Starts a new \(option.providerType.displayName) session from the review results"
            : "Continues a copy of the \(option.agentLabel ?? "reviewer") session in \(option.providerType.displayName)"
        return "\(what), in the reviewed commit's worktree. Right-click for other sessions."
    }
}

/// Outcome of the latest terminal hand-off for a review: a fallback notice or an error
struct ContinueInTerminalMessage: View {
    let review: ReviewedPR
    var center = ReviewTerminalCenter.shared

    var body: some View {
        if let message = center.messages[review.id] {
            AppMessageBanner(message: message.text, tone: message.isError ? .destructive : .warning,
                             actionTitle: "Dismiss") {
                center.messages[review.id] = nil
            }
        }
    }
}

/// The same choices as `ContinueInTerminalButton`, for a review row's context menu
struct ContinueInTerminalMenuItems: View {
    let review: ReviewedPR
    let store: ReviewedPRStore
    var center = ReviewTerminalCenter.shared

    var body: some View {
        let pack = store.contextPack(for: review)
        let options = center.options(for: pack)
        if center.unavailableReason(for: review, pack: pack) == nil, !options.isEmpty, !center.isPreparing(review) {
            Menu {
                ForEach(options) { option in
                    Button(option.title) { center.start(option, review: review, store: store) }
                }
            } label: {
                Label("Continue in Terminal", systemImage: "terminal")
            }
        }
    }
}

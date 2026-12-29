import AppKit
import SwiftUI

/// One button for both ways of reviewing again. A click reviews only the commits since this
/// review, which costs nothing when there are none; a right-click offers a full re-review and
/// the presets. Without a reviewed commit and context, a click runs the full review.
struct ReviewAgainButton: View {
    let canReviewChanges: Bool
    var repoPath: String?
    let startChanges: (ReviewRequest) -> Void
    let startFull: (ReviewRequest) -> Void

    var body: some View {
        let choice = ReviewAgainChoice.forClick(canReviewChanges: canReviewChanges)
        Button {
            switch choice {
            case .changes: startChanges(.default)
            case .full: startFull(.default)
            }
        } label: {
            Label("Review again", systemImage: "arrow.clockwise")
        }
        .buttonStyle(.bordered)
        .contextMenu {
            if canReviewChanges {
                Button("Review Changes", systemImage: ReviewActionSymbols.changes) { startChanges(.default) }
            }
            Button("Full Re-review", systemImage: ReviewActionSymbols.fullReview) { startFull(.default) }
            Section("Full re-review with preset") {
                ReviewPresetChoices(repoPath: repoPath, start: startFull)
            }
        }
        .help(choice == .changes
              ? "Reviews only the commits since this review; nothing to review costs nothing. "
                + "Right-click for a full re-review."
              : "\(ReviewPresetChoice.help("Re-review", repoPath: repoPath)) Right-click to pick another preset.")
        .accessibilityIdentifier("review-again")
    }
}

/// Every header action in one menu: Open PR, the terminal sessions and both reviews
struct ReviewActionsMenu: View {
    let review: ReviewedPR
    let pack: ReviewContextPack?
    let store: ReviewedPRStore
    let canReview: Bool
    let canReviewChanges: Bool
    let startChanges: (ReviewRequest) -> Void
    let startFull: (ReviewRequest) -> Void
    var terminal = ReviewTerminalCenter.shared

    var body: some View {
        Menu {
            Button("Open PR on GitHub", systemImage: "safari") { NSWorkspace.shared.open(review.prURL) }
            if canReview {
                let options = terminal.options(for: pack)
                if terminal.unavailableReason(for: review, pack: pack) == nil, !options.isEmpty {
                    Section("Continue in Terminal") {
                        ForEach(options) { option in
                            Button(option.title, systemImage: "terminal") {
                                terminal.start(option, review: review, store: store)
                            }
                        }
                    }
                }
                Section("Review again (costs money)") {
                    if canReviewChanges {
                        Button("Review Changes", systemImage: ReviewActionSymbols.changes) {
                            startChanges(.default)
                        }
                    }
                    Button("Full Re-review", systemImage: ReviewActionSymbols.fullReview) { startFull(.default) }
                    Menu("Full Re-review with Preset") {
                        ReviewPresetChoices(repoPath: review.repoPath, start: startFull)
                    }
                }
            }
        } label: {
            Label("Actions", systemImage: "ellipsis.circle")
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .fixedSize()
        .help("Open the PR on GitHub, continue in Terminal, or review again")
        .accessibilityIdentifier("review-actions-menu")
        .task { terminal.refreshAvailableProviders() }
    }
}

/// The review's PR number; in the newer header layouts it is the link to GitHub
struct ReviewPRNumberLink: View {
    let review: ReviewedPR
    let isLink: Bool

    var body: some View {
        if isLink {
            Button {
                NSWorkspace.shared.open(review.prURL)
            } label: {
                PRNumberLabel(review.prNumber)
                    .foregroundStyle(Color.appLink)
            }
            .buttonStyle(.plain)
            .help("Open the PR on GitHub")
            .accessibilityIdentifier("review-pr-number-link")
        } else {
            PRNumberLabel(review.prNumber)
        }
    }
}

/// A thin line between groups of header buttons
struct ReviewHeaderDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.3))
            .frame(width: AppStroke.hairline, height: 20)
            .padding(.horizontal, 2)
            .accessibilityHidden(true)
    }
}

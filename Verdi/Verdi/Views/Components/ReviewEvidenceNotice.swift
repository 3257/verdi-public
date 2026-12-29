import SwiftUI

/// Under the review header: a warning when the reviewer loaded instruction files that the PR
/// changes, then quiet lines that say what the agents were given beyond the code: the PR
/// description with its media, and the stacked PRs. Nothing is drawn for a review with none of these.
/// The lines are bounded, never `fixedSize`: AppKit measures the column at zero width, where a
/// line that grows to fit its text made the column taller than the window and hid the post bar.
struct ReviewEvidenceNotice: View {
    let pack: ReviewContextPack?

    var body: some View {
        if let warning = pack?.instructionWarningNotice {
            AppMessageBanner(message: warning, tone: .warning)
                // The banner wraps, so a floor on the width bounds its height at the zero-width measurement
                .frame(minWidth: 320, alignment: .leading)
                .accessibilityIdentifier("review-instruction-warning")
        }
        if let evidence = pack?.descriptionEvidence {
            Label(evidence.notice, systemImage: "photo.on.rectangle")
                .font(.appMetadata)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .accessibilityIdentifier("review-evidence-notice")
        }
        if let stacked = pack?.stackedPRs, !stacked.isEmpty {
            Label(stacked.stackNotice, systemImage: "square.stack.3d.up")
                .font(.appMetadata)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .accessibilityIdentifier("review-stack-notice")
        }
    }
}

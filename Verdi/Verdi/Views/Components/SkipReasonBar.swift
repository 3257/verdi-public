import SwiftUI

/// Why findings were left unposted. Each choice is recorded as a rejection with this reason, so
/// the review's ledger counts it and review memory learns what the team does not want raised.
enum SkipReason: String, CaseIterable, Identifiable, Sendable {
    case wrong
    case preExisting
    case outOfScope
    case lowValue
    case alreadyRaised
    case needsTicketContext

    var id: String { rawValue }

    var title: String {
        switch self {
        case .wrong: "Wrong"
        case .preExisting: "Pre-existing"
        case .outOfScope: "Out of scope"
        case .lowValue: "Low value"
        case .alreadyRaised: "Already raised"
        case .needsTicketContext: "Needs ticket context"
        }
    }

    /// The rejection reason as review memory and Insights show it
    var reason: String { "Skipped: \(title.lowercased())" }

    /// Records the reason for every finding that is still unposted; returns how many were recorded
    @MainActor
    @discardableResult
    func record(_ findings: [PRRecommendation], target: RejectionTarget,
                feedbackStore: FeedbackStore = .shared) -> Int {
        let unposted = findings.filter { !$0.isApplied }
        for finding in unposted {
            FindingDeletionHandler.recordRejection(finding, reason: reason, target: target,
                                                   feedbackStore: feedbackStore)
        }
        return unposted.count
    }
}

/// Offered after a post that left findings behind: one tap gives them all a reason. The findings
/// stay in the list, so any of them can still be posted later.
struct SkipReasonBar: View {
    let count: Int
    let onChoose: (SkipReason) -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(count == 1 ? "1 finding was not posted. Why?" : "\(count) findings were not posted. Why?")
                    .font(AppTypography.font(.caption).bold())
                Spacer(minLength: 8)
                Button("Not now", action: onDismiss)
                    .buttonStyle(.borderless)
                    .font(AppTypography.font(.caption))
                    .accessibilityIdentifier("skip-reason-dismiss")
            }
            FlowLayout(spacing: 6) {
                ForEach(SkipReason.allCases) { reason in
                    Button(reason.title) { onChoose(reason) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier("skip-reason-\(reason.rawValue)")
                }
            }
        }
        .padding(8)
        .background(Color.appControlBackground, in: .rect(cornerRadius: AppCornerRadius.card, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("skip-reason-bar")
    }
}

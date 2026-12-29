import SwiftUI

/// Tells a finished review from an approved one: only an approval shows the green seal
struct ReviewStateIcon: View {
    let review: ReviewedPR

    var body: some View {
        Image(systemName: review.icon)
            .foregroundStyle(review.hasApproval ? Color.appSuccess : Color.secondary)
            .help(Self.label(for: review))
            .accessibilityLabel(Self.label(for: review))
    }

    static func label(for review: ReviewedPR) -> String {
        review.hasApproval ? "Approved" : "Reviewed, not approved"
    }
}

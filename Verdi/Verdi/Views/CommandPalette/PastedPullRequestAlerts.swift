import SwiftUI

/// The questions a PR pasted into ⌘K can raise: open its review or review it again, and why a
/// review could not start
struct PastedPullRequestAlerts: ViewModifier {
    @Binding var review: ReviewedPR?
    @Binding var error: String?
    let onOpen: (ReviewedPR) -> Void
    let onReviewAgain: (ReviewedPR) -> Void

    func body(content: Content) -> some View {
        content
            .alert(
                review.map { "\($0.repoPath)#\($0.prNumber) already has a review" } ?? "",
                isPresented: Binding(get: { review != nil }, set: { if !$0 { review = nil } }),
                presenting: review
            ) { review in
                Button("Open Review") { onOpen(review) }
                    .keyboardShortcut(.defaultAction)
                Button("Review Again") { onReviewAgain(review) }
                Button("Cancel", role: .cancel) {}
            } message: { review in
                let reviewed = review.reviewedAt.formatted(.relative(presentation: .named))
                Text("Reviewed \(reviewed). Review Again runs a new full review.")
            }
            .alert(
                "The review could not start",
                isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } }),
                presenting: error
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { message in
                Text(message)
            }
    }
}

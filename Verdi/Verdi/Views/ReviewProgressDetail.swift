import SwiftUI

/// A running review's progress, in the detail column or a sheet. Its own view so that only it
/// reads the store's in-progress reviews: read in `ContentView` or a list, every tool call or log
/// line of the review redrew the whole window, sidebar and list included.
struct ReviewProgressDetail: View {
    let prNumber: String
    let repoPath: String
    let store: ReviewedPRStore
    var isSheet = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let progress = store.getReviewInProgress(prNumber: prNumber, repoPath: repoPath) {
            ReviewProgressSheet(progress: progress, store: store, isSheet: isSheet)
                .id("\(repoPath)#\(prNumber)")
        } else {
            VStack {
                AppEmptyState(
                    title: "Review finished",
                    systemImage: "checkmark.circle",
                    message: "This review is no longer running. Open it from Reviewed PRs."
                )
                if isSheet {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .buttonStyle(.bordered)
                        .padding()
                }
            }
        }
    }
}

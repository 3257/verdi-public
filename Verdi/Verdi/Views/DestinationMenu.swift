import SwiftUI

/// The two-column layout's way to every place the sidebar lists. Its own view so that the counts
/// it shows, which change with every progress event of a running review, redraw only the menu.
struct DestinationMenu: View {
    @Binding var selection: SidebarSelection?
    let savedQueries: [SavedQuery]
    let store: ReviewedPRStore
    let watcher: PRWatcher
    let batch: BatchReviewQueue
    let onNewQuery: () -> Void

    var body: some View {
        TabBarView(
            selection: $selection,
            savedQueries: savedQueries,
            reviewedPRCount: store.reviewedPRs.count,
            inProgressCount: SidebarCounts.inProgress(store: store, watcher: watcher, batch: batch),
            activityCount: SidebarCounts.newActivity(watcher: watcher),
            onNewQuery: onNewQuery
        )
        .menuStyle(.button)
        .fixedSize()
        .font(AppTypography.font(.headline))
        .help("Saved queries, reviewed PRs, reviews in progress and activity")
        .accessibilityIdentifier("destination-menu")
    }
}

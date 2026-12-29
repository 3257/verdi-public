import SwiftUI
import AppKit

// MARK: - Sidebar Selection

/// What the sidebar can select: saved queries, reviews, the in-progress list, the watcher journal
enum SidebarSelection: Hashable {
    case savedQuery(SavedQuery)
    case reviewedPRs              // Shows list of reviewed PRs in middle panel
    case reviewedPR(ReviewedPR)   // Shows specific PR review in detail panel
    case reviewsInProgress        // Running reviews and the watcher's queue
    case watcherActivity          // The watcher's journal, by day

    /// A saved query is selected by its id. Every edit replaces the stored value (an update
    /// stamps `updatedAt`), so comparing whole values lost the sidebar highlight and let history
    /// entries carry old filters. Read the current value from `SavedQueryStore` by id.
    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case let (.savedQuery(left), .savedQuery(right)): left.id == right.id
        case let (.reviewedPR(left), .reviewedPR(right)): left == right
        case (.reviewedPRs, .reviewedPRs), (.reviewsInProgress, .reviewsInProgress),
             (.watcherActivity, .watcherActivity): true
        default: false
        }
    }

    func hash(into hasher: inout Hasher) {
        switch self {
        case .savedQuery(let query): hasher.combine(0); hasher.combine(query.id)
        case .reviewedPRs: hasher.combine(1)
        case .reviewedPR(let review): hasher.combine(2); hasher.combine(review)
        case .reviewsInProgress: hasher.combine(3)
        case .watcherActivity: hasher.combine(4)
        }
    }
}

/// The badge counts the sidebar shows, shared with the destination menu of the two-column layout
@MainActor
enum SidebarCounts {
    /// Active reviews and all waiting reviews
    static func inProgress(store: ReviewedPRStore, watcher: PRWatcher, batch: BatchReviewQueue) -> Int {
        // Every batch row the panel lists, not only the waiting ones: a review that is
        // starting, or that ended before it started, is in the panel and was not in the count.
        let tracked = Set(store.reviewsInProgress.values
            .filter { !$0.isComplete || $0.error != nil }
            .map { "\($0.prNumber)-\($0.repoPath)" })
        return store.reviewActivity.values.filter(\.needsAttention).count
            + watcher.queued.count + BatchProgressRow.rows(queue: batch.queue, tracked: tracked).count
    }

    /// Journal entries since the digest was last marked as seen
    static func newActivity(watcher: PRWatcher) -> Int {
        // Read through observation so a new event still redraws the badge on a cache hit
        let events = watcher.events
        let key = NewActivityCountCache.Key(watcher: ObjectIdentifier(watcher), revision: watcher.eventsRevision,
                                            since: WatcherJournal.lastVisit)
        return NewActivityCountCache.shared.count(for: key) {
            WatcherDigest.build(events: events, since: key.since).count
        }
    }
}

/// The new-activity badge, rebuilt only when the journal or the last visit changes. The sidebar
/// redraws on every progress event of a running review, and each redraw built a digest of up to
/// 300 journal entries.
@MainActor
final class NewActivityCountCache {
    static let shared = NewActivityCountCache()

    struct Key: Equatable {
        let watcher: ObjectIdentifier
        let revision: Int
        let since: Date?
    }

    private var key: Key?
    private var value = 0

    func count(for key: Key, compute: () -> Int) -> Int {
        if key != self.key {
            value = compute()
            self.key = key
        }
        return value
    }
}

/// Left column: saved queries, then reviews
struct AppSidebarView: View {
    @Binding var selection: SidebarSelection?
    @Bindable var configStore: ConfigurationStore
    let savedQueryStore: SavedQueryStore
    let reviewedPRStore: ReviewedPRStore
    let batchReviewQueue: BatchReviewQueue

    @State private var featureFlags = FeatureFlags.shared
    @State private var watcher = PRWatcher.shared

    private var inProgressCount: Int {
        SidebarCounts.inProgress(store: reviewedPRStore, watcher: watcher, batch: batchReviewQueue)
    }

    private var newActivityCount: Int { SidebarCounts.newActivity(watcher: watcher) }

    @State private var showGitHubCreateSheet = false
    @State private var editingGitHubQuery: SavedGitHubQuery?

    /// Queries with reminders enabled (filtered by feature flags)
    private var reminderQueries: [SavedQuery] {
        savedQueryStore.savedQueries.filter { query in
            guard query.reminderEnabled else { return false }
            return isQueryEnabled(query)
        }
    }

    /// Queries without reminders (filtered by feature flags)
    private var regularQueries: [SavedQuery] {
        savedQueryStore.savedQueries.filter { query in
            guard !query.reminderEnabled else { return false }
            return isQueryEnabled(query)
        }
    }

    /// Check if a query's integration is enabled
    private func isQueryEnabled(_ query: SavedQuery) -> Bool {
        switch query {
        case .github: return featureFlags.githubEnabled
        }
    }

    var body: some View {
        List(selection: $selection) {
            // 1. Saved queries with reminders
            if !reminderQueries.isEmpty {
                Section("Reminders") {
                    ForEach(reminderQueries) { query in
                        SavedQueryRow(query: query, showReminderBadge: true)
                            .tag(SidebarSelection.savedQuery(query))
                            .contextMenu {
                                queryContextMenu(for: query)
                            }
                    }
                }
            }

            // 2. Saved Queries section (queries without reminder)
            if !regularQueries.isEmpty {
                Section("Saved Queries") {
                    ForEach(regularQueries) { query in
                        SavedQueryRow(query: query)
                            .tag(SidebarSelection.savedQuery(query))
                            .contextMenu {
                                queryContextMenu(for: query)
                            }
                    }
                    .onDelete { offsets in
                        let idsToDelete = offsets.map { regularQueries[$0].id }
                        for id in idsToDelete {
                            if let query = savedQueryStore.savedQueries.first(where: { $0.id == id }) {
                                savedQueryStore.delete(query)
                            }
                        }
                    }
                }
            }

            // 3. Reviews section (only show if PR Review is enabled and has reviews)
            if featureFlags.showReviewedPRsSection && (!reviewedPRStore.reviewedPRs.isEmpty || inProgressCount > 0 || PRWatchSettings.enabled) {
                Section("Reviews") {
                    Label {
                        HStack {
                            Text("Reviewed PRs")
                            Spacer()
                            Text("\(reviewedPRStore.reviewedPRs.count)")
                                .font(AppTypography.font(.caption))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.2))
                                .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.compact, style: .continuous))
                        }
                    } icon: {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(Color.appSuccess)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("sidebar-reviewed-prs")
                    .tag(SidebarSelection.reviewedPRs)

                    Label {
                        HStack {
                            Text("In progress")
                            Spacer()
                            if inProgressCount > 0 {
                                Text("\(inProgressCount)")
                                    .font(AppTypography.font(.caption))
                                    .foregroundStyle(AppPalette.current.onAction)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Color.appAction)
                                    .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.compact, style: .continuous))
                            }
                        }
                    } icon: {
                        Image(systemName: "hourglass")
                            .foregroundStyle(inProgressCount > 0 ? Color.appWarning : .secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("sidebar-reviews-in-progress")
                    .tag(SidebarSelection.reviewsInProgress)

                    Label {
                        HStack {
                            Text("Activity")
                            Spacer()
                            if newActivityCount > 0 {
                                Text("\(newActivityCount)")
                                    .font(AppTypography.font(.caption))
                                    .foregroundStyle(AppPalette.current.onAction)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Color.appAction)
                                    .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.compact, style: .continuous))
                            }
                        }
                    } icon: {
                        Image(systemName: "clock.arrow.circlepath")
                            .foregroundStyle(newActivityCount > 0 ? Color.appRepository : .secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("sidebar-activity")
                    .tag(SidebarSelection.watcherActivity)
                }
            }

        }
        .listStyle(.sidebar)
        .navigationTitle("Verdi")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if featureFlags.githubEnabled {
                    Button {
                        showGitHubCreateSheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .help("New PR Query")
                    .accessibilityLabel("New PR Query")
                }
            }
        }
        // GitHub create sheet
        .sheet(isPresented: $showGitHubCreateSheet) {
            GitHubQueryEditorSheet(mode: .create, onSave: { query in
                savedQueryStore.add(query)
            }, configStore: configStore)
        }
        // GitHub edit sheet
        .sheet(item: $editingGitHubQuery) { query in
            GitHubQueryEditorSheet(mode: .edit(query), onSave: { updated in
                savedQueryStore.update(updated)
            }, onDelete: { query in
                savedQueryStore.delete(query)
            }, configStore: configStore)
        }
    }

    // MARK: - Context Menu

    @ViewBuilder
    private func queryContextMenu(for query: SavedQuery) -> some View {
        Button {
            if let url = query.buildBrowserURL() {
                NSWorkspace.shared.open(url)
            }
        } label: {
            Label("Open in Browser", systemImage: "safari")
        }

        Divider()

        Button {
            switch query {
            case .github(let gitHubQuery):
                editingGitHubQuery = gitHubQuery
            }
        } label: {
            Label("Edit...", systemImage: "pencil")
        }

        Divider()

        Button(role: .destructive) {
            savedQueryStore.delete(query)
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    // MARK: - Reviewed PR Context Menu

    @ViewBuilder
    private func reviewedPRContextMenu(for review: ReviewedPR) -> some View {
        Button {
            NSWorkspace.shared.open(review.prURL)
        } label: {
            Label("Open PR in Browser", systemImage: "safari")
        }

        Divider()

        Button(role: .destructive) {
            reviewedPRStore.delete(review)
        } label: {
            Label("Delete Review", systemImage: "trash")
        }
    }
}

// MARK: - Saved Query Row

struct SavedQueryRow: View {
    let query: SavedQuery
    var showReminderBadge: Bool = false

    var body: some View {
        HStack {
            Label(query.name, systemImage: query.icon)
                .accessibilityLabel(query.accessibilityLabel)
            Spacer()
            if showReminderBadge, let time = query.reminderTime {
                reminderTimeLabel(for: time, weekday: query.reminderWeekday)
            }
        }
        .accessibilityIdentifier(query.name == "All PRs" ? "sidebar-all-prs" : "sidebar-query-\(query.name)")
    }

    private func reminderTimeLabel(for time: Date, weekday: Int?) -> some View {
        HStack(spacing: 2) {
            if let weekday = weekday {
                Text(weekdayAbbreviation(for: weekday))
                    .font(AppTypography.font(.caption2))
            }
            Text(formatTime(time))
                .font(AppTypography.font(.caption2))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background(Color.secondary.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.compact, style: .continuous))
    }

    private func formatTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    private func weekdayAbbreviation(for weekday: Int) -> String {
        switch weekday {
        case 1: return "Sun"
        case 2: return "Mon"
        case 3: return "Tue"
        case 4: return "Wed"
        case 5: return "Thu"
        case 6: return "Fri"
        case 7: return "Sat"
        default: return ""
        }
    }
}

// MARK: - Reviewed PR Row

struct ReviewedPRRow: View {
    let review: ReviewedPR

    /// Display name for the repo (extracts from path like "owner/repo-name" -> "repo-name")
    private var repoDisplayName: String {
        review.repoPath.components(separatedBy: "/").last ?? review.repoPath
    }

    var body: some View {
        HStack {
            Label(review.shortName, systemImage: review.icon)
            Text(review.prTitle)
                .lineLimit(1)
                .foregroundStyle(.secondary)
            Spacer()
            Text(repoDisplayName)
                .font(AppTypography.font(.caption2))
                .foregroundStyle(.secondary)
        }
    }
}

#Preview {
    @Previewable @State var selection: SidebarSelection?
    @Previewable @State var configStore = ConfigurationStore()
    let savedQueryStore = SavedQueryStore()
    let reviewedPRStore = ReviewedPRStore()

    NavigationSplitView {
        AppSidebarView(
            selection: $selection,
            configStore: configStore,
            savedQueryStore: savedQueryStore,
            reviewedPRStore: reviewedPRStore,
            batchReviewQueue: BatchReviewQueue()
        )
    } detail: {
        if let selection {
            switch selection {
            case .savedQuery(let query):
                Text("Selected query: \(query.name) (\(query.sourceTypeName))")
            case .reviewedPRs:
                Text("Browse reviewed PRs")
            case .reviewedPR(let review):
                Text("Selected review: \(review.displayName)")
            case .reviewsInProgress:
                Text("Reviews in progress")
            case .watcherActivity:
                Text("Watcher activity")
            }
        } else {
            Text("No selection")
        }
    }
    .onAppear {
        configStore.load()
    }
}

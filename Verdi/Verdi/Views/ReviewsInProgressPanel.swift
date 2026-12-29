import AppKit
import SwiftUI

/// What a row in the In progress panel is doing. The same three words the sections use.
enum ReviewProgressState: String, CaseIterable, StateChipOption {
    case running, queued, skipped, failed

    var chipLabel: String {
        switch self {
        case .running: "Running"
        case .queued: "Queued"
        case .skipped: "Skipped"
        case .failed: "Failed"
        }
    }

    var chipTone: AppStatusTone {
        switch self {
        case .running: .progress
        case .queued: .neutral
        case .skipped: .warning
        case .failed: .destructive
        }
    }
}

/// A batch review the In progress panel has to show itself, because no review progress exists
/// for it: it waits, it is still reading the PR, or it ended before a review started. A gate
/// (size, readiness, no new commits) or a Stop ends a batch review with nothing in the store,
/// and the panel used to say "Nothing running" with no reason.
struct BatchProgressRow: Identifiable, Equatable {
    enum Kind: Equatable {
        case waiting
        /// Marked in progress by the queue, but the review has not started tracking yet
        case preparing
        case skipped(String)
        case failed(String)
    }

    let review: QueuedReview
    let kind: Kind

    var id: String { "batch-queued-\(review.id)" }

    var state: ReviewProgressState {
        switch kind {
        case .waiting: .queued
        case .preparing: .running
        case .skipped: .skipped
        case .failed: .failed
        }
    }

    var reason: String? {
        switch kind {
        case .skipped(let reason), .failed(let reason): reason
        case .waiting, .preparing: nil
        }
    }

    var hasEnded: Bool { reason != nil }

    /// `tracked` holds the queue ids of reviews the store already shows as running or failed;
    /// those rows belong to the store, and a completed review belongs to Reviewed PRs.
    static func rows(queue: [QueuedReview], tracked: Set<String>) -> [BatchProgressRow] {
        queue.compactMap { review in
            switch review.status {
            case .pending:
                BatchProgressRow(review: review, kind: .waiting)
            case .inProgress:
                tracked.contains(review.id) ? nil : BatchProgressRow(review: review, kind: .preparing)
            case .skipped(let reason):
                BatchProgressRow(review: review, kind: .skipped(reason))
            case .failed(let reason):
                tracked.contains(review.id) || review.failureShownByStore
                    ? nil : BatchProgressRow(review: review, kind: .failed(reason))
            case .completed:
                nil
            }
        }
    }
}

/// Middle panel for the sidebar's "In progress" item: running reviews, the watcher's queue, failures
struct ReviewsInProgressPanel: View {
    let store: ReviewedPRStore
    let batchReviewQueue: BatchReviewQueue
    /// Opens what a row stands for, with the rows around it so the detail column can step through.
    /// Without it a running review opens a sheet and a queued PR opens GitHub.
    var onOpen: ((DetailRoute, [DetailRoute]) -> Void)?
    /// What the detail column is showing, so the lit row follows it wherever it was opened from
    var openDetail: DetailRoute?
    @State private var watcher = PRWatcher.shared
    @State private var openProgress: ReviewInProgress?
    /// Keep AppKit's list selection local. Updating WindowNavigator synchronously from the
    /// `List(selection:)` setter can re-enter the table while it is applying that selection.
    @State private var selectedRowID: String?
    @State private var searchText = ""
    @State private var repoFilter: String?
    /// Empty means every state
    @State private var stateFilter: Set<ReviewProgressState> = []
    /// The row whose subject is open on the right. Derived from the detail column, so a review
    /// opened from anywhere lights its row here.
    private var selectedRow: String? {
        switch openDetail {
        case .reviewProgress(let prNumber, let repoPath):
            "progress-\(repoPath)#\(prNumber)"
        case .pullRequest(let item):
            if let watcherItem = queuedItems.first(where: { item.repoPath == $0.repoPath && item.id == "#\($0.prNumber)" }) {
                "watcher-queued-\(watcherItem.id)"
            } else {
                batchRows.first { item.repoPath == $0.review.repoPath && item.id == "#\($0.review.prNumber)" }?.id
            }
        default:
            nil
        }
    }

    private func syncSelectionFromRoute() {
        let routeSelection = selectedRow
        if selectedRowID != routeSelection { selectedRowID = routeSelection }
    }

    /// Navigation happens after List has finished applying its native selection update.
    private func openSelectedRow(_ id: String?) {
        guard let id else { return }
        if let progress = activeReviews.first(where: { Self.rowID(of: $0) == id }) {
            open(.reviewProgress(prNumber: progress.prNumber, repoPath: progress.repoPath), fallback: { openProgress = progress })
        } else if let item = queuedItems.first(where: { "watcher-queued-\($0.id)" == id }) {
            open(.pullRequest(item.workItem), fallback: { NSWorkspace.shared.open(item.prURL) })
        } else if let row = batchRows.first(where: { $0.id == id }) {
            open(.pullRequest(Self.workItem(for: row.review)), fallback: { NSWorkspace.shared.open(row.review.prURL) })
        }
    }

    /// Reviews running or just failed and not yet dismissed, newest first
    private var allActive: [ReviewInProgress] {
        store.reviewsInProgress.values
            .filter { !$0.isComplete || $0.error != nil }
            .sorted { $0.startedAt > $1.startedAt }
    }

    private var activeReviews: [ReviewInProgress] {
        allActive.filter {
            passes(ReviewsInProgressPanel.state(of: $0))
                && PRListFilter.matches(search: searchText, repoPath: repoFilter, itemRepoPath: $0.repoPath,
                                        fields: [$0.prNumber, "#\($0.prNumber)", $0.prTitle, $0.author])
        }
    }

    private var runningReviews: [ReviewInProgress] { activeReviews.filter { $0.error == nil } }
    /// Ended with an error and not dismissed yet. Listed apart: under "Running" they contradicted
    /// the "Running (0)" chip.
    private var failedReviews: [ReviewInProgress] { activeReviews.filter { $0.error != nil } }

    private var queuedItems: [QueuedWatchReview] {
        watcher.queued.filter {
            passes(.queued)
                && PRListFilter.matches(search: searchText, repoPath: repoFilter, itemRepoPath: $0.repoPath,
                                        fields: [$0.prNumber, "#\($0.prNumber)", $0.prTitle])
        }
    }

    /// Batch reviews with no progress of their own, before any filter
    private var allBatchRows: [BatchProgressRow] {
        BatchProgressRow.rows(queue: batchReviewQueue.queue,
                              tracked: Set(allActive.map { "\($0.prNumber)-\($0.repoPath)" }))
    }

    private var batchRows: [BatchProgressRow] {
        allBatchRows.filter {
            passes($0.state)
                && PRListFilter.matches(search: searchText, repoPath: repoFilter, itemRepoPath: $0.review.repoPath,
                                        fields: [$0.review.prNumber, "#\($0.review.prNumber)", $0.review.prTitle,
                                                 $0.review.author, $0.reason ?? ""])
        }
    }

    private var batchPreparingRows: [BatchProgressRow] { batchRows.filter { $0.kind == .preparing } }
    private var batchWaitingRows: [BatchProgressRow] { batchRows.filter { $0.kind == .waiting } }
    private var batchEndedRows: [BatchProgressRow] { batchRows.filter(\.hasEnded) }

    /// Every row of this panel as the detail column sees it, running reviews first
    private var routes: [DetailRoute] {
        (runningReviews + failedReviews).map { .reviewProgress(prNumber: $0.prNumber, repoPath: $0.repoPath) }
            + queuedItems.map { .pullRequest($0.workItem) }
            + batchRows.map { .pullRequest(Self.workItem(for: $0.review)) }
    }

    /// Rows of reviews that have progress of their own, running or failed
    private func progressRows(_ reviews: [ReviewInProgress]) -> some View {
        ForEach(reviews) { progress in
            ReviewInProgressRow(progress: progress)
                .tag(Self.rowID(of: progress))
                .help(progress.error == nil
                      ? "Click to watch the review live. Right-click for Stop and more."
                      : "Click for the failure details. Right-click to dismiss.")
                .contextMenu {
                    PRLinkMenuItems(url: progress.prURL)
                    Divider()
                    if progress.error != nil {
                        Button("Details", systemImage: "doc.text.magnifyingglass") {
                            open(.reviewProgress(prNumber: progress.prNumber, repoPath: progress.repoPath),
                                 fallback: { openProgress = progress })
                        }
                        Button("Dismiss", systemImage: "xmark") {
                            store.dismissReview(prNumber: progress.prNumber, repoPath: progress.repoPath)
                        }
                    } else {
                        Button("Watch", systemImage: "eye") {
                            open(.reviewProgress(prNumber: progress.prNumber, repoPath: progress.repoPath),
                                 fallback: { openProgress = progress })
                        }
                        Button("Stop review", systemImage: "stop.fill") {
                            ReviewProcessRegistry.shared.cancel(prNumber: progress.prNumber, repoPath: progress.repoPath)
                        }
                    }
                }
        }
    }

    private func open(_ route: DetailRoute, fallback: () -> Void) {
        if let onOpen { onOpen(route, routes) } else { fallback() }
    }

    /// Identifies a running review's row. Its PR number and repository, because a review has no
    /// id of its own and the same PR number appears in more than one repository.
    static func rowID(of progress: ReviewInProgress) -> String {
        "progress-\(progress.repoPath)#\(progress.prNumber)"
    }

    /// A review that ended with an error is failed, whatever else it did
    static func state(of progress: ReviewInProgress) -> ReviewProgressState {
        progress.error == nil ? .running : .failed
    }

    private static func workItem(for queued: QueuedReview) -> WorkItem {
        WorkItem(
            id: "#\(queued.prNumber)", title: queued.prTitle, source: .github, author: queued.author,
            createdAt: Date(), url: queued.prURL, status: "open", description: nil,
            repoPath: queued.repoPath, serviceType: .github
        )
    }

    /// An empty choice keeps every state
    private func passes(_ state: ReviewProgressState) -> Bool {
        stateFilter.isEmpty || stateFilter.contains(state)
    }

    /// How many rows each state holds, before the state filter narrows them
    private func count(of state: ReviewProgressState) -> Int {
        allActive.filter { ReviewsInProgressPanel.state(of: $0) == state }.count
            + (state == .queued ? watcher.queued.count : 0)
            + allBatchRows.filter { $0.state == state }.count
    }

    private var hasAnything: Bool { totalCount > 0 }

    private var shownCount: Int { activeReviews.count + queuedItems.count + batchRows.count }
    private var totalCount: Int { allActive.count + watcher.queued.count + allBatchRows.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("In progress")
                    .font(AppTypography.font(.headline))
                    .accessibilityIdentifier("in-progress-heading")
                Spacer()
                if !watcher.queued.isEmpty {
                    Button("Skip the rest (\(watcher.queued.count))") { watcher.skipAll() }
                        .controlSize(.small)
                        .help("Drop everything still queued in this check; the running review finishes")
                }
                if hasAnything {
                    Text("\(shownCount) of \(totalCount)")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal)
            .padding(.top)

            if let line = statusLine {
                Text(line)
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                    .padding(.bottom, 8)
            }

            if hasAnything {
                PRListFilterBar(searchText: $searchText, repoPath: $repoFilter,
                                repoPaths: allActive.map(\.repoPath) + watcher.queued.map(\.repoPath) + allBatchRows.map(\.review.repoPath),
                                accessibilityPrefix: "progress")
                    .padding(.horizontal)
                    .padding(.bottom, 6)
                StateChips(
                    options: ReviewProgressState.allCases,
                    selection: $stateFilter,
                    allHelp: "Show running, queued, skipped and failed reviews",
                    count: count(of:),
                    accessibilityPrefix: "progress-filter"
                )
                .padding(.horizontal)
                .padding(.bottom, 8)
            }

            Divider()

            if !hasAnything {
                AppEmptyState(
                    title: "Nothing running",
                    systemImage: "hourglass",
                    message: PRWatchSettings.enabled
                        ? "Active reviews and queued pull requests will appear here."
                        : "Start a review to see its progress here. Enable the watcher in Settings → Watch for automatic reviews."
                )
            } else if shownCount == 0 {
                ContentUnavailableView.search(text: searchText.isEmpty ? "the current filters" : searchText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Selecting is opening: the row stays lit while its subject is on the right
                List(selection: $selectedRowID) {
                    if !runningReviews.isEmpty {
                        Section("Running") { progressRows(runningReviews) }
                    }
                    if !failedReviews.isEmpty {
                        Section("Failed") { progressRows(failedReviews) }
                    }
                    if !batchPreparingRows.isEmpty {
                        Section("Starting") {
                            ForEach(batchPreparingRows) { row in
                                BatchProgressRowView(row: row, position: nil)
                                    .tag(row.id)
                                    .help("Reading the pull request before the review starts. Right-click to stop it.")
                                    .contextMenu {
                                        PRLinkMenuItems(url: row.review.prURL)
                                        Divider()
                                        Button("Stop review", systemImage: "stop.fill") { batchReviewQueue.stop(reviewId: row.review.id) }
                                    }
                            }
                        }
                    }
                    if !batchEndedRows.isEmpty {
                        Section("Not reviewed") {
                            ForEach(batchEndedRows) { row in
                                BatchProgressRowView(row: row, position: nil)
                                    .tag(row.id)
                                    .help("This review did not run. Click to see the PR's details. Right-click to dismiss.")
                                    .contextMenu {
                                        PRLinkMenuItems(url: row.review.prURL)
                                        Divider()
                                        Button("Dismiss", systemImage: "xmark") { batchReviewQueue.dismiss(reviewId: row.review.id) }
                                        Button("Dismiss All Not Reviewed", systemImage: "xmark.circle") { batchReviewQueue.dismissNotReviewed() }
                                    }
                            }
                        }
                    }
                    if !queuedItems.isEmpty {
                        Section("Queued by the watcher (\(queuedItems.count) of \(watcher.queued.count))") {
                            ForEach(queuedItems) { item in
                                WatcherQueuedRow(item: item, position: (watcher.queued.firstIndex(of: item) ?? 0) + 1)
                                .tag("watcher-queued-\(item.id)")
                                .help("Click to see the PR's details. Right-click to skip it or open it on GitHub.")
                                .contextMenu {
                                    PRLinkMenuItems(url: item.prURL)
                                    Divider()
                                    Button("Skip this one", systemImage: "forward") { watcher.skip(item) }
                                        .help("Do not review this one now; the watcher considers it again on its next check")
                                    Button("Skip the rest (\(watcher.queued.count))", systemImage: "forward.end") { watcher.skipAll() }
                                }
                            }
                        }
                    }
                    if !batchWaitingRows.isEmpty {
                        Section("Waiting for batch review (\(batchWaitingRows.count) of \(batchReviewQueue.pendingCount))") {
                            ForEach(batchWaitingRows) { row in
                                BatchProgressRowView(row: row, position: (batchReviewQueue.queue.firstIndex(of: row.review) ?? 0) + 1)
                                    .tag(row.id)
                                    .help("Click to see the PR's details. Right-click to remove it from the queue.")
                                    .contextMenu {
                                        PRLinkMenuItems(url: row.review.prURL)
                                        Divider()
                                        // A waiting review costs money once it starts, and the
                                        // panel offered no way to take it out of the run.
                                        Button("Remove from Queue", systemImage: "minus.circle") {
                                            batchReviewQueue.removeWaiting(reviewId: row.review.id)
                                        }
                                        Button("Remove All Waiting", systemImage: "xmark.circle") {
                                            batchReviewQueue.removeAllWaiting()
                                        }
                                    }
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .sheet(item: $openProgress) { progress in
            // Live copy from the store, so the sheet updates while the review runs
            if let live = store.getReviewInProgress(prNumber: progress.prNumber, repoPath: progress.repoPath) {
                ReviewProgressSheet(progress: live, store: store)
            }
        }
        .onAppear(perform: syncSelectionFromRoute)
        .onChange(of: openDetail) { _, _ in syncSelectionFromRoute() }
        .onChange(of: selectedRowID) { _, id in
            guard id != selectedRow else { return }
            Task { @MainActor in
                // Let SwiftUI/AppKit complete the List selection transaction first.
                await Task.yield()
                guard selectedRowID == id else { return }
                openSelectedRow(id)
            }
        }
    }

    private var statusLine: String? {
        guard PRWatchSettings.enabled else { return nil }
        if watcher.isPaused { return "Watcher paused · Check now remains available in Settings → Watch" }
        var parts = ["Watcher on, every \(PRWatchSettings.intervalMinutes) min"]
        if !PRWatchSettings.isScheduled(on: Date()) { parts.append("off duty today") }
        else if watcher.isChecking { parts.append("checking now") }
        else if let next = watcher.nextCheck { parts.append("next check \(next.formatted(date: .omitted, time: .shortened))") }
        if let next = watcher.nextCheck, !PRWatchSettings.isScheduled(on: Date()) {
            parts.append("next \(next.formatted(date: .abbreviated, time: .shortened))")
        }
        return parts.joined(separator: " · ")
    }
}

/// A batch review that waits, prepares, was skipped or failed before it started
private struct BatchProgressRowView: View {
    let row: BatchProgressRow
    /// Place in the queue, for a waiting review
    let position: Int?

    private var review: QueuedReview { row.review }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            switch row.kind {
            case .waiting:
                Image(systemName: position.map { "\($0).circle" } ?? "circle")
                    .foregroundStyle(.secondary)
            case .preparing:
                ProgressView().controlSize(.small)
            case .skipped:
                Image(systemName: "forward.end.circle")
                    .foregroundStyle(Color.appWarning)
            case .failed:
                Image(systemName: "xmark.octagon.fill")
                    .foregroundStyle(Color.appError)
            }
            VStack(alignment: .leading, spacing: 3) {
                FlowLayout(spacing: 6) {
                    PRNumberLabel(review.prNumber)
                    AppStatusBadge(label: row.kind == .preparing ? "Starting" : row.state.chipLabel, tone: row.state.chipTone)
                    RepositoryBadge(repoPath: review.repoPath)
                    Text("Batch review")
                        .font(.appFinePrint)
                        .foregroundStyle(.secondary)
                }
                Text(review.prTitle)
                    .font(AppTypography.font(.callout))
                    .lineLimit(2)
                Text(review.author)
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                if let reason = row.reason {
                    Text(reason)
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(row.state == .failed ? Color.appError : .secondary)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
        .opacity(row.hasEnded ? 1 : 0.85)
        .accessibilityIdentifier("batch-progress-row-\(review.prNumber)")
    }
}

// MARK: - In-progress row

/// A running or failed review in the list: phase, activity and cost so far. Actions live in the row's
/// context menu; clicking the row opens the live sheet.
/// The error colour, or white while the row is selected, where the error colour cannot be read.
/// A modifier, because the row's own view does not see the selection's background prominence.
private struct ErrorTintOnRow: ViewModifier {
    var isOn = true
    @Environment(\.backgroundProminence) private var prominence

    @ViewBuilder
    func body(content: Content) -> some View {
        if isOn {
            content.foregroundStyle(prominence == .increased ? Color.white : Color.appError)
        } else {
            content.foregroundStyle(.secondary)
        }
    }
}

struct ReviewInProgressRow: View {
    let progress: ReviewInProgress

    private var failed: Bool { progress.error != nil }

    var body: some View {
        HStack(alignment: .top, spacing: AppSpacing.control) {
            if failed {
                Image(systemName: "xmark.octagon.fill")
                    .modifier(ErrorTintOnRow())
            } else {
                ProgressView(value: progress.fraction)
                    .progressViewStyle(.circular)
                    .controlSize(.small)
            }
            VStack(alignment: .leading, spacing: AppSpacing.control) {
                HStack(alignment: .firstTextBaseline, spacing: AppSpacing.control) {
                    PRNumberLabel(progress.prNumber)
                    AppStatusBadge(
                        label: ReviewsInProgressPanel.state(of: progress).chipLabel,
                        tone: ReviewsInProgressPanel.state(of: progress).chipTone
                    )
                    Spacer(minLength: AppSpacing.control)
                    Text(progress.startedAt, style: .time)
                        .font(.appFinePrint)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                FlowLayout(spacing: AppSpacing.compact) {
                    RepositoryBadge(repoPath: progress.repoPath)
                    if let usage = progress.totalUsage {
                        AppStatusBadge(label: usage.formattedCost, tone: .success, monospaced: true)
                            .help(usage.summary)
                    }
                }
                Text(progress.prTitle)
                    .font(AppTypography.font(.callout))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: AppSpacing.compact) {
                    Text(progress.statusLine)
                        .font(AppTypography.font(.caption))
                        .modifier(ErrorTintOnRow(isOn: failed))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if !failed {
                        (Text("Running for ") + Text(progress.startedAt, style: .relative))
                            .font(AppTypography.font(.caption2))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if let activity = progress.activityLine {
                            Text(activity)
                                .font(AppTypography.font(.caption2))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, AppSpacing.control)
        .contentShape(.rect)
        .accessibilityIdentifier("review-progress-row-\(progress.prNumber)")
    }
}

// MARK: - Queued row

/// A PR the watcher will review next; reviews run one at a time. Skip lives in the context menu.
struct WatcherQueuedRow: View {
    let item: QueuedWatchReview
    let position: Int

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "\(position).circle")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                FlowLayout(spacing: 6) {
                    PRNumberLabel(item.prNumber)
                    AppStatusBadge(label: ReviewProgressState.queued.chipLabel, tone: ReviewProgressState.queued.chipTone)
                    RepositoryBadge(repoPath: item.repoPath)
                    Text(item.isIncremental ? "new commits only" : "Low-effort review")
                        .font(.appFinePrint)
                        .foregroundStyle(.secondary)
                }
                Text(item.prTitle)
                    .font(AppTypography.font(.callout))
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
        .opacity(0.85)
    }
}

// MARK: - Shared menu items

/// "Open PR in Browser" and "Copy PR link", the two items every PR row's right-click menu starts with
struct PRLinkMenuItems: View {
    let url: URL

    var body: some View {
        Button("Open PR in Browser", systemImage: "safari") { NSWorkspace.shared.open(url) }
        Button("Copy PR link", systemImage: "link") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
        }
    }
}

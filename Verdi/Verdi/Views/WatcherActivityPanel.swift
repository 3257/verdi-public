import AppKit
import SwiftUI

/// Everything the watcher found and did, by day. The digest sheet shows the new part of this;
/// here it stays available.
struct WatcherActivityPanel: View {
    let store: ReviewedPRStore
    /// Opens what a row stands for, with the rows around it so the detail column can step through
    var onOpen: (DetailRoute, [DetailRoute]) -> Void
    /// What the detail column is showing, so the lit row follows it wherever it was opened from
    var openDetail: DetailRoute?

    @State private var watcher = PRWatcher.shared
    @State private var searchText = ""
    @State private var repoFilter: String?
    /// Empty means every kind
    @State private var kinds: Set<WatcherEvent.Kind> = []
    /// The row whose subject is open on the right. Several journal entries can name one PR, so
    /// the clicked one stays lit; `syncSelection` only steps in when the detail moved elsewhere.
    @State private var selectedEvent: WatcherEvent.ID?
    /// The last-visit mark lives in UserDefaults, which SwiftUI does not observe. Mirror it in
    /// state so acknowledging the journal immediately clears the new indicators on this screen.
    @State private var lastVisit = WatcherJournal.lastVisit
    @State private var dayCache = ActivityDayCache()

    private var newCount: Int {
        WatcherDigest.build(events: watcher.events, since: lastVisit).count
    }

    /// Events that pass the search, repository and kind filters
    private var filteredEvents: [WatcherEvent] {
        watcher.events.filter { event in
            (kinds.isEmpty || kinds.contains(event.kind))
                && PRListFilter.matches(search: searchText, repoPath: repoFilter, itemRepoPath: event.repoPath,
                                        fields: [event.prNumber, "#\(event.prNumber)", event.prTitle, event.note, event.author])
        }
    }

    /// What a row opens: its review when the watcher saved one, else the PR's own details
    @ViewBuilder
    private func eventContextMenu(for event: WatcherEvent) -> some View {
        PRLinkMenuItems(url: event.prURL)

        // Start a review straight from the journal. A PR flagged as not
        // ready still asks first, so the gate is not lost by coming here.
        Divider()
        ReviewFromActivityMenuItems(event: event, store: store)

        if let reviewId = event.reviewId {
            Divider()
            Button("Open review", systemImage: "doc.text") {
                if let review = store.review(withId: reviewId) {
                    onOpen(.review(review), orderedEvents.map(route(for:)).uniquedByKey())
                }
            }
        }
        if let message = event.ownerMessage {
            Divider()
            // Drafted only; posting anything to GitHub stays a manual step
            Button("Copy note to the author", systemImage: "text.bubble") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(message, forType: .string)
            }
            .help("Copies a short message listing why the review is on hold, for you to paste on the PR or in chat")
        }
    }

    private func route(for event: WatcherEvent) -> DetailRoute {
        if let reviewId = event.reviewId, let review = store.review(withId: reviewId) {
            return .review(review)
        }
        return .pullRequest(event.workItem)
    }

    /// Keeps the lit row honest when the detail column changed from somewhere else: nothing open
    /// means nothing lit, and a subject this list holds lights its first matching entry.
    private func syncSelection() {
        guard let openDetail else {
            selectedEvent = nil
            return
        }
        if let selectedEvent, let event = orderedEvents.first(where: { $0.id == selectedEvent }),
           matches(event, openDetail) {
            return
        }
        selectedEvent = orderedEvents.first { matches($0, openDetail) }?.id
    }

    private func matches(_ event: WatcherEvent, _ detail: DetailRoute) -> Bool {
        switch detail {
        case .review(let review):
            event.reviewId == review.id
        case .pullRequest(let item):
            item.repoPath == event.repoPath && item.id == "#\(event.prNumber)"
        case .reviewProgress(let prNumber, let repoPath):
            event.prNumber == prNumber && event.repoPath == repoPath
        }
    }

    /// Every row in the order the list draws it, days and all. This is what the detail column
    /// steps through, so "3 of 300" means the third row from the top.
    private var orderedEvents: [WatcherEvent] { cachedDays.days.flatMap(\.events) }

    /// The same days until the events or the filters change, so an update does not regroup every
    /// event of the journal
    private var cachedDays: (days: [ActivityDay], filteredCount: Int) {
        let key = ActivityDayCache.Key(revision: watcher.eventsRevision, search: searchText, repo: repoFilter,
                                       kinds: kinds)
        return dayCache.days(for: key) { filteredEvents }
    }

    var body: some View {
        let cached = cachedDays
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Activity")
                    .font(AppTypography.font(.headline))
                    .accessibilityIdentifier("activity-heading")
                Spacer()
                if newCount > 0 {
                    Text("\(newCount) new since your last visit")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                    Button("Mark as seen") {
                        watcher.dismissDigest()
                        lastVisit = WatcherJournal.lastVisit
                    }
                        .controlSize(.small)
                        .accessibilityIdentifier("activity-mark-seen")
                } else if let since = lastVisit {
                    Text("Nothing new since \(since.formatted(date: .abbreviated, time: .shortened))")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                }
                if !watcher.events.isEmpty {
                    Text("\(cached.filteredCount) of \(watcher.events.count)")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal)
            .padding(.top)
            .padding(.bottom, 8)

            if !watcher.events.isEmpty {
                PRListFilterBar(searchText: $searchText, repoPath: $repoFilter, repoPaths: watcher.events.map(\.repoPath),
                                placeholder: "Search activity…", accessibilityPrefix: "activity")
                    .padding(.horizontal)
                    .padding(.bottom, 6)
                WatcherKindChips(selected: $kinds, events: watcher.events)
                    .padding(.horizontal)
                    .padding(.bottom, 8)
            }

            Divider()

            if watcher.events.isEmpty {
                ContentUnavailableView(
                    "No activity yet",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("What the watcher finds and reviews will be listed here, day by day.")
                )
            } else if cached.filteredCount == 0 {
                ContentUnavailableView.search(text: searchText.isEmpty ? "the current filters" : searchText)
            } else {
                // Selecting is opening: the row stays lit while its subject is on the right. The rows
                // stay inline: moved into a child view, these Sections sent the window into an
                // endless layout loop when a row was selected.
                List(selection: $selectedEvent) {
                    ForEach(cached.days, id: \.day) { day in
                        Section(day.day.formatted(date: .complete, time: .omitted)) {
                            ForEach(day.events) { event in
                                WatcherActivityRow(event: event, isNew: lastVisit.map { event.date > $0 } ?? true)
                                    .accessibilityIdentifier("activity-event-\(event.id.uuidString)")
                                    .tag(event.id)
                                    .help(event.reviewId == nil
                                          ? "Click to see the PR's details. Right-click for the PR on GitHub."
                                          : "Click to open the review. Right-click for the PR on GitHub.")
                            }
                        }
                    }
                }
                .listStyle(.plain)
                // Built when a row is right-clicked, not for every row on every update: it looks
                // the PR up among the saved reviews and reads a context pack from disk
                .contextMenu(forSelectionType: UUID.self) { ids in
                    if let id = ids.first, let event = watcher.events.first(where: { $0.id == id }) {
                        eventContextMenu(for: event)
                    }
                }
                .onChange(of: openDetail) { _, _ in syncSelection() }
                .onChange(of: selectedEvent) { _, id in
                    // The review when there is one, else the PR's own details. Both open on the
                    // right; GitHub stays on the right-click.
                    guard let id, let event = orderedEvents.first(where: { $0.id == id }) else { return }
                    onOpen(route(for: event), orderedEvents.map(route(for:)).uniquedByKey())
                }
            }
        }
    }
}

/// One journal entry with its outcome; clicking opens the review or the PR, actions are in the context menu
private struct WatcherActivityRow: View {
    let event: WatcherEvent
    let isNew: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                // Number, state and repository read the same here as in every other PR row
                FlowLayout(spacing: 6) {
                    // The journal is read by time, so it keeps the leading position it had
                    Text(event.date, style: .time)
                        .font(AppTypography.font(.caption).monospacedDigit())
                        .foregroundStyle(.secondary)
                    PRNumberLabel(event.prNumber)
                    AppStatusBadge(label: label, tone: WatcherEventStyle.tone(event.kind))
                    RepositoryBadge(repoPath: event.repoPath)
                    if isNew {
                        AppStatusBadge(label: "new", tone: .action)
                    }
                }
                Text(event.prTitle)
                    .font(AppTypography.font(.callout))
                    .lineLimit(2)
                if let note = event.note, !note.isEmpty {
                    Text(note)
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
    }

    private var label: String { WatcherEventStyle.label(event.kind) }
    private var icon: String { WatcherEventStyle.icon(event.kind) }
    private var tint: Color { WatcherEventStyle.tint(event.kind) }
}


// MARK: - Kind chips

/// One toggle per event kind with its count; none selected means everything
private struct WatcherKindChips: View {
    @Binding var selected: Set<WatcherEvent.Kind>
    let events: [WatcherEvent]

    private static let order: [WatcherEvent.Kind] = [.reviewed, .reviewedDelta, .needsYou, .notReady, .oversized, .failed]

    var body: some View {
        FlowLayout(spacing: 6) {
            // "All" leads, as it does in the repository and fate menus
            AppFilterToggleChip(label: "All", tone: .action, isSelected: selected.isEmpty,
                                accessibilityIdentifier: "activity-kind-all") {
                selected = []
            }
            .help("Show every activity kind")

            ForEach(Self.order.filter { kind in events.contains { $0.kind == kind } }, id: \.self) { kind in
                let count = events.filter { $0.kind == kind }.count
                let isOn = selected.contains(kind)
                AppFilterToggleChip(
                    label: "\(WatcherEventStyle.label(kind)) (\(count))",
                    systemImage: WatcherEventStyle.icon(kind),
                    tone: WatcherEventStyle.tone(kind),
                    isSelected: isOn,
                    accessibilityIdentifier: "activity-kind-\(kind.rawValue)"
                ) {
                    if isOn { selected.remove(kind) } else { selected.insert(kind) }
                }
                .help(isOn ? "Click to stop filtering by \(WatcherEventStyle.label(kind))" : "Show only \(WatcherEventStyle.label(kind))")
            }
        }
    }
}

/// Label, icon and tint per event kind, shared by the rows and the chips
enum WatcherEventStyle {
    static func tone(_ kind: WatcherEvent.Kind) -> AppStatusTone {
        switch kind {
        case .needsYou: .action
        case .reviewed, .reviewedDelta: .success
        case .oversized, .notReady: .warning
        case .failed: .destructive
        }
    }

    static func label(_ kind: WatcherEvent.Kind) -> String {
        switch kind {
        case .needsYou: "Needs you"
        case .reviewed: "Reviewed"
        case .reviewedDelta: "New commits reviewed"
        case .oversized: "Skipped, too large"
        case .failed: "Review failed"
        case .notReady: "Not ready"
        }
    }

    static func icon(_ kind: WatcherEvent.Kind) -> String {
        switch kind {
        case .needsYou: "person.badge.clock"
        case .reviewed, .reviewedDelta: "checkmark.seal.fill"
        case .oversized: "exclamationmark.triangle"
        case .failed: "xmark.octagon"
        case .notReady: "exclamationmark.circle"
        }
    }

    @MainActor
    static func tint(_ kind: WatcherEvent.Kind) -> Color {
        tone(kind).foreground
    }
}


// MARK: - Rows

/// One day of the journal, newest event first
struct ActivityDay {
    let day: Date
    let events: [WatcherEvent]
}

/// The journal's days for one combination of events revision and filters. A reference type held
/// in `@State`, so filling it during an update does not itself trigger another update.
final class ActivityDayCache {
    struct Key: Equatable {
        let revision: Int
        let search: String
        let repo: String?
        let kinds: Set<WatcherEvent.Kind>
    }

    private var key: Key?
    private var value: (days: [ActivityDay], filteredCount: Int) = ([], 0)

    func days(for key: Key, filtered: () -> [WatcherEvent]) -> (days: [ActivityDay], filteredCount: Int) {
        if key != self.key {
            let events = filtered()
            value = (Self.days(of: events), events.count)
            self.key = key
        }
        return value
    }

    /// Newest day first, events newest first within a day
    static func days(of events: [WatcherEvent]) -> [ActivityDay] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: events) { calendar.startOfDay(for: $0.date) }
        return grouped.keys.sorted(by: >).map { day in
            ActivityDay(day: day, events: (grouped[day] ?? []).sorted { $0.date > $1.date })
        }
    }
}

// MARK: - Starting a review from the journal

/// "Review now", plus "Review changes" when this PR already has a review with a context pack.
/// Both go through the normal entry point, so the readiness and size gates still apply.
private struct ReviewFromActivityMenuItems: View {
    let event: WatcherEvent
    let store: ReviewedPRStore

    private var previous: ReviewedPR? {
        store.isReviewed(prNumber: event.prNumber, repoPath: event.repoPath)
    }

    private var isRunning: Bool {
        ReviewProcessRegistry.shared.isRunning(prNumber: event.prNumber, repoPath: event.repoPath)
    }

    var body: some View {
        if let previous, let sha = previous.commitSha, store.contextPack(for: previous) != nil {
            ReviewPresetMenuItems(
                action: "Review changes since \(sha.prefix(7))",
                systemImage: ReviewActionSymbols.changes,
                repoPath: event.repoPath
            ) { request in
                HeadlessPRReview.reviewPR(
                    prURL: event.prURL, prNumber: event.prNumber, prTitle: event.prTitle,
                    author: event.author ?? "", repoPath: event.repoPath, store: store,
                    incrementalFrom: previous,
                    effortOverride: request.effort, presetId: request.presetId
                )
            }
            .disabled(isRunning)
        }

        ReviewPresetMenuItems(
            action: previous == nil ? "Review" : "Review again",
            systemImage: ReviewActionSymbols.fullReview,
            repoPath: event.repoPath
        ) { request in
            HeadlessPRReview.reviewPR(
                prURL: event.prURL, prNumber: event.prNumber, prTitle: event.prTitle,
                author: event.author ?? "", repoPath: event.repoPath, store: store,
                effortOverride: request.effort, presetId: request.presetId
            )
        }
        .disabled(isRunning)
    }
}

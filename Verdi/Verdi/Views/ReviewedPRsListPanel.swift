import SwiftUI
import AppKit

/// Groups reviews by PR number and repo
struct PRReviewGroup: Identifiable {
    let id: String  // "prNumber-repoPath"
    let prNumber: String
    let prTitle: String
    let prURL: URL
    let repoPath: String
    let author: String
    let reviews: [ReviewedPR]  // Sorted newest first
    /// The newest review; a group always holds at least one
    let latest: ReviewedPR

    var latestReview: ReviewedPR? { latest }
    var hasMultipleReviews: Bool { reviews.count > 1 }

    var postingStatusLabel: String? {
        if latestReview?.hasPostedReview == true { return "Posted" }
        return reviews.contains(where: \.hasPostedReview) ? "Earlier review posted" : nil
    }

    /// The reviews' own costs summed, the same figures the rows show; nil when no review recorded
    /// one. Finding checks and chats are not included: the list does not load them.
    var totalUsage: ReviewUsage? {
        let usages = reviews.compactMap(\.usage).filter { $0.costUSD > 0 }
        guard let first = usages.first else { return nil }
        return usages.dropFirst().reduce(first, +)
    }

    var costedReviewCount: Int { reviews.count(where: { ($0.usage?.costUSD ?? 0) > 0 }) }
}

/// Pure predicate behind the fate filter, testable without a view.
enum ReviewedFateFilter {
    /// An empty set means every state, including a PR whose fate GitHub has not answered for yet.
    static func matches(fate: PRFate?, states: Set<PRFate.State>) -> Bool {
        guard !states.isEmpty else { return true }
        guard let fate else { return false }
        return states.contains(fate.state)
    }
}

/// Single selection used by the accessibility-driveable fate filter.
enum ReviewedFateSelection: Hashable, Identifiable {
    case all
    case state(PRFate.State)

    var id: String { label }

    var label: String {
        switch self {
        case .all: "All"
        case .state(let state): state.label
        }
    }

    var states: Set<PRFate.State> {
        switch self {
        case .all: []
        case .state(let state): [state]
        }
    }

    static let options: [Self] = [.all, .state(.open), .state(.merged), .state(.closed)]
}

/// Small badge showing a reviewed PR's fate. Colours come from `AppStatusTone`, which resolves to
/// `AppPalette` tokens, so the badge stays correct in every palette and in dark mode.
struct FateBadge: View {
    let fate: PRFate

    var body: some View {
        // A squeezed badge wrapped its label one letter per line into a tall strip
        AppStatusBadge(label: fate.state.label, tone: tone)
            .fixedSize()
    }

    private var tone: AppStatusTone { fate.state.chipTone }
}

/// Middle panel showing list of reviewed PRs
struct ReviewedPRsListPanel: View {
    let store: ReviewedPRStore
    @Binding var selectedReview: ReviewedPR?
    /// The reviews this list is showing, in order, so the detail column can step through them
    var onOpen: ((ReviewedPR, [ReviewedPR]) -> Void)?

    @State private var searchText: String = ""
    @State private var repoFilter: String?
    /// Empty means every fate
    @State private var fateFilter: ReviewedFateSelection = .all
    @State private var isRefreshingFates = false
    @State private var pendingReviewID: UUID?
    @State private var groupCache = ReviewGroupCache()

    private let featureFlags = FeatureFlags.shared

    /// Selecting a review opens it, together with the list it belongs to
    private var listSelection: Binding<UUID?> {
        Binding(
            get: { selectedReview?.id },
            set: { id in
                // AppKit can echo selection while updating rows. Keep row identity independent
                // of mutable review metadata and navigate after the delegate has returned.
                guard let id, id != selectedReview?.id else { return }
                pendingReviewID = id
            }
        )
    }

    /// Every review this list shows, in the order it shows them, groups flattened
    private var orderedReviews: [ReviewedPR] {
        groupCache.groups(for: cacheKey) { filteredReviews }.groups.flatMap { group in
            group.hasMultipleReviews ? group.reviews : [group.latest]
        }
    }

    private var cacheKey: ReviewGroupCache.Key {
        .init(revision: store.revision, search: searchText, repo: repoFilter, fate: fateFilter)
    }

    /// Filter reviews based on search text, repo filter and fate filter
    private var filteredReviews: [ReviewedPR] {
        store.reviewedPRs.filter { review in
            PRListFilter.matches(
                search: searchText,
                repoPath: repoFilter,
                itemRepoPath: review.repoPath,
                fields: [review.prNumber, "#\(review.prNumber)", review.prTitle, review.author]
            ) && ReviewedFateFilter.matches(fate: review.fate, states: fateFilter.states)
        }
    }

    /// Group reviews by PR number and repo, newest group first
    static func groups(of reviews: [ReviewedPR]) -> [PRReviewGroup] {
        var groups: [String: [ReviewedPR]] = [:]
        for review in reviews {
            let key = "\(review.prNumber)-\(review.repoPath)"
            groups[key, default: []].append(review)
        }

        // Convert to PRReviewGroup, sorted by latest review date
        return groups.map { _, reviews in
            let sortedReviews = reviews.sorted { $0.reviewedAt > $1.reviewedAt }
            let latest = sortedReviews[0]
            return PRReviewGroup(
                id: "\(latest.prNumber)-\(latest.repoPath)",
                prNumber: latest.prNumber,
                prTitle: latest.prTitle,
                prURL: latest.prURL,
                repoPath: latest.repoPath,
                author: latest.author,
                reviews: sortedReviews,
                latest: latest
            )
        }.sorted { $0.latest.reviewedAt > $1.latest.reviewedAt }
    }

    var body: some View {
        // The same array until the reviews or the filters change, so selecting a row does not
        // make the list compare all 600 rows again
        let cached = groupCache.groups(for: cacheKey) { filteredReviews }
        let filteredCount = cached.filteredCount
        let groups = cached.groups
        VStack(alignment: .leading, spacing: 0) {
            // Header with title
            HStack {
                Text("Reviewed PRs")
                    .font(AppTypography.font(.headline))
                Spacer()
                if isRefreshingFates {
                    ProgressView().controlSize(.small)
                }
                Button {
                    Task {
                        isRefreshingFates = true
                        await ReviewedPRFateRefresher.refresh(store: store, force: true)
                        isRefreshingFates = false
                        await PostedFindingOutcomeHarvester.harvest(store: store)
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(isRefreshingFates)
                .accessibilityLabel("Refresh PR states")
                .help("Refresh whether reviewed PRs were merged, closed or are still open")
                Text("\(filteredCount) of \(store.reviewedPRs.count)")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal)
            .padding(.top)

            // Filter controls, shared with the other PR lists
            PRListFilterBar(searchText: $searchText, repoPath: $repoFilter, repoPaths: store.reviewedPRs.map(\.repoPath),
                            accessibilityPrefix: "reviewed")
                .padding(.horizontal)
                .padding(.bottom, 6)
            AppSegmentedControl(
                options: ReviewedFateSelection.options,
                selection: $fateFilter,
                label: \.label,
                accessibilityPrefix: "reviewed-fate-filter"
            )
            .help("Show all reviewed PRs or only Open, Merged or Closed PRs")
            .padding(.horizontal)
            .padding(.bottom, 8)

            Divider()

            if store.readFailed {
                UnreadableStoreNotice(what: "Saved reviews", onRetry: { store.retryUnreadableFile() },
                                      onStartNew: { store.saveDespiteUnreadableFile() })
                    .padding(8)
            }

            if store.reviewedPRs.isEmpty {
                ContentUnavailableView(
                    "No Reviews Yet",
                    systemImage: "checkmark.seal",
                    description: Text("Reviews you create will appear here")
                )
            } else if filteredCount == 0 {
                ContentUnavailableView(
                    "No Matching Reviews",
                    systemImage: "magnifyingglass",
                    description: Text("Try adjusting your search or filter")
                )
            } else {
                List(selection: listSelection) {
                    ReviewGroupRows(groups: groups, pendingReviewID: $pendingReviewID)
                }
                .listStyle(.plain)
                // Built when a row is right-clicked, not for every row on every update: the menu
                // reads the review's context pack from disk
                .contextMenu(forSelectionType: UUID.self) { ids in
                    if let id = ids.first, let review = store.review(withId: id) {
                        reviewContextMenu(for: review)
                    }
                }
            }
        }
        .task(id: pendingReviewID) {
            guard let id = pendingReviewID else { return }
            pendingReviewID = nil
            guard !Task.isCancelled,
                  id != selectedReview?.id,
                  let review = store.review(withId: id) else { return }
            if let onOpen { onOpen(review, orderedReviews) } else { selectedReview = review }
        }
        // Passive refresh on appearing: the throttle in ReviewedPRFateRefresher makes this a
        // no-op for anything checked within the last hour, so reopening the panel is cheap.
        .task {
            ReviewTerminalCenter.shared.refreshAvailableProviders()
            isRefreshingFates = true
            await ReviewedPRFateRefresher.refresh(store: store)
            isRefreshingFates = false
            // A PR that has just settled has its threads read once; earlier ones are skipped
            await PostedFindingOutcomeHarvester.harvest(store: store)
        }
    }

    @ViewBuilder
    private func reviewContextMenu(for review: ReviewedPR) -> some View {
        Button {
            NSWorkspace.shared.open(review.prURL)
        } label: {
            Label("Open PR in Browser", systemImage: "safari")
        }

        Divider()

        // Keep the cheaper delta review before a full re-review, as in the review toolbar.
        if featureFlags.prReviewEnabled {
            if let sha = review.commitSha, store.contextPack(for: review) != nil {
                ReviewPresetMenuItems(
                    action: "Review changes since \(sha.prefix(7))",
                    systemImage: ReviewActionSymbols.changes,
                    repoPath: review.repoPath
                ) { request in
                    HeadlessPRReview.reviewPR(
                        prURL: review.prURL,
                        prNumber: review.prNumber,
                        prTitle: review.prTitle,
                        author: review.author,
                        repoPath: review.repoPath,
                        store: store,
                        incrementalFrom: review,
                        effortOverride: request.effort,
                        presetId: request.presetId
                    )
                }
            }

            ReviewPresetMenuItems(action: "Re-review", systemImage: ReviewActionSymbols.fullReview,
                                  repoPath: review.repoPath) { request in
                HeadlessPRReview.reviewPR(
                    prURL: review.prURL,
                    prNumber: review.prNumber,
                    prTitle: review.prTitle,
                    author: review.author,
                    repoPath: review.repoPath,
                    store: store,
                    effortOverride: request.effort,
                    presetId: request.presetId
                )
            }

            ContinueInTerminalMenuItems(review: review, store: store)

            Divider()
        }

        Button(role: .destructive) {
            store.delete(review)
        } label: {
            Label("Delete Review", systemImage: "trash")
        }
    }
}

/// The list's rows. One view per group, never an optional one, so the list can take row identity
/// from the data.
///
/// Its inputs are the cached array and a `@State` binding, both of which SwiftUI can compare, so an
/// update of the panel that changes neither skips every row. Do not add a closure here: SwiftUI
/// cannot compare one, and with one every selection or progress update rebuilt all rows, which
/// pinned the main thread with a few hundred reviews. Do not wrap it in `.equatable()` either: that
/// hides the `ForEach` from the `List`, which then measured the rows wrongly.
private struct ReviewGroupRows: View {
    let groups: [PRReviewGroup]
    /// A group's header opens its newest review through this
    @Binding var pendingReviewID: UUID?

    var body: some View {
        ForEach(groups) { group in
            if group.hasMultipleReviews {
                DisclosureGroup {
                    ForEach(group.reviews) { review in
                        ReviewSubRow(review: review)
                            .tag(review.id)
                    }
                } label: {
                    // A button, not a selectable row: a header tag that the list then swapped for the
                    // newest review's id made AppKit re-measure the rows mid-change and squeeze them.
                    // The disclosure triangle still folds the group; the newest review's row lights up.
                    Button { pendingReviewID = group.latest.id } label: {
                        PRGroupHeader(group: group)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help("Open the newest review")
                    .accessibilityHint("Opens the newest of \(group.reviews.count) reviews")
                }
            } else {
                ReviewedPRListRow(review: group.latest)
                    .tag(group.latest.id)
            }
        }
    }
}

/// The grouped reviews for one combination of store revision and filters. A reference type held
/// in `@State`, so filling it during an update does not itself trigger another update.
final class ReviewGroupCache {
    struct Key: Equatable {
        let revision: Int
        let search: String
        let repo: String?
        let fate: ReviewedFateSelection
    }

    private var key: Key?
    private var value: (groups: [PRReviewGroup], filteredCount: Int) = ([], 0)

    func groups(for key: Key, filtered: () -> [ReviewedPR]) -> (groups: [PRReviewGroup], filteredCount: Int) {
        if key != self.key {
            let reviews = filtered()
            value = (ReviewedPRsListPanel.groups(of: reviews), reviews.count)
            self.key = key
        }
        return value
    }
}

/// Header row for a PR group (shown when there are multiple reviews)
struct PRGroupHeader: View {
    let group: PRReviewGroup
    @AppStorage(LayoutOptions.reviewScreenKey) private var reviewLayout = ReviewScreenLayout.classic

    var body: some View {
        if reviewLayout == .tidy {
            tidyContent
        } else {
            classicContent
        }
    }

    private var latestIsPosted: Bool { group.latestReview?.hasPostedReview == true }

    private var postingHelp: String {
        latestIsPosted
            ? "The latest review was posted to GitHub."
            : "An earlier review was posted to GitHub; the latest review has not been posted."
    }

    /// The tidy review row's shape, so Posted and the PR state form one column down a list that
    /// mixes single reviews and groups
    private var tidyContent: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                ReviewStateIcon(review: group.latest)
                Text(group.prTitle)
                    .font(AppTypography.font(.body).weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(group.latest.reviewedAt,
                     format: ReviewedPRListRow.shortDateFormat(for: group.latest.reviewedAt))
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            HStack(spacing: 6) {
                Text("#\(group.prNumber) · \(repositoryName) · \(group.author)")
                    .lineLimit(1)
                Text("· \(group.reviews.count) reviews")
                    .fixedSize()
                if let total = group.totalUsage {
                    Text("· \(total.formattedCost) total")
                        .fixedSize()
                        .help(totalCostHelp)
                }
                Spacer(minLength: 8)
                if group.postingStatusLabel != nil {
                    // Short on the trailing edge; the tooltip carries the full sentence
                    AppStatusBadge(label: latestIsPosted ? "Posted" : "Earlier posted",
                                   systemImage: "paperplane.fill", tone: latestIsPosted ? .success : .neutral)
                        .help(postingHelp)
                }
                if let fate = group.latest.fate {
                    FateBadge(fate: fate)
                }
            }
            .font(AppTypography.font(.caption))
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private var repositoryName: String {
        group.repoPath.split(separator: "/").last.map(String.init) ?? group.repoPath
    }

    private var classicContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                ReviewStateIcon(review: group.latest)
                PRNumberLabel(group.prNumber)
                RepositoryBadge(repoPath: group.repoPath)
                AppStatusBadge(label: "\(group.reviews.count) reviews", tone: .action)
                Spacer()
            }
            // The total shares the posting line, in the review rows' order (cost, then Posted):
            // on the first line it wrapped and squeezed the repository at a narrow column width.
            let total = group.totalUsage
            if total != nil || group.postingStatusLabel != nil {
                HStack(spacing: 6) {
                    if let total {
                        AppStatusBadge(label: "\(total.formattedCost) total", tone: .success, monospaced: true)
                            .help(totalCostHelp)
                    }
                    if let label = group.postingStatusLabel {
                        AppStatusBadge(label: label, systemImage: "paperplane.fill",
                                       tone: latestIsPosted ? .success : .neutral)
                            .help(postingHelp)
                    }
                }
                .fixedSize()
            }
            Text(group.prTitle)
                .font(AppTypography.font(.body))
                .lineLimit(2)
            Text(group.author)
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private var totalCostHelp: String {
        let costed = group.costedReviewCount
        let scope = costed == group.reviews.count
            ? "all \(costed) reviews"
            : "\(costed) of \(group.reviews.count) reviews; the others recorded no cost"
        return "What \(scope) cost. Finding checks and chats are shown on each review."
    }
}

/// Sub-row showing individual review within a group
struct ReviewSubRow: View {
    let review: ReviewedPR

    /// "10 Nov, 13:08", with the year when it is not this year
    static func dateTimeFormat(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> Date.FormatStyle {
        ReviewedPRListRow.shortDateFormat(for: date, now: now, calendar: calendar).hour().minute()
    }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            coreContent
            if let fate = review.fate {
                FateBadge(fate: fate)
                    .accessibilityIdentifier("reviewed-fate-\(review.id)")
            }
        }
    }

    private var coreContent: some View {
        HStack {
            // Two lines: what and when, then the badges. One line squeezed every part mid-word as
            // soon as a fourth badge (a follow-up summary) joined the cost.
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if let sha = review.shortCommitSha {
                        Text(sha)
                            .font(AppTypography.font(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Text(review.reviewedAt, format: ReviewSubRow.dateTimeFormat(for: review.reviewedAt))
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .fixedSize()
                HStack(spacing: 6) {
                    if let usage = review.usage {
                        AppStatusBadge(label: usage.formattedCost, tone: .success, monospaced: true)
                            .help(usage.summary)
                    }
                    if let outcomes = review.findingOutcomes {
                        AppStatusBadge(label: outcomes.shortSummary, tone: .action)
                            .help(outcomes.summary)
                    }
                    if review.hasPostedReview { ReviewPostedBadge(review: review) }
                }
                .fixedSize()
            }
            Spacer()
        }
        .padding(.vertical, 2)
        .padding(.leading, 8)
        .accessibilityElement(children: .combine)
        // The repository is in the label because the row shows it as a badge, which a screen
        // reader otherwise announces as a bare word next to the number. The fate, when known, is
        // appended the same way so the tour (and a screen reader) can read it off the row.
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        var label = "Open reviewed pull request #\(review.prNumber) in \(review.repoPath)"
        label += ", \(ReviewStateIcon.label(for: review))"
        if review.hasPostedReview { label += ", Review posted to GitHub" }
        if let fate = review.fate {
            label += ", \(fate.state.label)"
        }
        if let conversation = review.conversation {
            label += ", \(conversation.commentCount) conversation comments"
        }
        return label
    }
}

/// Row for reviewed PR in the list (single review case)
struct ReviewedPRListRow: View {
    /// Day and month, plus the year when it is not this year: newest first, "Dec 26" below
    /// "Oct 4" read as out of order without it
    static func shortDateFormat(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> Date.FormatStyle {
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return sameYear ? .dateTime.day().month(.abbreviated) : .dateTime.day().month(.abbreviated).year()
    }

    let review: ReviewedPR
    @AppStorage(LayoutOptions.reviewScreenKey) private var reviewLayout = ReviewScreenLayout.classic

    var body: some View {
        if reviewLayout == .tidy {
            tidyContent
        } else {
            HStack(alignment: .top, spacing: 6) {
                coreContent
                if let fate = review.fate {
                    FateBadge(fate: fate)
                        .accessibilityIdentifier("reviewed-fate-\(review.id)")
                }
            }
        }
    }

    private var repositoryName: String {
        review.repoPath.split(separator: "/").last.map(String.init) ?? review.repoPath
    }

    /// The tidy layout: the title leads, everything else is one quiet line under it
    private var tidyContent: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                ReviewStateIcon(review: review)
                Text(review.prTitle)
                    .font(AppTypography.font(.body).weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(review.reviewedAt, format: ReviewedPRListRow.shortDateFormat(for: review.reviewedAt))
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            HStack(spacing: 6) {
                Text("#\(review.prNumber) · \(repositoryName) · \(review.author)")
                    .lineLimit(1)
                if let count = review.ledgerFindingCount {
                    Text("· \(count) \(count == 1 ? "finding" : "findings")")
                        .fixedSize()
                }
                Spacer(minLength: 8)
                if review.hasPostedReview { ReviewPostedBadge(review: review) }
                if let fate = review.fate {
                    FateBadge(fate: fate)
                        .accessibilityIdentifier("reviewed-fate-\(review.id)")
                }
            }
            .font(AppTypography.font(.caption))
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
    }

    private var coreContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                ReviewStateIcon(review: review)
                PRNumberLabel(review.prNumber)
                RepositoryBadge(repoPath: review.repoPath)
                if let sha = review.shortCommitSha {
                    AppStatusBadge(label: sha, monospaced: true)
                }
                Spacer()
            }
            if review.hasPostedReview { ReviewPostedBadge(review: review) }
            Text(review.prTitle)
                .font(AppTypography.font(.body))
                .lineLimit(2)
            HStack {
                Text(review.author)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(review.reviewedAt, format: .dateTime.day().month(.abbreviated).year())
                    .fixedSize()
            }
            .font(AppTypography.font(.caption))
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        // The repository is in the label because the row shows it as a badge, which a screen
        // reader otherwise announces as a bare word next to the number. The fate, when known, is
        // appended the same way so the tour (and a screen reader) can read it off the row.
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        var label = "Open reviewed pull request #\(review.prNumber) in \(review.repoPath)"
        label += ", \(ReviewStateIcon.label(for: review))"
        if review.hasPostedReview { label += ", Review posted to GitHub" }
        if let fate = review.fate {
            label += ", \(fate.state.label)"
        }
        if let conversation = review.conversation {
            label += ", \(conversation.commentCount) conversation comments"
        }
        return label
    }
}

private struct ReviewPostedBadge: View {
    let review: ReviewedPR

    var body: some View {
        AppStatusBadge(label: "Posted", systemImage: "paperplane.fill", tone: .success)
            .help("Review posted to GitHub · \(review.postedRecommendationIds.count) findings submitted")
            .accessibilityIdentifier("review-posted-\(review.id)")
    }
}

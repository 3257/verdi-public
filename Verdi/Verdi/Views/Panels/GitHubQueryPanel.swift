import SwiftUI

// MARK: - GitHub Query Panel

struct GitHubQueryPanel: View {
    @Bindable var viewModel: GitHubViewModel
    @Bindable var configStore: ConfigurationStore
    var savedQueryStore: SavedQueryStore?
    var reviewedPRStore: ReviewedPRStore?
    var onReviewedPRTapped: ((ReviewedPR) -> Void)?
    /// Set by the window: opens the PR in the detail column instead of a sheet, with the rows
    /// that pass the filters, which is what its previous and next buttons walk
    var onOpenPullRequest: ((WorkItem, [WorkItem]) -> Void)?
    /// The PR the detail column is showing, so the list lights the same row
    var openItemID: String?
    var isAllPRsBrowser = false

    @State private var windowStateStore = WindowStateStore.shared
    /// Which saved query owns the list filters, so each query keeps its own search and repository.
    let filterScope: String
    let batchReviewQueue: BatchReviewQueue
    @State private var showBatchReviewProgress: Bool = false
    @State private var featureFlags = FeatureFlags.shared

    init(viewModel: GitHubViewModel, configStore: ConfigurationStore, savedQueryStore: SavedQueryStore? = nil, reviewedPRStore: ReviewedPRStore? = nil, batchReviewQueue: BatchReviewQueue = BatchReviewQueue(), isAllPRsBrowser: Bool = false, filterScope: String = "default", onOpenPullRequest: ((WorkItem, [WorkItem]) -> Void)? = nil, openItemID: String? = nil, onReviewedPRTapped: ((ReviewedPR) -> Void)? = nil) {
        self.filterScope = filterScope
        self.viewModel = viewModel
        self.configStore = configStore
        self.savedQueryStore = savedQueryStore
        self.reviewedPRStore = reviewedPRStore
        self.batchReviewQueue = batchReviewQueue
        self.isAllPRsBrowser = isAllPRsBrowser
        self.onOpenPullRequest = onOpenPullRequest
        self.openItemID = openItemID
        self.onReviewedPRTapped = onReviewedPRTapped
    }

    private var isControlsCollapsed: Bool { windowStateStore.queryControlsCollapsed }

    /// The list's own filters, read from the window store so they return after relaunch.
    private var searchText: String { windowStateStore.searchText(scope: filterScope) }
    private var storedRepoFilter: String { windowStateStore.repositoryFilter(scope: filterScope) }

    private var filteredResults: [WorkItem] {
        PRListFilter.workItems(viewModel.results, search: searchText, repoPath: storedRepoFilter.isEmpty ? nil : storedRepoFilter)
    }

    /// Compact summary of current query settings
    private var querySummary: String {
        var parts: [String] = []
        if isAllPRsBrowser { parts.append("All PRs") }
        if featureFlags.ticketPrefixQueryFilterEnabled, !viewModel.ticketPrefix.isEmpty {
            parts.append(viewModel.ticketPrefix)
        }
        // Show actual state names
        if viewModel.prStates.isEmpty {
            parts.append("All")
        } else {
            let stateNames = viewModel.prStates.map { $0.rawValue }.sorted().joined(separator: ", ")
            parts.append(stateNames)
        }
        if !isAllPRsBrowser {
            parts.append("\(viewModel.timeValue) \(viewModel.timeUnit.rawValue)")
        }
        if viewModel.involvement != .any {
            parts.append(viewModel.involvement.rawValue)
        }
        if featureFlags.teamQueryFilterEnabled, !viewModel.requestedTeamPaths.isEmpty {
            let teams = viewModel.requestedTeamPaths
                .map { $0.split(separator: "/").last.map(String.init) ?? $0 }
                .sorted()
            parts.append(teams.count == 1 ? teams[0] : "\(teams.count) teams")
        }
        return parts.joined(separator: " • ")
    }

    private var queryControlsIdealHeight: CGFloat {
        viewModel.involvement == .team ? 360 : 300
    }

    var body: some View {
        VSplitView {
            VStack(spacing: 0) {
            // Header bar - always visible
            HStack(alignment: .center) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        windowStateStore.setQueryControlsCollapsed(!isControlsCollapsed)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isControlsCollapsed ? "chevron.right" : "chevron.down")
                            .font(AppTypography.font(.caption))
                            .rotationEffect(.degrees(isControlsCollapsed ? 0 : 0))
                        Text(querySummary)
                            .font(AppTypography.font(.callout))
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
                    .padding(.trailing, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isControlsCollapsed ? "Expand query controls" : "Collapse query controls")
                .accessibilityIdentifier("query-controls-toggle")
                .frame(minWidth: 120, alignment: .leading)

                Spacer(minLength: 8)

                // Show refresh/timestamp in header only when collapsed
                // (when expanded, it appears at the bottom of the controls)
                if isControlsCollapsed {
                    if viewModel.isLoading && viewModel.results.isEmpty {
                        AppLoadingStatus()
                    } else if viewModel.hasCachedResults {
                        ExpandableIconButton("Refresh", systemImage: "arrow.clockwise", isPrimary: true) {
                            viewModel.startQueryTask { await viewModel.executeQuery() }
                        }
                    } else {
                        ExpandableIconButton("Search", systemImage: "magnifyingglass", isPrimary: true) {
                            viewModel.startQueryTask { await viewModel.executeQuery() }
                        }
                    }

                    if let timeAgo = viewModel.lastFetchedTimeAgo {
                        Text("Fetched \(timeAgo)")
                            .foregroundStyle(.tertiary)
                            .font(AppTypography.font(.caption2))
                            .lineLimit(1)
                    }

                }

                // Shown of fetched, in the same place every other list carries it
                if !viewModel.results.isEmpty {
                    Text("\(filteredResults.count) of \(viewModel.results.count)")
                        .foregroundStyle(.secondary)
                        .font(AppTypography.font(.caption))
                        .lineLimit(1)
                }
            }
            .padding()

            // Collapsible query controls
            if !isControlsCollapsed {
                Divider()

                // A long form must scroll instead of imposing its intrinsic height on the
                // whole NavigationSplitView (which otherwise extends beyond the window).
                ScrollView {
                VStack(spacing: 16) {
                    // Show saved query header if active
                    if let savedQuery = viewModel.activeSavedQuery {
                        GitHubSavedQueryHeaderCompact(
                            query: savedQuery,
                            isModified: viewModel.isModifiedFromSaved,
                            onUpdate: {
                                let stored = savedQueryStore?.gitHubQuery(withId: savedQuery.id)
                                if let updated = viewModel.buildUpdatedSavedQuery(base: stored) {
                                    savedQueryStore?.update(updated)
                                    let applied = savedQueryStore?.gitHubQuery(withId: updated.id) ?? updated
                                    viewModel.startQueryTask {
                                        if !(await viewModel.applySavedQuery(applied)) {
                                            await viewModel.executeQuery()
                                        }
                                    }
                                }
                            },
                            onRevert: {
                                let stored = savedQueryStore?.gitHubQuery(withId: savedQuery.id) ?? savedQuery
                                viewModel.startQueryTask {
                                    if !(await viewModel.applySavedQuery(stored)) {
                                        await viewModel.executeQuery()
                                    }
                                }
                            }
                        )
                        Divider()
                    }

                    GitHubQueryInputView(
                        viewModel: viewModel,
                        configStore: configStore,
                        showTimeRange: !isAllPRsBrowser,
                        showTicketPrefix: !isAllPRsBrowser
                    )
                }
                .padding()
                }
                .frame(minHeight: 0, maxHeight: .infinity)
                .animation(.easeInOut(duration: 0.2), value: viewModel.involvement)
            }
            }
            // Collapsed, the pane is only as tall as its header, so the results take the space
            // the form gave up; before, the split kept the form's height and left it blank.
            // Expanded, the minimum makes the split open the pane again.
            .frame(
                minHeight: isControlsCollapsed ? 56 : 200,
                idealHeight: isControlsCollapsed ? nil : queryControlsIdealHeight + 64,
                maxHeight: isControlsCollapsed ? nil : .infinity,
                alignment: .top
            )
            .fixedSize(horizontal: false, vertical: isControlsCollapsed)

            // The native divider lets users give more vertical space to the query form or the
            // independently scrolling PR results as needed.
            WorkItemResultsView(
                results: viewModel.results,
                isLoading: viewModel.isLoading,
                isLoadingMore: viewModel.isLoadingMore,
                canLoadMore: viewModel.canLoadMore,
                errorMessage: viewModel.errorMessage,
                searchText: windowStateStore.searchTextBinding(scope: filterScope),
                repoFilter: Binding(
                    get: { storedRepoFilter.isEmpty ? nil : storedRepoFilter },
                    set: { windowStateStore.setRepositoryFilter($0 ?? "", scope: filterScope) }
                ),
                openItemID: openItemID,
                onItemSelected: { item in
                    guard let index = viewModel.results.firstIndex(where: { $0.selectionIdentity == item.selectionIdentity }) else {
                        return
                    }
                    viewModel.selectedIndex = index
                    // The window opens it on the right; the sheet is the fallback for a panel
                    // that has no detail column to open into.
                    if let onOpenPullRequest {
                        onOpenPullRequest(item, filteredResults)
                    } else {
                        viewModel.showDetail = true
                    }
                },
                onLoadMore: {
                    Task { await viewModel.loadMore() }
                },
                reviewedPRStore: reviewedPRStore,
                onReviewedPRTapped: onReviewedPRTapped,
                onBatchReviewRequested: { items, request in
                    handleBatchReview(items, request: request)
                }
            )
            .frame(minHeight: 100)
        }
        // Only when this panel has no detail column to open into, which is not the main window
        .sheet(isPresented: $viewModel.showDetail) {
            if viewModel.results.indices.contains(viewModel.selectedIndex) {
                WorkItemDetailView(
                    item: viewModel.results[viewModel.selectedIndex],
                    reviewedPRStore: reviewedPRStore,
                    isSheet: true
                )
            }
        }
        .sheet(isPresented: $showBatchReviewProgress) {
            if let store = reviewedPRStore {
                BatchReviewProgressView(
                    queue: batchReviewQueue,
                    store: store,
                    onReviewTapped: onReviewedPRTapped
                )
            }
        }
        .background {
            // Hidden button for Cmd+E keyboard shortcut to toggle collapse
            Button("") {
                withAnimation(.easeInOut(duration: 0.2)) {
                    windowStateStore.setQueryControlsCollapsed(!isControlsCollapsed)
                }
            }
            .keyboardShortcut("e", modifiers: .command)
            .opacity(0)
        }
    }

    // MARK: - Batch Review

    private func handleBatchReview(_ items: [WorkItem], request: ReviewRequest = .default) {
        guard let store = reviewedPRStore, !items.isEmpty else { return }

        // Enqueue items for batch review, under the preset the button offered
        batchReviewQueue.enqueue(items, store: store, presetId: request.presetId)

        // Show progress sheet
        showBatchReviewProgress = true
    }
}

// MARK: - GitHub Saved Query Header Compact

struct GitHubSavedQueryHeaderCompact: View {
    let query: SavedGitHubQuery
    let isModified: Bool
    let onUpdate: () -> Void
    let onRevert: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Row 1: Icon + Title
            HStack {
                Image(systemName: query.icon)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(query.resolvedIconAccessibilityLabel)
                Text(query.name)
                    .font(AppTypography.font(.headline))
                Spacer()
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("saved-query-heading")
            .accessibilityValue(query.name)

            // Row 2: Badges + Buttons (only shown when modified)
            if isModified {
                HStack(spacing: 8) {
                    Text("Modified")
                        .font(AppTypography.font(.caption))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.appModified.opacity(0.2))
                        .foregroundStyle(Color.appModified)
                        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.compact, style: .continuous))

                    Spacer()

                    // Labelled: the row has room, and the two arrows alone did not say which
                    // one discards the changes and which one saves them.
                    ExpandableIconButton("Revert", systemImage: "arrow.uturn.backward", showsLabel: true) {
                        onRevert()
                    }
                    ExpandableIconButton("Update Query", systemImage: "square.and.arrow.down", isPrimary: true,
                                         showsLabel: true) {
                        onUpdate()
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}

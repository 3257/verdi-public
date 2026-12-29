import SwiftUI
import AppKit
import SessionReplayKit

// MARK: - Work Item Results List

struct WorkItemResultsView: View {
    let results: [WorkItem]
    let isLoading: Bool
    let isLoadingMore: Bool
    let canLoadMore: Bool
    let errorMessage: String?
    let onItemSelected: (WorkItem) -> Void
    var onItemAppeared: ((WorkItem) -> Void)?
    var onLoadMore: (() -> Void)?
    var reviewedPRStore: ReviewedPRStore?
    var onReviewedPRTapped: ((ReviewedPR) -> Void)?
    var onBatchReviewRequested: (([WorkItem], ReviewRequest) -> Void)?
    /// Owned by the panel, which shows how many rows pass it
    @Binding var searchText: String
    @Binding var repoFilter: String?
    /// The PR the detail column is showing, so the lit row follows it however it got there:
    /// a click here, or the previous and next buttons over on the detail itself.
    var openItemID: String?

    private var featureFlags = FeatureFlags.shared

    @State private var isSelectionMode: Bool = false
    @State private var selectedItemIDs: Set<String> = []

    /// Rows passing the search field and the repository menu
    private var filteredResults: [WorkItem] {
        PRListFilter.workItems(results, search: searchText, repoPath: repoFilter)
    }

    /// Selecting a row is opening it. The value comes from the detail column and the setter sends
    /// it straight back there, so the two can never drift apart.
    private var listSelection: Binding<String?> {
        Binding(
            get: { openItemID },
            set: { id in
                guard let id, id != openItemID,
                      let item = filteredResults.first(where: { $0.selectionIdentity == id }) else { return }
                onItemSelected(item)
            }
        )
    }

    /// Get selected work items
    private var selectedItems: [WorkItem] {
        results.filter { selectedItemIDs.contains($0.selectionIdentity) }
    }

    /// Check if an item is selected
    private func isSelected(_ item: WorkItem) -> Bool {
        selectedItemIDs.contains(item.selectionIdentity)
    }

    /// Toggle selection for an item
    private func toggleSelection(_ item: WorkItem) {
        if selectedItemIDs.contains(item.selectionIdentity) {
            selectedItemIDs.remove(item.selectionIdentity)
        } else {
            selectedItemIDs.insert(item.selectionIdentity)
        }
    }

    /// Select all filtered items
    private func selectAll() {
        for item in filteredResults {
            selectedItemIDs.insert(item.selectionIdentity)
        }
    }

    /// Deselect all items
    private func deselectAll() {
        selectedItemIDs.removeAll()
    }

    /// Check if batch review is available (has GitHub PRs)
    private var hasBatchReviewableItems: Bool {
        results.contains { (item: WorkItem) -> Bool in
            item.source == .github && item.repoPath != nil
        }
    }

    private var searchFilterBar: some View {
        PRListFilterBar(
            searchText: $searchText,
            repoPath: $repoFilter,
            repoPaths: results.compactMap(\.repoPath),
            placeholder: "Search PRs…",
            accessibilityPrefix: "all-prs"
        ) {
            if hasBatchReviewableItems && onBatchReviewRequested != nil && featureFlags.batchPRReviewEnabled {
                ExpandableIconButton(
                    isSelectionMode ? "Done" : "Select",
                    systemImage: isSelectionMode ? "checkmark.circle.fill" : "checkmark.circle",
                    accessibilityIdentifier: "all-prs-selection-mode-toggle"
                ) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isSelectionMode.toggle()
                        if !isSelectionMode {
                            selectedItemIDs.removeAll()
                        }
                    }
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    init(
        results: [WorkItem],
        isLoading: Bool,
        isLoadingMore: Bool = false,
        canLoadMore: Bool = false,
        errorMessage: String?,
        searchText: Binding<String>,
        repoFilter: Binding<String?>,
        openItemID: String? = nil,
        onItemSelected: @escaping (WorkItem) -> Void,
        onItemAppeared: ((WorkItem) -> Void)? = nil,
        onLoadMore: (() -> Void)? = nil,
        reviewedPRStore: ReviewedPRStore? = nil,
        onReviewedPRTapped: ((ReviewedPR) -> Void)? = nil,
        onBatchReviewRequested: (([WorkItem], ReviewRequest) -> Void)? = nil
    ) {
        _searchText = searchText
        _repoFilter = repoFilter
        self.openItemID = openItemID
        self.results = results
        self.isLoading = isLoading
        self.isLoadingMore = isLoadingMore
        self.canLoadMore = canLoadMore
        self.errorMessage = errorMessage
        self.onItemSelected = onItemSelected
        self.onItemAppeared = onItemAppeared
        self.onLoadMore = onLoadMore
        self.reviewedPRStore = reviewedPRStore
        self.onReviewedPRTapped = onReviewedPRTapped
        self.onBatchReviewRequested = onBatchReviewRequested
    }

    /// Review state for every visible row, gathered in one pass instead of once per row
    private var reviewLookup: WorkItemReviewLookup {
        WorkItemReviewLookup(
            items: filteredResults,
            reviewedPRs: reviewedPRStore?.reviewedPRs ?? [],
            reviewActivity: reviewedPRStore?.reviewActivity ?? [:],
            identity: { GitHubIdentityStore.current(repoPath: $0) }
        )
    }

    var body: some View {
                let lookup = reviewLookup
                VStack(spacing: 0) {
                    // One bar in every state. Moving it into the list once rows appear, and out
                    // again when a search empties them, took the focus from the search field.
                    searchFilterBar
                    Divider()

                    if isLoading && results.isEmpty {
                        ProgressView("Searching...")
                            .accessibilityIdentifier("loading-status")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if results.isEmpty {
                        ContentUnavailableView(
                            "No Pull Requests to Show",
                            systemImage: "magnifyingglass",
                            description: Text("Run the search above, or widen the filters.")
                        )
                    } else if filteredResults.isEmpty {
                        ContentUnavailableView(
                            "No Matching Results",
                            systemImage: "magnifyingglass",
                            description: Text("Try a different search term")
                        )
                    } else {
                        ZStack(alignment: .bottom) {
                            // Selecting is opening: the row stays lit while its PR is on the
                            // right. In selection mode the click ticks rows instead, so the
                            // highlight would compete with the checkboxes.
                            List(selection: listSelection) {
                                ForEach(filteredResults, id: \.selectionIdentity) { item in
                                    HStack(spacing: 12) {
                                        // Selection checkbox (only in selection mode)
                                        if isSelectionMode {
                                            Button {
                                                toggleSelection(item)
                                            } label: {
                                                Image(systemName: isSelected(item) ? "checkmark.circle.fill" : "circle")
                                                    .font(AppTypography.font(.title2))
                                                    .foregroundStyle(isSelected(item) ? Color.appSelection : .secondary)
                                            }
                                            .buttonStyle(.plain)
                                            .accessibilityLabel("Select \(item.id) \(item.title)")
                                            .accessibilityValue(isSelected(item) ? "Selected" : "Not selected")
                                        }

                                        WorkItemRow(item: item, status: lookup.status(for: item),
                                                    reviewedPRStore: reviewedPRStore,
                                                    onReviewedPRTapped: onReviewedPRTapped)
                                    }
                                    .tag(item.selectionIdentity)
                                    .contentShape(Rectangle())
                                    // Attached only while ticking rows. A tap gesture swallows the
                                    // click whatever its body does, and the list would never see a
                                    // selection.
                                    .modifier(TickRowOnTap(isActive: isSelectionMode) { toggleSelection(item) })
                                    .listRowBackground(
                                        isSelectionMode && isSelected(item)
                                            ? Color.appSelection.opacity(0.1)
                                            : Color.clear
                                    )
                                    .contextMenu {
                                        Button("View Details") {
                                            onItemSelected(item)
                                        }
                                        Button("Open in Browser") {
                                            NSWorkspace.shared.open(item.url)
                                        }

                                        // GitHub PR specific actions
                                        if item.source == .github, let repoPath = item.repoPath {
                                            let prNumber = item.id.replacingOccurrences(of: "#", with: "")

                                            Divider()

                                            // PR Review action (only when prReviewEnabled)
                                            if let store = reviewedPRStore, featureFlags.prReviewEnabled {
                                                ReviewPresetMenuItems(
                                                    action: "Review",
                                                    systemImage: ReviewActionSymbols.fullReview,
                                                    repoPath: repoPath
                                                ) { request in
                                                    HeadlessPRReview.reviewPR(
                                                        prURL: item.url,
                                                        prNumber: prNumber,
                                                        prTitle: item.title,
                                                        author: item.author,
                                                        repoPath: repoPath,
                                                        store: store,
                                                        effortOverride: request.effort,
                                                        presetId: request.presetId
                                                    )
                                                }
                                            }

                                            Divider()

                                            Button {
                                                NSPasteboard.general.clearContents()
                                                NSPasteboard.general.setString(prNumber, forType: .string)
                                            } label: {
                                                Label("Copy PR Number", systemImage: "doc.on.doc")
                                            }
                                        }
                                    }
                                    .onAppear {
                                        onItemAppeared?(item)
                                    }
                                }

                                // Loading indicator or Load More button at bottom
                                if isLoadingMore {
                                    HStack {
                                        Spacer()
                                        ProgressView("Loading more...")
                                            .padding()
                                        Spacer()
                                    }
                                    .accessibilityIdentifier("all-prs-loading-more")
                                } else if canLoadMore {
                                    Button(action: {
                                        onLoadMore?()
                                    }) {
                                        HStack {
                                            Spacer()
                                            Label("Load More", systemImage: "arrow.down.circle")
                                                .padding()
                                            Spacer()
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(Color.appLink)
                                    .accessibilityIdentifier("all-prs-load-more")
                                }
                            }
                            .listStyle(.plain)
                            .selectionDisabled(isSelectionMode)

                            // Batch action bar (only in selection mode)
                            if isSelectionMode {
                                BatchActionBar(
                                    selectedCount: selectedItemIDs.count,
                                    totalCount: filteredResults.count,
                                    onSelectAll: selectAll,
                                    onDeselectAll: deselectAll,
                                    onBatchReview: { request in
                                        let itemsToReview = selectedItems.filter { $0.source == .github && $0.repoPath != nil }
                                        onBatchReviewRequested?(itemsToReview, request)
                                        // Exit selection mode after triggering batch review
                                        withAnimation {
                                            isSelectionMode = false
                                            selectedItemIDs.removeAll()
                                        }
                                    }
                                )
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                            }
                        }
                    }
                }
    }
}

// MARK: - Batch Action Bar

/// Action bar shown when in selection mode
struct BatchActionBar: View {
    let selectedCount: Int
    let totalCount: Int
    let onSelectAll: () -> Void
    let onDeselectAll: () -> Void
    let onBatchReview: (ReviewRequest) -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text("\(selectedCount) selected")
                .font(AppTypography.font(.callout))
                .fontWeight(.medium)

            Spacer()

            if selectedCount < totalCount {
                ExpandableIconButton("Select All", systemImage: "checkmark.circle") {
                    onSelectAll()
                }
            }

            if selectedCount > 0 {
                ExpandableIconButton("Deselect", systemImage: "circle") {
                    onDeselectAll()
                }
            }

            // Same button and the same preset menu as a single review
            ReviewActionButton(title: "Review Selected", systemImage: ReviewActionSymbols.fullReview, isPrimary: true) { request in
                onBatchReview(request)
            }
            .disabled(selectedCount == 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial)
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundStyle(Color.appSeparator),
            alignment: .top
        )
    }
}

/// Adds the tap that ticks a row, and only while that is what a click means
private struct TickRowOnTap: ViewModifier {
    let isActive: Bool
    let tick: () -> Void

    func body(content: Content) -> some View {
        if isActive {
            content.onTapGesture(count: 1, perform: tick)
        } else {
            content
        }
    }
}

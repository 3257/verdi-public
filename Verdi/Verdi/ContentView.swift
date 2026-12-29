import AppKit
import SwiftUI
import SessionReplayKit

struct ContentView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var gitHubViewModel = GitHubViewModel()
    @State private var savedQueryStore = SavedQueryStore.shared
    @State private var reviewedPRStore = ReviewedPRStore.shared
    @State private var batchReviewQueue = BatchReviewQueue.shared
    @State private var watcher = PRWatcher.shared
    @State private var browsingState = BrowsingStateStore.shared
    private var configStore = ConfigurationStore.shared
    @State private var windowStateStore = WindowStateStore.shared
    @State private var selection: SidebarSelection?
    @State private var windowNavigator = WindowNavigator()
    @State private var launchScreen: FirstRunLaunchScreen = .loading
    @State private var showFirstReviewHint = false
    /// The saved-query restore in flight. Form changes it makes are not saved as drafts.
    @State private var browsingQueryRestore: UUID?
    /// Every main window runs `prepareLaunch`; the recovery offer belongs to the app launch
    private static var didOfferInterruptedRecovery = false
    /// Use the shared credential store provider - configured in onAppear
    private var credentialStore: CredentialStoreProtocol { CredentialStoreProvider.shared }
    private var columnVisibility: NavigationSplitViewVisibility {
        windowStateStore.columnVisibility
    }
    private var columnVisibilityBinding: Binding<NavigationSplitViewVisibility> {
        windowStateStore.columnVisibilityBinding
    }

    // Feature flags for toolbar visibility
    @State private var featureFlags = FeatureFlags.shared

    // Sheet state for new query creation from toolbar
    /// The one sheet this window can show. Two `.sheet` modifiers on the same view collide on
    /// macOS, and a sheet whose content resolves to nothing leaves the window blank, so the value
    /// carries what it needs to draw and only one can be set.
    @State private var presentedSheet: MainWindowSheet?
    @State private var clipboardReviewAction = ReviewClipboardAction()
    @State private var openPaletteAction = OpenCommandPaletteAction()
    @AppStorage(LayoutOptions.commandPaletteKey) private var commandPaletteEnabled = false
    @AppStorage(LayoutOptions.windowKey) private var windowLayout = WindowLayout.threeColumns
    @FocusedValue(\.findingActions) private var findingActions
    @FocusedValue(\.reviewPaletteActions) private var reviewPaletteActions
    /// What the open palette offers, gathered when it opens so the review's actions are still known
    @State private var paletteItems: [CommandPaletteItem] = []
    /// A PR pasted into the palette that already has a review, waiting for open-or-review-again
    @State private var pastedPRReview: ReviewedPR?
    @State private var pastedPRError: String?

    var body: some View {
        Group {
            switch launchScreen {
            case .loading:
                ProgressView("Loading Verdi…")
                    .frame(minWidth: 520, minHeight: 420)
            case .setup:
                ContentUnavailableView(
                    "Get started with Verdi",
                    systemImage: "sparkles",
                    description: Text("Finish setup in the separate window to open the PR browser.")
                )
                .frame(minWidth: 620, minHeight: 560)
            case .app:
                appShell
            }
        }
        .onAppear(perform: prepareLaunch)
        .onReceive(NotificationCenter.default.publisher(for: .firstRunSetupClosed)) { _ in
            if case .setup = launchScreen { finishFirstRunSetup() }
        }
    }

    private var appShell: some View {
            NavigationSplitView(columnVisibility: columnVisibilityBinding) {
            // Left sidebar: saved queries and reviews
            AppSidebarView(
                selection: $selection,
                configStore: configStore,
                savedQueryStore: savedQueryStore,
                reviewedPRStore: reviewedPRStore,
                batchReviewQueue: batchReviewQueue
            )
                .padding(.top, 8)
                .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 360)
                .modifier(AppPaletteSurface())
        } content: {
            // Middle panel: query input, reviewed list, in-progress or activity
            middlePanel
                .modifier(ColumnWidthGuard())
                .padding(.top, 8)
                .modifier(AppPaletteSurface())
                .navigationSplitViewColumnWidth(min: 360, ideal: 480, max: 680)
        } detail: {
            // Right panel: Summary view
            detailPanel
                .modifier(ColumnWidthGuard())
                .padding(.top, 8)
                .modifier(AppPaletteSurface())
                .navigationSplitViewColumnWidth(min: 400, ideal: 500)
                .background(NavigationSplitAutosaveBridge())
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                // New query button (shown when sidebar hidden)
                if columnVisibility != .all && featureFlags.githubEnabled && windowLayout == .threeColumns {
                    Button {
                        presentedSheet = .newQuery
                    } label: {
                        Image(systemName: "plus")
                    }
                    .help("New PR Query")
                    .accessibilityLabel("New PR Query")
                }
            }

            // Query selector dropdown on right (replaces system sidebar toggle). The two-column
            // layout puts it over the list instead.
            if columnVisibility != .all && windowLayout == .threeColumns {
                ToolbarItem(placement: .primaryAction) {
                    TabBarView(
                        selection: $selection,
                        savedQueries: savedQueryStore.savedQueries,
                        reviewedPRCount: reviewedPRStore.reviewedPRs.count
                    )
                }
            }
            }
            // One sheet for the window: the value carries its content, so it is never empty
            .sheet(item: $presentedSheet) { sheet in
            switch sheet {
            case .newQuery:
                GitHubQueryEditorSheet(mode: .create, onSave: { query in
                    savedQueryStore.add(query)
                }, configStore: configStore)
            case .digest(let digest):
                WatcherDigestSheet(
                    digest: digest,
                    onOpenReview: { reviewId in
                        if let review = reviewedPRStore.review(withId: reviewId) { selection = .reviewedPR(review) }
                    },
                    onDismiss: { presentedSheet = nil }
                )
            case .commandPalette:
                CommandPaletteView(items: paletteItems, itemForQuery: pastedPullRequestItem)
            case .clipboardReview(let session):
                ClipboardReviewSheet(
                    session: session,
                    onStart: { reviews in
                        presentedSheet = nil
                        batchReviewQueue.enqueue(reviews: reviews, store: reviewedPRStore)
                        selection = .reviewsInProgress
                    },
                    onCancel: { presentedSheet = nil }
                )
            }
            }
            .focusedSceneValue(\.reviewClipboardPRs, clipboardReviewAction.updating { reviewClipboardPRs() })
            .focusedSceneValue(\.openCommandPalette,
                               commandPaletteEnabled ? openPaletteAction.updating { openCommandPalette() } : nil)
            .modifier(PastedPullRequestAlerts(review: $pastedPRReview, error: $pastedPRError,
                                              onOpen: { selection = .reviewedPR($0) },
                                              onReviewAgain: reviewPastedPRAgain))
            .onChange(of: presentedSheet) { previous, current in
            // Closing the digest is what marks its items as seen, however it was closed
            if case .digest = previous, current == nil { watcher.dismissDigest() }
            // Lookups for a clipboard review stop once its sheet has gone, however it went
            if case .clipboardReview(let session) = previous, current != previous { session.cancel() }
            }
            .onChange(of: watcher.showDigest) { _, shouldShow in
            // The watcher asks; the window decides, and never opens a second sheet over the first
            guard shouldShow, let digest = watcher.digest, !digest.isEmpty else { return }
            guard presentedSheet == nil else {
                watcher.showDigest = false   // it will be offered again on the next check
                return
            }
            presentedSheet = .digest(digest)
            }
            .onChange(of: selection) { _, newSelection in
            // A different list empties the detail column, unless the selection names a review,
            // which the sidebar, the tab bar and a notification tap can all do.
            windowNavigator.handleSelectionChange(newSelection)
            // A restore pushes the entry it just landed on, which `push` drops as a duplicate
            if let newSelection {
                windowNavigator.push(AppLocation(newSelection, detail: windowNavigator.detailRoute))
            }
            browsingState.save(destination: browsingDestination(for: newSelection))
            handleSelectionChange(newSelection)

            // Track navigation in session recorder
            trackSelectionChange(newSelection)
            }
            .onChange(of: currentBrowsingQueryDraft) { _, draft in
                guard browsingQueryRestore == nil else { return }
                guard let draft, let query = gitHubViewModel.activeSavedQuery else { return }
                browsingState.save(queryDraft: draft, for: query.id)
            }
            .onChange(of: selectedStoredGitHubQuery) { _, stored in
                // An edit elsewhere (the sidebar's editor) changed the open query
                guard let stored, let active = gitHubViewModel.activeSavedQuery, active.id == stored.id,
                      SavedGitHubQuery.differsIgnoringTimestamp(stored, active) else { return }
                guard SavedGitHubQuery.changesResults(stored, comparedTo: active) else {
                    // A rename or reminder change; the form and its unsaved edits stay as they are
                    gitHubViewModel.activeSavedQuery = stored
                    return
                }
                let viewModel = gitHubViewModel
                viewModel.startQueryTask {
                    if !(await viewModel.applySavedQuery(stored)) {
                        await viewModel.executeQuery()
                    }
                }
            }
            .onChange(of: windowNavigator.detailRoute) { _, _ in
            // Opening something on the right is a navigation of its own, so Back undoes it
            guard let selection else { return }
            windowNavigator.detailRouteChanged(selection: selection)
            }
            .onReceive(NotificationCenter.default.publisher(for: .notificationTapped)) { notification in
                handleNotificationTap(notification)
            }
            .onAppear { if windowLayout == .twoColumns { applyWindowLayout(.twoColumns) } }
            .onChange(of: windowLayout) { _, layout in applyWindowLayout(layout) }
        // Keep enough horizontal room for the sidebar, query controls, and detail pane
        // to remain readable instead of collapsing into clipped labels.
        .frame(minWidth: 1200, minHeight: 650)
        .task(id: AutomaticReviewExports.shared.revision) {
            await AutomaticReviewExports.shared.drain()
        }
    }

    private func prepareLaunch() {
        configStore.load()

        let defaults = UserDefaults.standard
        let hasExistingSetup = !configStore.repositories.isEmpty
            || !reviewedPRStore.reviewedPRs.isEmpty
            || !savedQueryStore.savedQueries.isEmpty
            || defaults.string(forKey: PRReviewProviderSettings.selectedProviderKey) != nil
        let shouldShowSetup = FirstRunOnboardingDecision.shouldPresent(
            hasBeenEvaluated: defaults.bool(forKey: "onboarding.firstRunEvaluated"),
            hasExistingSetup: hasExistingSetup
        )
        defaults.set(true, forKey: "onboarding.firstRunEvaluated")
        launchScreen = shouldShowSetup ? .setup : .app
        if shouldShowSetup {
            Task { @MainActor in openWindow(id: FirstRunSetupWindow.windowID) }
        }

        Task { await SessionRecorder.shared.updateScreen(AppScreen.dashboard) }
        PRWatcher.shared.configure(store: reviewedPRStore)

        let clones = configStore.repositories.compactMap { repo in
            repo.resolvedClone.map { (clonePath: $0.path.path, repoPath: repo.repoPath) }
        }
        Task {
            if !clones.isEmpty {
                let result = await ReviewWorktreePool.shared.unlockStaleLocks(in: clones)
                if result.unlocked > 0 {
                    await SessionRecorder.shared.recordAIStart(provider: "worktrees", operation: "Unlocked \(result.unlocked) stale worktree slot(s) across \(result.repositories) repositories")
                }
            }
            await PRWatcher.shared.restorePersistedQueue()
            if PRWatchSettings.enabled { PRWatcher.shared.start() }
            await offerInterruptedReviewRecovery()
            // After the offer: a resumed review is then running, and its PR, if it was also
            // waiting in the queue, is skipped as already running instead of reviewed twice
            batchReviewQueue.restore(store: reviewedPRStore)
        }
        Task.detached(priority: .utility) {
            let removed = HeadlessPRReview.sweepStaleStagingFolders()
            if removed > 0 {
                await SessionRecorder.shared.recordAIStart(provider: "staging", operation: "Swept \(removed) stale review staging folder\(removed == 1 ? "" : "s")")
            }
        }
        gitHubViewModel.setConfigStore(configStore)
        if !shouldShowSetup, selection == nil {
            if let restored = restoreBrowsingSelection() {
                selection = restored
            } else if featureFlags.githubEnabled {
                selection = .savedQuery(makeAllPRsSavedQuery())
            }
        }
#if FIXTURE_RUNTIME
        // Fixture startup sets selection before SwiftUI delivers its first onChange. Apply the
        // seeded query before fetching; running the ViewModel's defaults here creates empty lists.
        if fixtureContext?.isActive == true, case .savedQuery(let query) = selection {
            handleSavedQuerySelection(query)
        }
#endif
        checkPendingNotificationAction()
    }

    // MARK: - Sheets

    /// What the main window can present. Carries its content so the sheet body is never empty.
    enum MainWindowSheet: Identifiable, Equatable {
        case newQuery
        case digest(WatcherDigest)
        case commandPalette
        case clipboardReview(ClipboardReviewSession)

        static func == (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case (.newQuery, .newQuery), (.commandPalette, .commandPalette): true
            case let (.digest(l), .digest(r)): l == r
            case let (.clipboardReview(l), .clipboardReview(r)): l === r
            default: false
            }
        }

        var id: String {
            switch self {
            case .newQuery: "newQuery"
            case .digest: "digest"
            case .commandPalette: "commandPalette"
            case .clipboardReview: "clipboardReview"
            }
        }
    }

    // MARK: - Window layout

    /// The two-column layout's way to every place the sidebar lists
    private var destinationMenu: some View {
        DestinationMenu(selection: $selection, savedQueries: savedQueryStore.savedQueries,
                        store: reviewedPRStore, watcher: watcher, batch: batchReviewQueue) {
            presentedSheet = .newQuery
        }
    }

    /// Two columns hide the sidebar; going back to three shows it again
    private func applyWindowLayout(_ layout: WindowLayout) {
        switch layout {
        case .twoColumns:
            if columnVisibility != .doubleColumn { windowStateStore.setColumnVisibility(.doubleColumn) }
        case .threeColumns:
            if columnVisibility != .all { windowStateStore.setColumnVisibility(.all) }
        }
    }

    // MARK: - Command palette

    private func openCommandPalette() {
        guard presentedSheet == nil else { return }
        paletteItems = commandPaletteItems
        presentedSheet = .commandPalette
    }

    private var commandPaletteItems: [CommandPaletteItem] {
        var items = CommandPalette.findingItems(findingActions)
        let clipboardLinks = ClipboardPullRequests.read()
        if !clipboardLinks.isEmpty {
            items.append(clipboardReviewItem(count: clipboardLinks.count) { reviewClipboardPRs() })
        }
        items += reviewPaletteActions?.items ?? []
        items.append(CommandPaletteItem(id: "go.reviewed", title: "Reviewed PRs", systemImage: "checkmark.seal",
                                        section: .goTo) { selection = .reviewedPRs })
        items.append(CommandPaletteItem(id: "go.progress", title: "In progress", systemImage: "hourglass",
                                        section: .goTo) { selection = .reviewsInProgress })
        items.append(CommandPaletteItem(id: "go.activity", title: "Activity", systemImage: "clock.arrow.circlepath",
                                        section: .goTo) { selection = .watcherActivity })
        for query in savedQueryStore.savedQueries {
            items.append(CommandPaletteItem(id: "go.query.\(query.id)", title: query.name, subtitle: "Saved query",
                                            systemImage: query.icon, section: .goTo) { selection = .savedQuery(query) })
        }
        for review in reviewedPRStore.reviewedPRs {
            items.append(CommandPaletteItem(
                id: "review.\(review.id)", title: review.prTitle,
                subtitle: "#\(review.prNumber) · \(review.repoPath) · \(review.author)",
                systemImage: "checkmark.seal", section: .reviews
            ) { selection = .reviewedPR(review) })
        }
        if featureFlags.githubEnabled {
            items.append(CommandPaletteItem(id: "app.new-query", title: "New PR Query…", systemImage: "plus",
                                            section: .app) { presentedSheet = .newQuery })
        }
        items.append(CommandPaletteItem(id: "app.settings", title: "Settings…", systemImage: "gearshape",
                                        shortcut: "⌘,", section: .app) { openSettings() })
        return items
    }

    /// A pasted PR link: review it, show its running review, or ask first when it has a review
    private func pastedPullRequestItem(_ text: String) -> CommandPaletteItem? {
        guard let link = PullRequestLink(text) else { return pastedPullRequestListItem(text) }
        let reviews = reviewedPRStore.reviewedPRs
        let repoPath = PastedPullRequest.repoPath(for: link, configured: configStore.repositories.map(\.repoPath),
                                                  reviews: reviews)
        let progress = reviewedPRStore.getReviewInProgress(prNumber: link.number, repoPath: repoPath)
        let isRunning = progress.map { !$0.isComplete && $0.error == nil } ?? false
        let state = PastedPullRequest.state(number: link.number, repoPath: repoPath, reviews: reviews,
                                            isRunning: isRunning)
        let providerName = PRReviewProviderManager.shared.provider(forRepoPath: repoPath).name
        return PastedPullRequest.item(number: link.number, repoPath: repoPath, state: state,
                                      providerName: providerName) {
            switch state {
            case .new: startPastedReview(link, repoPath: repoPath)
            case .running: selection = .reviewsInProgress
            case .reviewed(let review): pastedPRReview = review
            }
        }
    }

    /// Pasted text naming several PRs, or a paste whose links the field could not receive: a
    /// copied bullet list gives the field its titles only, so the clipboard's own links are read
    private func pastedPullRequestListItem(_ text: String) -> CommandPaletteItem? {
        let typed = PullRequestLinkExtractor.links(plainTexts: [text])
        let isPaste = text == NSPasteboard.general.string(forType: .string)
        let links = isPaste ? ClipboardPullRequests.read() : typed
        guard !links.isEmpty else { return nil }
        let ignored = isPaste ? ClipboardPullRequests.otherHostLinkCount()
            : PullRequestLinkExtractor.otherHostLinkCount(plainTexts: [text])
        return clipboardReviewItem(count: links.count) { presentClipboardReview(links, ignoredLinkCount: ignored) }
    }

    private func clipboardReviewItem(count: Int, perform: @escaping @MainActor () -> Void) -> CommandPaletteItem {
        CommandPaletteItem(
            id: "pull-request.batch", title: count == 1 ? "Review 1 PR from the Clipboard…" : "Review \(count) PRs from the Clipboard…",
            subtitle: "Choose which to review, then they run in the batch queue",
            systemImage: ReviewActionSymbols.fullReview, shortcut: "⇧⌘V", section: .pullRequest, perform: perform
        )
    }

    /// File → Review PRs from Clipboard…, the ⌘K item and a pasted list all end here
    private func reviewClipboardPRs() {
        let links = ClipboardPullRequests.read()
        let ignored = ClipboardPullRequests.otherHostLinkCount()
        guard !links.isEmpty else {
            pastedPRError = ignored > 0
                ? "The clipboard's pull request links are not on github.com, and Verdi reviews github.com only."
                : "The clipboard has no GitHub pull request links. Copy the list, links included, and try again."
            return
        }
        presentClipboardReview(links, ignoredLinkCount: ignored)
    }

    private func presentClipboardReview(_ links: [PullRequestLink], ignoredLinkCount: Int = 0) {
        let queued = Set(batchReviewQueue.queue.filter { !$0.status.isFinished }.map(\.id))
        let candidates = ClipboardReviewPlan.candidates(
            links: links,
            configured: configStore.repositories.map(\.repoPath),
            reviews: reviewedPRStore.reviewedPRs,
            isRunning: { ReviewProcessRegistry.shared.isRunning(prNumber: $0, repoPath: $1) },
            queuedIds: queued
        )
        let session = ClipboardReviewSession(candidates: candidates)
        session.ignoredLinkCount = ignoredLinkCount
        session.start()
        // The palette is itself the window's sheet; the next one opens once it has closed
        if presentedSheet == nil {
            presentedSheet = .clipboardReview(session)
        } else {
            presentedSheet = nil
            Task { @MainActor in presentedSheet = .clipboardReview(session) }
        }
    }

    /// A pasted link carries no title or author, so they come from GitHub before the review starts
    private func startPastedReview(_ link: PullRequestLink, repoPath: String) {
        Task {
            do {
                let summary = try await GitHubService.fetchPRSummary(prNumber: link.number, repoPath: repoPath)
                HeadlessPRReview.reviewPR(prURL: link.url, prNumber: link.number, prTitle: summary.title,
                                          author: summary.author, repoPath: repoPath, store: reviewedPRStore)
                selection = .reviewsInProgress
            } catch {
                pastedPRError = error.localizedDescription
            }
        }
    }

    /// A full review, as Re-review on the review screen runs it
    private func reviewPastedPRAgain(_ review: ReviewedPR) {
        HeadlessPRReview.reviewPR(prURL: review.prURL, prNumber: review.prNumber, prTitle: review.prTitle,
                                  author: review.author, repoPath: review.repoPath, store: reviewedPRStore)
        selection = .reviewsInProgress
    }

    // MARK: - Middle Panel

    @ViewBuilder
    private var middlePanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                Button(action: navigateBack) {
                    Image(systemName: "chevron.left")
                }
                .disabled(!windowNavigator.canGoBack)
                .accessibilityLabel("Back")
                .help("Back (⌘[)")
                .keyboardShortcut("[", modifiers: .command)

                Button(action: navigateForward) {
                    Image(systemName: "chevron.right")
                }
                .disabled(!windowNavigator.canGoForward)
                .accessibilityLabel("Forward")
                .help("Forward (⌘])")
                .keyboardShortcut("]", modifiers: .command)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .padding(.leading, 12)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("main-navigation-controls")

            if windowLayout == .twoColumns {
                destinationMenu
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            middlePanelContent
        }
    }

    @ViewBuilder
    private var middlePanelContent: some View {
        switch selection {
        case .savedQuery(let query):
            if configStore.repositories.isEmpty {
                noRepositoriesState
            } else {
                VStack(spacing: 0) {
                    if showFirstReviewHint {
                        ScrollView {
                            AppMessageBanner(
                                message: "Ready to review. Search for pull requests, open one and press Review.",
                                tone: .success,
                                actionTitle: "Got it",
                                action: { showFirstReviewHint = false }
                            )
                            .accessibilityIdentifier("browser-first-review-hint")
                        }
                        .frame(maxHeight: 88)
                        .padding(.horizontal, AppSpacing.section)
                        .padding(.top, AppSpacing.section)
                    }
                    GitHubQueryPanel(
                        viewModel: gitHubViewModel,
                        configStore: configStore,
                        savedQueryStore: savedQueryStore,
                        reviewedPRStore: reviewedPRStore,
                        batchReviewQueue: batchReviewQueue,
                        filterScope: query.id.uuidString,
                        onOpenPullRequest: { item, list in windowNavigator.openPullRequest(item, in: list) },
                        openItemID: windowNavigator.openPullRequestID
                    ) { review in
                        windowNavigator.open(.review(review))
                    }
                    .id(query.id)
                }
                .accessibilityIdentifier("browser-query-content")
            }
        case .reviewsInProgress:
            ReviewsInProgressPanel(
                store: reviewedPRStore,
                batchReviewQueue: batchReviewQueue,
                onOpen: { route, siblings in windowNavigator.open(route, within: siblings) },
                openDetail: windowNavigator.detailRoute
            )
        case .watcherActivity:
            // The journal stays in the middle; only the right column changes
            WatcherActivityPanel(
                store: reviewedPRStore,
                onOpen: { route, siblings in windowNavigator.open(route, within: siblings) },
                openDetail: windowNavigator.detailRoute
            )
        case .reviewedPRs:
            // When browsing or viewing reviewed PRs, show the list
            ReviewedPRsListPanel(
                store: reviewedPRStore,
                selectedReview: windowNavigator.selectedReviewFromList,
                onOpen: { review, siblings in windowNavigator.open(.review(review), within: siblings.map { .review($0) }) }
            )
        case .reviewedPR:
            // Specific review selected from sidebar — show the list with that review selected
            ReviewedPRsListPanel(
                store: reviewedPRStore,
                selectedReview: windowNavigator.selectedReviewFromList,
                onOpen: { review, siblings in windowNavigator.open(.review(review), within: siblings.map { .review($0) }) }
            )
        case nil:
            GitHubQueryPanel(viewModel: gitHubViewModel, configStore: configStore, savedQueryStore: savedQueryStore,
                             reviewedPRStore: reviewedPRStore, batchReviewQueue: batchReviewQueue,
                             onOpenPullRequest: { item, list in windowNavigator.openPullRequest(item, in: list) },
                             openItemID: windowNavigator.openPullRequestID) { review in
                windowNavigator.open(.review(review))
            }
        }
    }

    // MARK: - Detail Panel

    @ViewBuilder
    private var detailPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let position = windowNavigator.detailPosition {
                DetailNavigationBar(
                    position: position.index,
                    total: position.total,
                    goPrevious: { windowNavigator.stepDetail(by: -1) },
                    goNext: { windowNavigator.stepDetail(by: 1) }
                )
            }
            detailContent
                // Split-view children can otherwise report only their ideal content size. The
                // live progress view contains a scroll view, so let the detail host establish
                // the full column bounds before that scroll view is measured.
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            // Keyboard equivalents for the same two steps
            Button("") { stepDetailFromKeyboard(by: -1, textAction: #selector(NSResponder.moveWordLeft(_:))) }
                .keyboardShortcut(.leftArrow, modifiers: .option)
                .hidden()
            Button("") { stepDetailFromKeyboard(by: 1, textAction: #selector(NSResponder.moveWordRight(_:))) }
                .keyboardShortcut(.rightArrow, modifiers: .option)
                .hidden()
        }
    }

    /// ⌥← and ⌥→ move by word in text. A key equivalent reaches these buttons before the text
    /// view sees the key, so while text has focus the move is handed back to the text.
    private func stepDetailFromKeyboard(by offset: Int, textAction: Selector) {
        let responder = NSApp.keyWindow?.firstResponder
        if WindowNavigator.keyBelongsToText(responder) {
            NSApp.sendAction(textAction, to: responder, from: nil)
        } else {
            windowNavigator.stepDetail(by: offset)
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch windowNavigator.detailRoute {
        case .review(let review):
            // One view per review. Without this, SwiftUI reuses the same instance for the next
            // review you select and its @State comes along: the previous PR's content, tab, scroll
            // position and in-flight posting indicator all leak into the new one.
            PRReviewView(review: review, store: reviewedPRStore)
                .id(review.id)
        case .pullRequest(let item):
            WorkItemDetailView(
                item: item,
                reviewedPRStore: reviewedPRStore,
                onOpenReview: { windowNavigator.open(.review($0), within: windowNavigator.detailSiblings) }
            )
                .id(item.selectionIdentity)
        case .reviewProgress(let prNumber, let repoPath):
            ReviewProgressDetail(prNumber: prNumber, repoPath: repoPath, store: reviewedPRStore)
        case nil:
            AppEmptyState(
                title: "Select a pull request",
                systemImage: "arrow.triangle.pull",
                message: "Choose a pull request or saved review to see its details."
            )
        }
    }

    private func finishFirstRunSetup() {
        showFirstReviewHint = UserDefaults.standard.bool(forKey: "onboarding.shouldShowFirstReviewHint")
        UserDefaults.standard.removeObject(forKey: "onboarding.shouldShowFirstReviewHint")
        launchScreen = .app
        UserDefaults.standard.set(true, forKey: "onboarding.firstRunEvaluated")
        gitHubViewModel.setConfigStore(configStore)
        if featureFlags.githubEnabled {
            let query = makeAllPRsSavedQuery()
            let target = SidebarSelection.savedQuery(query)
            if selection == target {
                handleSavedQuerySelection(query)
            } else {
                selection = target
            }
        }
    }

    private var noRepositoriesState: some View {
        VStack(spacing: AppSpacing.section) {
            Spacer(minLength: AppSpacing.section)
            AppEmptyState(
                title: "Add your first repository",
                systemImage: "folder.badge.plus",
                message: "Verdi lists pull requests from repositories you configure."
            )
            .accessibilityIdentifier("browser-no-repositories")
            VStack(spacing: AppSpacing.control) {
                Button("Open Settings → Repositories") {
                    SettingsPaneRouter.shared.request(.repositories)
                    openSettings()
                }
                .buttonStyle(.consistentPrimary)
                .accessibilityIdentifier("browser-add-repository-settings")
                Button("Reopen setup") {
                    openWindow(id: FirstRunSetupWindow.windowID)
                }
                .accessibilityIdentifier("browser-reopen-setup")
            }
            Spacer(minLength: AppSpacing.section)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Selection Change Handling

    private func handleSelectionChange(_ newSelection: SidebarSelection?) {
        switch newSelection {
        case .savedQuery(let query):
            handleSavedQuerySelection(query)
        case .reviewedPRs, .reviewedPR, .reviewsInProgress, .watcherActivity, nil:
            break
        }
    }

    private func handleSavedQuerySelection(_ query: SavedQuery) {
        switch query {
        case .github(let selected):
            // History and restored selections may hold an older value of the query
            let gitHubQuery = savedQueryStore.gitHubQuery(withId: selected.id) ?? selected
            // Set loading immediately (synchronously) before Task scheduling
            gitHubViewModel.isLoading = true
            gitHubViewModel.errorMessage = nil
            let viewModel = gitHubViewModel
            let restore = UUID()
            browsingQueryRestore = restore
            viewModel.startQueryTask {
                // A cancelled restore must not clear the marker of the one that replaced it
                defer { if browsingQueryRestore == restore { browsingQueryRestore = nil } }
                let savedDraft = browsingState.state.queryDrafts[gitHubQuery.id.uuidString]
                let hasCached = await viewModel.applySavedQuery(gitHubQuery)
                // Another selection replaced this one; it now owns the form and the list.
                guard !Task.isCancelled else { return }
                if let draft = savedDraft,
                   configStore.enabledRepositories.contains(where: { $0.repoPath == draft.repoPath }) {
                    apply(draft, to: viewModel)
                    let hasDraftCache = await viewModel.restoreCachedResultsForCurrentQuery()
                    guard !Task.isCancelled else { return }
                    browsingQueryRestore = nil
                    if !hasDraftCache {
                        await viewModel.executeQuery()
                    }
                    return
                }
                browsingQueryRestore = nil
                if !hasCached {
                    await viewModel.executeQuery()
                }
            }
        }
    }

    /// The store's current value of the selected saved query
    private var selectedStoredGitHubQuery: SavedGitHubQuery? {
        guard case .savedQuery(let query) = selection else { return nil }
        return savedQueryStore.gitHubQuery(withId: query.id)
    }

    private var currentBrowsingQueryDraft: BrowsingQueryDraft? {
        guard gitHubViewModel.activeSavedQuery != nil else { return nil }
        return BrowsingQueryDraft(
            repoPath: gitHubViewModel.selectedRepoPath,
            ticketPrefix: gitHubViewModel.ticketPrefix,
            states: gitHubViewModel.prStates,
            timeValue: gitHubViewModel.timeValue,
            timeUnit: gitHubViewModel.timeUnit.rawValue,
            involvement: gitHubViewModel.involvement,
            requestedTeamPaths: gitHubViewModel.requestedTeamPaths
        )
    }

    private func apply(_ draft: BrowsingQueryDraft, to viewModel: GitHubViewModel) {
        viewModel.selectedRepoPath = draft.repoPath
        viewModel.ticketPrefix = draft.ticketPrefix
        viewModel.prStates = draft.states
        viewModel.timeValue = draft.timeValue
        viewModel.timeUnit = TimeUnit(rawValue: draft.timeUnit) ?? .weeks
        viewModel.involvement = draft.involvement
        viewModel.requestedTeamPaths = draft.requestedTeamPaths
    }

    private func browsingDestination(for selection: SidebarSelection?) -> BrowsingState.Destination? {
        switch selection {
        case .savedQuery(let query): .savedQuery(query.id)
        case .reviewedPRs: .reviewedPRs
        case .reviewedPR(let review): .reviewedPR(review.id)
        case .reviewsInProgress: .reviewsInProgress
        case .watcherActivity: .watcherActivity
        case nil: nil
        }
    }

    /// Resolve the stored identity against current data. Deleted queries/reviews and queries for
    /// disabled repositories fall back to a safe destination.
    private func restoreBrowsingSelection() -> SidebarSelection? {
        let snapshot = BrowsingRestoration.Snapshot(
            githubEnabled: featureFlags.githubEnabled,
            reviewedSectionEnabled: featureFlags.showReviewedPRsSection,
            watcherEnabled: PRWatchSettings.enabled,
            enabledRepositoryPaths: Set(configStore.enabledRepositories.map(\.repoPath)),
            savedQueryRepoPaths: Dictionary(uniqueKeysWithValues: savedQueryStore.savedQueries.compactMap { query in
                guard let githubQuery = query.gitHubQuery, !githubQuery.repoPath.isEmpty else { return nil }
                return (query.id, githubQuery.repoPath)
            }),
            reviewedPRIDs: Set(reviewedPRStore.reviewedPRs.map(\.id)),
            hasActiveReviewsInProgress: reviewedPRStore.reviewActivity.values.contains(where: \.needsAttention)
                || !watcher.queued.isEmpty
        )

        switch BrowsingRestoration.resolve(destination: browsingState.state.destination, snapshot) {
        case .savedQuery(let id):
            return savedQueryStore.query(withId: id).map(SidebarSelection.savedQuery)
        case .reviewedPRs:
            return .reviewedPRs
        case .reviewedPR(let id):
            return reviewedPRStore.reviewedPRs.first(where: { $0.id == id }).map(SidebarSelection.reviewedPR)
        case .reviewsInProgress:
            return .reviewsInProgress
        case .watcherActivity:
            return .watcherActivity
        case .allPRs:
            return .savedQuery(makeAllPRsSavedQuery())
        case .none:
            return nil
        }
    }

    // MARK: - All PRs Saved Query

    /// Stable UUID for the built-in "All PRs" query. Matches the UUID seeded in SavedQueryStore
    /// when no such query exists, so we never create duplicates or adopt user queries named "All PRs".
    private static let allPRsBuiltInQueryID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    /// Creates or returns the built-in "All PRs" saved query that replaces the special browser mode.
    /// This query shows all open PRs across all repositories with "Needs me" involvement.
    /// The query is persisted so it remains selectable in the sidebar and tab bar.
    private func makeAllPRsSavedQuery() -> SavedQuery {
        // Check if we already have the built-in query by its stable ID
        if let existing = savedQueryStore.savedQueries.first(where: { q in
            q.id == Self.allPRsBuiltInQueryID
        }) {
            return existing
        }
        // Get a valid repository to seed the query (first enabled repo, or empty if none configured yet)
        let seedRepoPath = configStore.enabledRepositories.first?.repoPath ?? ""
        // Create and persist the canonical "All PRs" query with reserved UUID
        let query = SavedGitHubQuery(
            id: Self.allPRsBuiltInQueryID,
            name: "All PRs",
            icon: "arrow.triangle.pull",
            repoPath: seedRepoPath,
            ticketPrefix: nil,
            states: [.open],
            timeValue: 25,
            timeUnit: "years",
            involvement: .needsMe,
            requestedTeamPaths: []
        )
        let savedQuery = SavedQuery.github(query)
        savedQueryStore.add(savedQuery)
        return savedQuery
    }

    // MARK: - Navigation History

    private func navigateBack() {
        Task {
            await SessionRecorder.shared.recordTap(targetId: "backButton", label: "Navigate Back")
        }
        if let previous = windowNavigator.navigateBack() {
            apply(previous)
        }
    }

    private func navigateForward() {
        Task {
            await SessionRecorder.shared.recordTap(targetId: "forwardButton", label: "Navigate Forward")
        }
        if let next = windowNavigator.navigateForward() {
            apply(next)
        }
    }

    /// Restores both columns from a history entry without recording it again
    private func apply(_ location: AppLocation) {
        windowNavigator.apply(location)
        selection = location.list
        windowNavigator.detailRoute = location.detail
    }

    // MARK: - Session Tracking

    private func trackSelectionChange(_ newSelection: SidebarSelection?) {
        guard let newSelection else { return }

        let screen: AppScreen
        switch newSelection {
        case .savedQuery(let query):
            screen = .savedQuery(
                name: query.name,
                type: .github
            )
        case .reviewedPRs:
            screen = .reviewedPRs
        case .reviewedPR(let review):
            screen = .reviewedPR(prNumber: review.prNumber, repo: review.repoPath)
        case .reviewsInProgress, .watcherActivity:
            screen = .reviewedPRs
        }

        Task {
            await SessionRecorder.shared.updateScreen(screen)
        }
    }

    // MARK: - Notification Handling

    private func checkPendingNotificationAction() {
        Task { @MainActor in
            if let identifier = NotificationManagerFactory.makeShared().consumePendingAction() {
                handleNotificationAction(identifier: identifier)
            }
        }
    }

    private func handleNotificationTap(_ notification: Notification) {
        guard let identifier = notification.userInfo?["identifier"] as? String else { return }
        handleNotificationAction(identifier: identifier, userInfo: notification.userInfo)
    }

    private func handleNotificationAction(identifier: String, userInfo: [AnyHashable: Any]? = nil) {
        Task { @MainActor in
            // Handle query reminder notifications
            if NotificationManagerFactory.makeShared().isQueryReminder(identifier),
                    let queryId = NotificationManagerFactory.makeShared().queryId(from: identifier),
                    let query = savedQueryStore.query(withId: queryId) {
                selection = .savedQuery(query)
            }
            // The watcher's per-check summary: everything it did is in Activity
            else if NotificationManagerFactory.makeShared().isWatcherSummaryNotification(identifier) {
                selection = .watcherActivity
            }
            // A PR that needs the person: open its review when one exists, else the PR itself
            else if NotificationManagerFactory.makeShared().isNeedsReviewNotification(identifier), let info = userInfo {
                if let prInfo = NotificationManagerFactory.makeShared().prReviewInfo(from: info),
                   let reviewedPR = reviewedPRStore.isReviewed(prNumber: prInfo.prNumber, repoPath: prInfo.repoPath) {
                    selection = .reviewedPR(reviewedPR)
                } else if let urlString = info["prURL"] as? String, let url = URL(string: urlString) {
                    NSWorkspace.shared.open(url)
                }
            }
            // Handle PR review completed notifications
            else if NotificationManagerFactory.makeShared().isPRReviewCompletedNotification(identifier),
                    let info = userInfo,
                    let prInfo = NotificationManagerFactory.makeShared().prReviewInfo(from: info),
                    let reviewedPR = reviewedPRStore.isReviewed(prNumber: prInfo.prNumber, repoPath: prInfo.repoPath) {
                selection = .reviewedPR(reviewedPR)
            }
        }
    }
}

/// Gives SwiftUI's three-column NSSplitView a stable autosave name so macOS restores user-sized
/// columns along with the scene's visibility and browsing state.
private struct NavigationSplitAutosaveBridge: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { SplitViewAutosaveProbe() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class SplitViewAutosaveProbe: NSView {
    private let autosaveName = NSSplitView.AutosaveName("Verdi.MainNavigationSplitView")

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        scheduleConfiguration()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        scheduleConfiguration()
    }

    private func scheduleConfiguration() {
        DispatchQueue.main.async { [weak self] in self?.configureSplitView() }
    }

    private func configureSplitView() {
        var ancestor = superview
        var navigationSplitView: NSSplitView?
        while let view = ancestor {
            if let splitView = view as? NSSplitView,
               splitView.isVertical,
               splitView.subviews.count == 3 {
                navigationSplitView = splitView
            }
            ancestor = view.superview
        }
        navigationSplitView?.autosaveName = autosaveName
    }
}

private enum FirstRunLaunchScreen {
    case loading
    case setup
    case app
}

enum FirstRunOnboardingDecision {
    static func shouldPresent(hasBeenEvaluated: Bool, hasExistingSetup: Bool) -> Bool {
        !hasBeenEvaluated && !hasExistingSetup
    }

    static func configuredRepositoryPath(for candidate: String, among configuredPaths: [String]) -> String {
        configuredPaths.first { $0.caseInsensitiveCompare(candidate) == .orderedSame } ?? candidate
    }

    static func canFinish(hasGitHubAccess: Bool, providerIsReady: Bool, repositoryCount: Int) -> Bool {
        hasGitHubAccess && providerIsReady && repositoryCount > 0
    }
}

enum FirstRunOnboardingCopy {
    static func repositoryVerificationFailure(repoPath: String, reason: String) -> String {
        "Could not verify \(repoPath). \(reason)"
    }
}

enum FirstRunSetupRefreshPolicy {
    static let activationDebounce = Duration.milliseconds(300)
    static let activationCooldown: TimeInterval = 1.5

    static func shouldRefreshOnActivation(lastRefresh: Date?, now: Date) -> Bool {
        guard let lastRefresh else { return true }
        return now.timeIntervalSince(lastRefresh) >= activationCooldown
    }
}

extension Notification.Name {
    static let firstRunSetupClosed = Notification.Name("verdi.firstRunSetupClosed")
}

struct FirstRunSetupWindow: View {
    static let windowID = "first-run-setup"

    @Environment(\.dismissWindow) private var dismissWindow
    /// Live probes by default; the fixture supplies deterministic answers.
    var readiness: FirstRunSetupReadiness = .live

    var body: some View {
        FirstRunSetupView(configStore: ConfigurationStore.shared, readiness: readiness) {
            dismissWindow(id: Self.windowID)
        }
        .frame(minWidth: 660, minHeight: 560)
        .onDisappear {
            NotificationCenter.default.post(name: .firstRunSetupClosed, object: nil)
        }
    }
}

/// The probes onboarding uses to decide whether setup is complete.
///
/// Injectable so the offline fixture can present missing and ready states without touching real
/// executables, GitHub accounts, tokens or provider CLIs.
struct FirstRunSetupReadiness: Sendable {
    var ghInstalled: @Sendable () -> Bool
    var loggedInAccount: @Sendable () async -> String?
    var hasGitHubToken: @Sendable () -> Bool
    var providerSetupStatus: @Sendable (PRReviewProviderType) -> ReviewProviderSetupStatus
    var verifyRepository: @Sendable (String) async throws -> GitHubRepositoryAccess
    var chooseCloneDestination: @MainActor @Sendable (String) -> URL?
    var cloneRepository: @Sendable (String, URL) async throws -> URL

    static let live = FirstRunSetupReadiness(
        ghInstalled: { ExecutableFinder.find("gh") != nil },
        loggedInAccount: { await GitHubCLISessionProbe.loggedInAccount() },
        hasGitHubToken: { CredentialStoreProvider.shared.hasCredentials(for: .default) },
        providerSetupStatus: { PRReviewProviderRegistry.make(type: $0).setupStatus },
        verifyRepository: { repoPath in
            try await GitHubServiceFactory.make(
                credentialStore: CredentialStoreProvider.shared,
                repoPath: repoPath
            ).verifyRepository(repoPath)
        },
        chooseCloneDestination: { repoPath in
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = "Clone Here"
            panel.message = "Choose where to create a local clone of \(repoPath)."
            guard panel.runModal() == .OK, let parent = panel.url else { return nil }
            return parent.appending(path: repoPath.split(separator: "/").last.map(String.init) ?? "repository")
        },
        cloneRepository: { repoPath, destination in
            try await GitHubRepositoryCloneService().clone(repoPath: repoPath, to: destination)
        }
    )
}

/// A small, skippable guide for a genuinely fresh install. The choices come from the same
/// provider registry and repository store used by Settings, so setup does not create a second
/// provider-specific configuration path.
private struct FirstRunSetupView: View {
    @Bindable var configStore: ConfigurationStore
    let readiness: FirstRunSetupReadiness
    let onFinish: () -> Void
    @Environment(\.openSettings) private var openSettings

    @State private var telemetryConsent = TelemetryConsent.shared

    @State private var ghInstalled = false
    @State private var ghAccount: String?
    @State private var providerSetupStatuses: [PRReviewProviderType: ReviewProviderSetupStatus] = [:]
    @State private var isRefreshingReadiness = false
    @State private var didInitialProviderSelection = false
    @State private var lastReadinessRefresh: Date?
    @State private var activationRefreshTask: Task<Void, Never>?
    @State private var manualRefreshTask: Task<Void, Never>?
    @State private var selectedProvider = PRReviewProviderManager.shared.selectedProviderType
    @State private var repositoryText = ""
    @State private var repositoryChecks: [String: RepositoryCheckState] = [:]
    @State private var repositoryVerificationTasks: [String: Task<Void, Never>] = [:]
    @State private var cloneStates: [String: CloneState] = [:]
    @State private var cloneTasks: [String: Task<Void, Never>] = [:]
    @State private var showRepositoryDiscovery = false
    @State private var isAdvancedExpanded = false

    private var providers: [PRReviewProviderType] { PRReviewProviderType.allCases }
    private var provider: PRReviewProvider { PRReviewProviderRegistry.make(type: selectedProvider) }
    private var providerIsReady: Bool {
        if case .ready = providerSetupStatus { return true }
        return false
    }
    private var providerIsAvailable: Bool {
        if case .unavailable = providerSetupStatus { return false }
        return true
    }
    private var providerSetupStatus: ReviewProviderSetupStatus { setupStatus(for: selectedProvider) }
    private var githubIsReady: Bool {
        guard ghInstalled else { return false }
        return switch GitHubAuthMode.current() {
        case .ghCLI: ghAccount != nil
        case .ghCLIWithToken, .restAPI:
            readiness.hasGitHubToken()
        }
    }
    private var githubReadinessDetail: String {
        if !ghInstalled { return "Install `gh` with `brew install gh`." }
        if githubIsReady {
            return ghAccount.map { "Connected as \($0)." } ?? "Personal access token is configured."
        }
        if GitHubAuthMode.current() == .ghCLI { return "Sign in with `gh auth login`." }
        return "Add a GitHub token in Settings → General → Integrations, or use `gh auth login`."
    }
    private var setupIsReady: Bool {
        FirstRunOnboardingDecision.canFinish(
            hasGitHubAccess: githubIsReady,
            providerIsReady: providerIsReady,
            repositoryCount: configStore.repositories.count
        )
    }
    private var repositoryParts: (owner: String, name: String)? {
        let parts = repositoryText.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let owner = String(parts[0]).trimmingCharacters(in: .whitespaces)
        let name = String(parts[1]).trimmingCharacters(in: .whitespaces)
        guard !owner.isEmpty, !name.isEmpty, !owner.contains(" "), !name.contains(" ") else { return nil }
        return (owner, name)
    }

    private enum RepositoryCheckState: Equatable {
        case checking
        case verified
        case failed(String)
    }
    private enum CloneState: Equatable { case cloning, complete, failed(String) }

    private var failedRepositoryCheck: (repoPath: String, message: String)? {
        for repository in configStore.repositories {
            if case .failed(let message)? = repositoryChecks[repository.repoPath] {
                return (repository.repoPath, message)
            }
        }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Get started with Verdi")
                            .font(AppTypography.font(.title2).weight(.semibold))
                        Text("Set up GitHub, a review provider, and a repository. Verdi checks each requirement and shows the command to run when something is missing. You can change everything later in Settings.")
                            .font(AppTypography.font(.callout))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Skip") { finishSetup() }
                        .keyboardShortcut(.cancelAction)
                }

                setupSection("1", title: "GitHub", subtitle: "Verdi uses GitHub CLI for repository and pull-request access.") {
                    HStack(spacing: 8) {
                        Image(systemName: ghInstalled && ghAccount != nil ? "checkmark.circle.fill" : "info.circle")
                            .foregroundStyle(ghInstalled && ghAccount != nil ? Color.appSuccess : Color.secondary)
                        Text(!ghInstalled ? "gh CLI not found" : (ghAccount.map { "Signed in as \($0)" } ?? "gh is installed; sign in to continue"))
                        Spacer()
                        if !ghInstalled {
                            Button("Copy install command") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString("brew install gh", forType: .string)
                            }
                        } else if ghAccount == nil {
                            Button("Copy sign-in command") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString("gh auth login", forType: .string)
                            }
                        }
                    }
                    if !ghInstalled {
                        Text("Install with `brew install gh`, then return here. The gh CLI is required for every GitHub connection mode, and setup will check again automatically.")
                            .font(AppTypography.font(.caption)).foregroundStyle(.secondary)
                    } else if ghAccount == nil {
                        Text("Run `gh auth login` in Terminal, or configure a token securely in Settings → General → Integrations. Return here and setup will check again automatically.")
                            .font(AppTypography.font(.caption)).foregroundStyle(.secondary)
                    }
                }

                setupSection("2", title: "Review provider", subtitle: "Choose a reviewer. Optional model settings are under Advanced.") {
                    Picker("Provider", selection: $selectedProvider) {
                        ForEach(providers) { type in
                            let candidate = PRReviewProviderRegistry.make(type: type)
                            Text("\(candidate.name) · \(setupStatus(for: type).label)")
                                .tag(type)
                        }
                    }
                    .pickerStyle(.menu)
                    if provider.capabilities.contains(.modelSelection) {
                        Button {
                            isAdvancedExpanded.toggle()
                        } label: {
                            Label("Advanced", systemImage: isAdvancedExpanded ? "chevron.down" : "chevron.right")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("first-run-advanced")
                        .accessibilityValue(isAdvancedExpanded ? "Expanded" : "Collapsed")
                        if isAdvancedExpanded {
                            Picker("Model", selection: modelBinding(for: provider)) {
                                ForEach(ReviewModelSettings.choices(for: provider.type)) { choice in
                                    Text(choice.label).tag(choice.id)
                                }
                            }
                            .pickerStyle(.menu)
                            .accessibilityIdentifier("first-run-model-picker")
                        }
                    }
                    Text(providerSetupStatus.detail)
                        .font(AppTypography.font(.caption)).foregroundStyle(.secondary)
                    providerSetupGuide
                    Button("Open Review Settings…") {
                        SettingsPaneRouter.shared.request(.review, reviewPage: .provider)
                        openSettings()
                    }
                    .accessibilityIdentifier("first-run-review-settings")
                }

                setupSection("3", title: "Repository", subtitle: "Add a GitHub repository as `owner/name`. A local clone is recommended for code-aware reviews.") {
                    HStack {
                        TextField("owner/repository", text: $repositoryText)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("onboarding-repository")
                        Button("Add") { addRepository() }
                            .buttonStyle(.consistentPrimary)
                            .disabled(repositoryParts == nil || !providerIsAvailable)
                    }
                    ForEach(configStore.repositories) { repository in
                        HStack(spacing: AppSpacing.control) {
                            Text(repository.repoPath)
                                .font(AppTypography.font(.caption))
                            Spacer()
                            switch repositoryChecks[repository.repoPath] {
                            case .checking:
                                AppOperationStatusView(state: .running("Checking…"))
                            case .verified:
                                AppStatusBadge(label: "Verified", systemImage: "checkmark.circle.fill", tone: .success)
                            case .failed:
                                // The same words as the message under it, which says "Could not verify"
                                AppStatusBadge(label: "Could not verify", systemImage: "exclamationmark.triangle.fill", tone: .warning)
                            case .none:
                                Text("Configured")
                                    .font(AppTypography.font(.caption))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityIdentifier("setup-repo-status-\(repository.repoPath.replacingOccurrences(of: "/", with: "-"))")
                        if repositoryChecks[repository.repoPath] == .verified {
                            if let clone = cloneStates[repository.repoPath] {
                                switch clone {
                                case .cloning: AppOperationStatusView(state: .running("Cloning \(repository.repoPath)…"))
                                        .accessibilityIdentifier("setup-clone-progress")
                                case .complete: AppStatusBadge(label: "Local clone ready", systemImage: "checkmark.circle.fill", tone: .success)
                                        .accessibilityIdentifier("setup-clone-complete")
                                case .failed(let message): AppMessageBanner(message: message, tone: .warning)
                                }
                            } else if repository.localPath == nil {
                                Button("Clone locally (recommended)") { startClone(repository) }
                                    .accessibilityIdentifier("setup-repo-clone")
                            }
                            if repository.localPath != nil {
                                Button("Open Repositories") {
                                    SettingsPaneRouter.shared.request(.repositories)
                                    openSettings()
                                }
                            }
                        }
                    }
                    if let failure = failedRepositoryCheck {
                        AppMessageBanner(
                            message: FirstRunOnboardingCopy.repositoryVerificationFailure(
                                repoPath: failure.repoPath,
                                reason: failure.message
                            ),
                            tone: .warning,
                            actionTitle: "Open Health",
                            action: {
                                SettingsPaneRouter.shared.request(.health)
                                openSettings()
                            }
                        )
                        .accessibilityIdentifier("setup-repo-verify-error")
                    }
                    Text("A local clone gives review agents access to repository code. You can also continue without one.")
                        .font(AppTypography.font(.caption)).foregroundStyle(.secondary)
                    Button("Find repositories from my teams…") { showRepositoryDiscovery = true }
                        .disabled(!ghInstalled || ghAccount == nil)
                }

                setupSection("4", title: "Optional diagnostics", subtitle: "Your choice is off by default and can be changed later in Settings → General.") {
                    Toggle("Help improve Verdi", isOn: telemetryBinding)
                        .accessibilityIdentifier("telemetry-consent-toggle")
                    Text("When enabled, Sentry can receive crash reports and diagnostic breadcrumbs, which may contain technical details about errors and app state. Verdi does not currently send usage analytics.")
                        .font(AppTypography.font(.caption)).foregroundStyle(.secondary)
                }

                setupSection("✓", title: "Readiness", subtitle: "Verdi checks these requirements without reading credentials or secret values.") {
                    readinessRow("GitHub", ready: githubIsReady, detail: githubReadinessDetail)
                    readinessRow(provider.name, ready: providerIsReady, detail: providerSetupStatus.detail)
                    readinessRow("Repository", ready: !configStore.repositories.isEmpty,
                                 detail: configStore.repositories.isEmpty ? "Add a repository above." : "\(configStore.repositories.count) configured")
                    HStack {
                        if isRefreshingReadiness {
                            AppOperationStatusView(state: .running("Checking setup…"))
                        }
                        Spacer()
                        Button("Check again") {
                            activationRefreshTask?.cancel()
                            activationRefreshTask = nil
                            guard manualRefreshTask == nil else { return }
                            manualRefreshTask = Task { @MainActor in
                                await refreshReadiness()
                                manualRefreshTask = nil
                            }
                        }
                        .disabled(isRefreshingReadiness)
                        .accessibilityIdentifier("first-run-check-again")
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        // Outside the scrolling steps: at the end of them, Done was below the window's edge
        // and the setup showed no way to finish except Skip.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                HStack {
                    Text("Your CLI configuration stays on this Mac. Setup checks availability, not secrets.")
                        .font(AppTypography.font(.caption)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Done") { completeSetup() }
                        .buttonStyle(.consistentPrimary)
                        // Closing setup cancels a clone in flight and leaves the repository unregistered
                        .disabled(!setupIsReady || !cloneTasks.isEmpty)
                        .help(cloneTasks.isEmpty ? "" : "Wait for the local clone to finish.")
                        .keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(Color.appCanvas)
        }
        .task {
            await refreshReadiness(selectOnlyAvailableProvider: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard NSApp.keyWindow?.title == "Get started with Verdi" else { return }
            scheduleActivationRefresh()
        }
        .onDisappear {
            activationRefreshTask?.cancel()
            activationRefreshTask = nil
            manualRefreshTask?.cancel()
            manualRefreshTask = nil
            repositoryVerificationTasks.values.forEach { $0.cancel() }
            repositoryVerificationTasks.removeAll()
            cloneTasks.values.forEach { $0.cancel() }
            cloneTasks.removeAll()
        }
        .sheet(isPresented: $showRepositoryDiscovery) {
            RepositoryDiscoverySheet(configStore: configStore)
        }
        .accessibilityIdentifier("first-run-setup")
    }

    private func setupSection<Content: View>(
        _ number: String, title: String, subtitle: String, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                Text(number).font(AppTypography.font(.caption).weight(.bold))
                    .frame(width: 22, height: 22).background(Color.accentColor.opacity(0.16), in: Circle())
                Text(title).font(AppTypography.font(.headline))
            }
            Text(subtitle).font(AppTypography.font(.caption)).foregroundStyle(.secondary)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.appControlBackground, in: RoundedRectangle(cornerRadius: AppCornerRadius.card))
    }

    @ViewBuilder
    private var providerSetupGuide: some View {
        let guide = provider.setupGuide
        switch providerSetupStatus {
        case .unavailable:
            if let command = guide.installCommand {
                setupCommandRow(command, buttonTitle: "Copy install command",
                                identifier: "first-run-provider-install-command")
            }
            if let configureHint = guide.configureHint {
                Text(configureHint).font(AppTypography.font(.caption)).foregroundStyle(.secondary)
            }
        case .needsConfiguration:
            if let command = guide.signInCommand {
                setupCommandRow(command, buttonTitle: "Copy sign-in command",
                                identifier: "first-run-provider-sign-in-command")
            }
            if let configureHint = guide.configureHint {
                Text(configureHint).font(AppTypography.font(.caption)).foregroundStyle(.secondary)
            }
        case .ready:
            EmptyView()
        }
    }

    private func setupCommandRow(_ command: String, buttonTitle: String, identifier: String) -> some View {
        HStack(alignment: .center, spacing: AppSpacing.control) {
            Text(command)
                .font(AppTypography.font(.caption).monospaced())
                .textSelection(.enabled)
                .accessibilityIdentifier("\(identifier)-text")
            Spacer(minLength: AppSpacing.control)
            Button(buttonTitle) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            }
            .controlSize(.small)
            .accessibilityIdentifier(identifier)
        }
    }

    private func setupStatus(for type: PRReviewProviderType) -> ReviewProviderSetupStatus {
        providerSetupStatuses[type] ?? readiness.providerSetupStatus(type)
    }

    @MainActor
    private func scheduleActivationRefresh() {
        guard !isRefreshingReadiness else { return }
        guard FirstRunSetupRefreshPolicy.shouldRefreshOnActivation(
            lastRefresh: lastReadinessRefresh,
            now: .now
        ) else { return }
        activationRefreshTask?.cancel()
        activationRefreshTask = Task { @MainActor in
            do {
                try await Task.sleep(for: FirstRunSetupRefreshPolicy.activationDebounce)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await refreshReadiness()
        }
    }

    @MainActor
    private func refreshReadiness(selectOnlyAvailableProvider: Bool = false) async {
        guard !isRefreshingReadiness else { return }
        isRefreshingReadiness = true
        defer {
            isRefreshingReadiness = false
            lastReadinessRefresh = .now
        }

        let installed = readiness.ghInstalled()
        let account = installed ? await readiness.loggedInAccount() : nil
        let statuses = Dictionary(uniqueKeysWithValues: providers.map { ($0, readiness.providerSetupStatus($0)) })
        ghInstalled = installed
        ghAccount = account
        providerSetupStatuses = statuses

        guard selectOnlyAvailableProvider, !didInitialProviderSelection else { return }
        didInitialProviderSelection = true
        let availableProviders = providers.filter { type in
            guard let status = statuses[type] else { return false }
            if case .unavailable = status { return false }
            return true
        }
        if availableProviders.count == 1, let onlyProvider = availableProviders.first {
            selectedProvider = onlyProvider
        }
    }

    private func readinessRow(_ title: String, ready: Bool, detail: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: ready ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(ready ? Color.appSuccess : Color.appWarning)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(AppTypography.font(.callout).weight(.medium))
                Text(detail).font(AppTypography.font(.caption)).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func modelBinding(for provider: PRReviewProvider) -> Binding<String> {
        Binding(
            get: { ReviewModelSettings.singlePassModel(for: provider.type) },
            set: { ReviewModelSettings.setSinglePassModel($0, provider: provider.type) }
        )
    }

    private func addRepository() {
        guard let parts = repositoryParts else { return }
        let repoPath = "\(parts.owner)/\(parts.name)"
        let configuredPath = FirstRunOnboardingDecision.configuredRepositoryPath(
            for: repoPath,
            among: configStore.repositories.map(\.repoPath)
        )
        if !configStore.repositories.contains(where: { $0.repoPath.caseInsensitiveCompare(repoPath) == .orderedSame }) {
            // No provider override: the repository follows the app default chosen when setup ends
            configStore.addRepository(ConfiguredRepository(
                displayName: parts.name, owner: parts.owner, repoName: parts.name
            ))
        }
        PRReviewProviderManager.shared.selectedProviderType = selectedProvider
        repositoryText = ""
        repositoryVerificationTasks[configuredPath]?.cancel()
        repositoryChecks[configuredPath] = .checking
        repositoryVerificationTasks[configuredPath] = Task { @MainActor in
            defer { repositoryVerificationTasks[configuredPath] = nil }
            do {
                _ = try await readiness.verifyRepository(configuredPath)
                guard !Task.isCancelled else { return }
                repositoryChecks[configuredPath] = .verified
            } catch {
                guard !Task.isCancelled else { return }
                let message = (error as? LocalizedError)?.errorDescription
                    ?? "Check that the repository is visible to the selected GitHub account."
                repositoryChecks[configuredPath] = .failed(message)
            }
        }
    }

    private func startClone(_ repository: ConfiguredRepository) {
        guard let destination = readiness.chooseCloneDestination(repository.repoPath) else { return }
        cloneTasks[repository.repoPath]?.cancel()
        cloneStates[repository.repoPath] = .cloning
        cloneTasks[repository.repoPath] = Task { @MainActor in
            defer { cloneTasks[repository.repoPath] = nil }
            do {
                let path = try await readiness.cloneRepository(repository.repoPath, destination)
                guard !Task.isCancelled else { return }
                var updated = repository
                updated.localPath = path.path
                configStore.updateRepository(updated)
                cloneStates[repository.repoPath] = .complete
            } catch {
                guard !Task.isCancelled else { return }
                cloneStates[repository.repoPath] = .failed((error as? LocalizedError)?.errorDescription ?? "Clone failed. Check GitHub access and try again.")
            }
        }
    }

    private var telemetryBinding: Binding<Bool> {
        Binding(
            get: { telemetryConsent.isEnabled },
            set: { telemetryConsent.setEnabled($0) }
        )
    }

    private func finishSetup() {
        telemetryConsent.recordDefaultDeclineIfNeeded()
        onFinish()
    }

    private func completeSetup() {
        PRReviewProviderManager.shared.selectedProviderType = selectedProvider
        UserDefaults.standard.set(true, forKey: "onboarding.firstRunCompleted")
        UserDefaults.standard.set(true, forKey: "onboarding.shouldShowFirstReviewHint")
        finishSetup()
    }
}

#Preview {
    ContentView()
}

private extension ContentView {
    @MainActor
    func offerInterruptedReviewRecovery() async {
        guard !Self.didOfferInterruptedRecovery else { return }
        Self.didOfferInterruptedRecovery = true
        let records = await Task.detached(priority: .utility) { InterruptedReviewStore.load() }.value
        guard let record = InterruptedReviewStore.recordToOffer(from: records, isRunning: {
            ReviewProcessRegistry.shared.isRunning(prNumber: $0.prNumber, repoPath: $0.repoPath)
        }), let window = await Self.windowForLaunchPrompt() else { return }
        let canResume = record.providerType == .claudeCode && !record.isMultiAgent
            && FileManager.default.fileExists(atPath: record.workingDirectory.path)
        let alert = NSAlert()
        alert.alertStyle = .informational
        if record.isMultiAgent {
            alert.messageText = "An interrupted review cannot be resumed"
            alert.informativeText = "PR #\(record.prNumber) in \(record.repoPath) was interrupted during a "
                + "multi-agent review. One saved session holds a single agent's findings, so run a new review instead."
        } else {
            alert.messageText = "An interrupted review can be resumed"
            alert.informativeText = "PR #\(record.prNumber) in \(record.repoPath) has a saved Claude Code session. "
                + "Resuming uses the same checkout and resends the session transcript once."
        }
        if canResume { alert.addButton(withTitle: "Resume review") }
        alert.addButton(withTitle: "Discard")
        alert.beginSheetModal(for: window) { response in
            guard canResume && response == .alertFirstButtonReturn else {
                Self.discardInterruptedReview(record)
                return
            }
            Task { @MainActor in
                // A pooled slot may hold another PR by now; resuming there would review the wrong code
                guard await HeadlessPRReview.checkoutMatches(record) else {
                    Self.discardInterruptedReview(record)
                    Self.presentRecoveryNotice(
                        "The interrupted review cannot be resumed",
                        message: "The checkout of PR #\(record.prNumber) in \(record.repoPath) no longer holds "
                            + "the reviewed commit. Run a new review instead.",
                        in: window)
                    return
                }
                if !HeadlessPRReview.resumeInterruptedReview(record, store: ReviewedPRStore.shared) {
                    Self.presentRecoveryNotice(
                        "The interrupted review was not resumed",
                        message: "A review of PR #\(record.prNumber) is already running, or Claude Code is "
                            + "not available for \(record.repoPath).",
                        in: window)
                }
            }
        }
    }

    static func discardInterruptedReview(_ record: InterruptedReviewRecord) {
        // A multi-agent run saves one record per agent session
        Task.detached(priority: .utility) {
            InterruptedReviewStore.removeAll(prNumber: record.prNumber, repoPath: record.repoPath)
        }
    }

    static func presentRecoveryNotice(_ title: String, message: String, in window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window)
    }

    /// The launch prompt needs a window for its sheet. No window is key while the app
    /// launches in the background, so fall back to any visible window and wait briefly.
    static func windowForLaunchPrompt() async -> NSWindow? {
        for _ in 0..<20 {
            if let window = NSApp.keyWindow ?? NSApp.mainWindow
                ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) {
                return window
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return nil
    }
}

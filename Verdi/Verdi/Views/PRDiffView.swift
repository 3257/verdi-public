import AppKit
import SwiftUI

/// Main container view for PR diff display
struct PRDiffView: View {
    private enum ReviewDeltaState {
        case idle, loading, available, noChanges, unrelatedHistory, unavailable
    }

    let prNumber: String
    let repoPath: String
    @Binding var recommendations: [PRRecommendation]
    var initialFile: String?
    var targetLine: Int?
    /// Navigation intent UUID - changes only when user intentionally navigates
    var navigationIntent: UUID?
    /// Tracks which intent was already scrolled to (persisted in parent to survive view recreation)
    @Binding var lastProcessedIntent: UUID?
    /// Store for persisting posted recommendation state (optional for backward compatibility)
    var store: ReviewedPRStore?
    /// Review ID for persisting posted recommendations (optional)
    var reviewId: UUID?
    /// Commit SHA for cache key (enables diff caching)
    var commitSha: String?
    /// The review these findings belong to; enables Investigate on the inline comments
    var review: ReviewedPR?
    /// Captured discussion for new reviews, or an explicitly current fallback for legacy reviews.
    var conversation: ReviewConversationSnapshot?
    var conversationIsReviewSnapshot = true
    /// Written review text used when the reader opts to include the summary in a post.
    var reviewContent = ""
    var preloadedResolvedFindings: [ResolvedFinding] = []
    var preloadedInvestigations: [UUID: FindingInvestigation] = [:]
    var preloadedContextPack: ReviewContextPack?
    var preloadedSeverityScheme: SeverityScheme = .standard
    /// The current GitHub discussion, so replies posted after the review show at their line
    var liveConversation: ReviewConversationSnapshot?
    /// Lists the changed files beside the diff instead of in a picker
    var showsFileSidebar = false
    /// The diff window lists findings in its inspector, so it hides the toolbar's findings menu
    var showsFindingsMenu = true
    /// The diff window's own buttons, shown at the end of the diff toolbar
    var windowControls: DiffWindowControls?
    /// A diff already loaded for this review, shown at once instead of after a fetch
    var preloadedDiff: PRDiff?
    /// Hands a fetched diff back, so reopening the review's diff shows it at once
    var onDiffLoaded: ((PRDiff) -> Void)?

    @State private var diff: PRDiff?
    @State private var reviewDelta: PRDiff?
    @State private var reviewDeltaHeadSha: String?
    @State private var isShowingReviewDelta = false
    @State private var isLoadingReviewDelta = false
    @State private var reviewDeltaState: ReviewDeltaState = .idle
    @State private var isReviewDeltaFindingsExpanded = false
    @State private var isLoading = true
    /// Which PR head the shown diff belongs to, so a preloaded diff is not fetched again
    @State private var loadedDiffKey: String?
    // Investigation state is loaded once here, not per file section: `store.investigations(for:)`
    // and `store.contextPack(for:)` each read and decode a file on every call.
    @State private var center = InvestigationCenter.shared
    @State private var savedInvestigations: [UUID: FindingInvestigation] = [:]
    @State private var canResume = false
    @State private var errorMessage: String?
    @State private var selectedFileIndex: Int = 0
    @State private var viewMode: DiffViewMode = .unified
    @State private var isPostingReview = false
    @State private var reviewPostingError: String?
    /// Findings GitHub would not take on their line and that went up in the review body instead
    @State private var reviewPostingNotice: String?
    @State private var reviewPostingSuccess = false
    @AppStorage("review.post.confirmBeforePosting") private var confirmBeforePosting = true
    @State private var pendingPostIDs: Set<UUID> = []
    @State private var pendingPostScope = "across the diff"
    @State private var showPostConfirmation = false
    @State private var postConfirmationDetent: PresentationDetent = .large
    @State private var posterLogin: String?
    /// External discussion is context, not a Verdi finding. Keep it independently reversible and
    /// remember the reader's choice across reviewed PRs.
    @AppStorage("review.diff.showExternalComments") private var showExternalComments = true
    @AppStorage(LayoutOptions.diffToolbarKey) private var diffToolbarLayout = DiffToolbarLayout.classic

    // Lazy loading state for all-files view
    @State private var visibleFileCount: Int = 3

    // Smart expansion state - only files with recommendations are expanded by default
    @State private var expandedFiles: Set<String> = []
    /// The latest navigation's delayed scrolls; a newer navigation cancels them so they cannot
    /// pull the diff back to the previous target
    @State private var scrollTask: Task<Void, Never>?

    // Searchable file picker state
    @State private var showFilePicker = false
    @State private var fileSearchText = ""

    // Scroll proxy for programmatic scrolling
    @State private var scrollProxy: ScrollViewProxy?

    // Target line for highlighting after scroll
    @State private var targetLineInView: Int?
    @State private var focusedExternalThreadID: String?

    private var navigableExternalThreads: [ReviewConversationThread] {
        guard let diff else { return [] }
        let fileOrder = diff.fileOrder
        return externalThreads.filter { $0.filePath.flatMap { fileOrder[$0] } != nil }.sorted {
            let left = $0.filePath.flatMap { fileOrder[$0] } ?? 0
            let right = $1.filePath.flatMap { fileOrder[$0] } ?? 0
            if left != right { return left < right }
            if $0.line != $1.line { return ($0.line ?? Int.max) < ($1.line ?? Int.max) }
            return $0.id < $1.id
        }
    }


    /// Whether selection/posting is enabled (store and reviewId provided)
    private var isSelectionEnabled: Bool {
        store != nil && reviewId != nil
    }

    private var selectedRecommendationCount: Int {
        recommendations.filter { $0.isApproved && !$0.isApplied }.count
    }

    /// Filtered files for searchable picker
    private var filteredFiles: [FileDiff] {
        guard let diff = diff else { return [] }
        if fileSearchText.isEmpty {
            return diff.files
        }
        return diff.files.filter { $0.displayPath.localizedStandardContains(fileSearchText) }
    }

    /// Get recommendation count for a specific file
    private func recommendationCount(for file: FileDiff) -> Int {
        recommendations.filter { $0.file == file.displayPath }.count
    }

    /// Get recommendations for a specific file
    private func recommendations(for file: FileDiff) -> [PRRecommendation] {
        recommendations.filter { $0.file == file.displayPath }
    }

    private var externalThreads: [ReviewConversationThread] {
        (liveConversation ?? conversation ?? review?.conversation)?.diffThreads ?? []
    }

    /// Comments the review did not see. Empty without a review-time snapshot to compare with.
    private var newExternalCommentIDs: Set<String> {
        guard conversationIsReviewSnapshot, let conversation, let liveConversation else { return [] }
        return liveConversation.commentIDs(newSince: conversation)
    }

    private func externalThreads(for file: FileDiff) -> [ReviewConversationThread] {
        guard showExternalComments else { return [] }
        return externalThreads.filter { $0.filePath == file.displayPath }
    }

    var body: some View {
        VStack(spacing: 0) {
            if isShowingReviewDelta {
                VStack(spacing: 0) {
                    if isLoadingReviewDelta || reviewDelta == nil || reviewDelta?.files.isEmpty == true {
                        reviewDiffRangePicker
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.appControlBackground)
                    }
                    reviewDeltaRangeHeader
                    if isLoadingReviewDelta {
                        reviewDeltaLoadingView
                    } else if let reviewDelta {
                        if reviewDelta.files.isEmpty {
                            reviewDeltaEmptyView
                        } else {
                            diffContentView(reviewDelta, isReviewDelta: true)
                        }
                    } else {
                        reviewDeltaUnavailableView
                    }
                }
            } else {
                if review != nil, review?.commitSha == nil {
                    Text("No saved review commit — showing the current PR diff")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.appControlBackground)
                        .accessibilityIdentifier("review-diff-no-saved-commit")
                }
                if isLoading {
                    loadingView
                } else if let error = errorMessage {
                    errorView(error)
                } else if let diff = diff, !diff.files.isEmpty {
                    diffContentView(diff)
                } else {
                    emptyView
                }
            }
        }
        // Applied on appear rather than in the task, so the first frame already shows the diff
        .onAppear {
            if loadedDiffKey == nil, let preloadedDiff { show(preloadedDiff) }
        }
        .task(id: diffKey) {
            guard loadedDiffKey != diffKey else { return }
            await loadDiff()
        }
        // Same rule as the recommendation list: anything that reads a file loads in a task.
        .task(id: reviewId) {
            savedInvestigations = preloadedInvestigations
            guard review != nil, store != nil else {
                canResume = false
                return
            }
            let provider = PRReviewProviderManager.shared.provider(forRepoPath: repoPath)
            canResume = preloadedContextPack?.canResumeReviewer(with: provider.type) == true
            posterLogin = await Task.detached(priority: .utility) { [repoPath] in
                GitHubAccountRouter.account(forRepoPath: repoPath) ?? GitHubIdentityStore.current()?.login
            }.value
        }
        .onChange(of: preloadedInvestigations) { _, value in
            savedInvestigations = value
        }
        .onChange(of: preloadedContextPack) { _, pack in
            let provider = PRReviewProviderManager.shared.provider(forRepoPath: repoPath)
            canResume = pack?.canResumeReviewer(with: provider.type) == true
        }
        // Rejections recorded inside the diff view carry the repository for review memory
        .environment(\.reviewRepoPath, repoPath)
        .environment(\.severityScheme, preloadedSeverityScheme)
        .sheet(isPresented: $showPostConfirmation) {
            PostSelectedReviewSheet(
                findingCount: pendingPostIDs.count,
                scope: pendingPostScope,
                reviewContent: reviewContent,
                canApprove: review.map { GitHubService.canApprove(author: $0.author, posterLogin: posterLogin) } ?? true,
                destination: "PR #\(prNumber) in \(repoPath)",
                threadReplyCount: reviewId.map { id in
                    pendingPostIDs.intersection(ReviewWorkspaceRegistry.shared.workspace(for: id).threadReplyTargets.keys).count
                } ?? 0
            ) { verdict, summary in
                let ids = pendingPostIDs
                Task { await postSelectedReview(ids: ids, verdict: verdict, summary: summary) }
            }
            .presentationDetents([.height(600), .large], selection: $postConfirmationDetent)
            .presentationDragIndicator(.visible)
            .presentationContentInteraction(.resizes)
        }
    }

    // MARK: - Loading View

    private var loadingView: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Loading diff...")
                .font(AppTypography.font(.subheadline))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Error View

    private func errorView(_ error: String) -> some View {
        ContentUnavailableView(
            "Unable to Load Diff",
            systemImage: "exclamationmark.triangle",
            description: Text(error)
        )
    }

    // MARK: - Empty View

    private var emptyView: some View {
        ContentUnavailableView(
            "No Changes",
            systemImage: "doc.text",
            description: Text("This PR has no file changes")
        )
    }

    private var reviewDeltaLoadingView: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Loading changes since review…")
                .font(AppTypography.font(.subheadline))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var reviewDeltaRangeHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Since review")
                .font(AppTypography.font(.headline))
            Text("Changes from reviewed commit \(review?.shortCommitSha ?? "unknown") to current PR head \(reviewDeltaHeadSha.map { String($0.prefix(7)) } ?? "loading…").")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Text("This read-only view shows commits after the saved review; Split and Unified remain available in the Diff view.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.appControlBackground)
        .accessibilityIdentifier("review-delta-range-summary")
    }

    private var reviewDiffRangePicker: some View {
        Picker("Diff", selection: Binding(
            get: { isShowingReviewDelta },
            set: { setShowingReviewDelta($0) }
        )) {
            Text("Diff")
                .tag(false)
                .accessibilityIdentifier("review-diff-range-full")
            Text("Since review")
                .tag(true)
                .accessibilityIdentifier("review-diff-range-since-review")
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 170)
        .accessibilityIdentifier("review-diff-range")
    }

    private var reviewDeltaEmptyView: some View {
        ContentUnavailableView(
            "No Changes Since Review",
            systemImage: "checkmark.circle",
            description: Text("The current PR head matches the commit covered by this review.")
        )
    }

    @ViewBuilder
    private var reviewDeltaUnavailableView: some View {
        switch reviewDeltaState {
        case .unrelatedHistory:
            ContentUnavailableView(
                "Review History Changed",
                systemImage: "arrow.trianglehead.2.clockwise.rotate.90",
                description: Text("The saved review commit is no longer the current PR history base, so Verdi cannot show a trustworthy since-review delta. Switch to Diff to return to the full PR changes.")
            )
        case .unavailable, .idle:
            ContentUnavailableView(
                "Couldn’t Load PR Changes",
                systemImage: "exclamationmark.triangle",
                description: Text("GitHub couldn’t provide the since-review comparison. Switch to Diff to return to the full PR changes.")
            )
        case .loading:
            reviewDeltaLoadingView
        case .noChanges, .available:
            ContentUnavailableView("No Changes", systemImage: "doc.text")
        }
    }

    // MARK: - Diff Content View

    private func diffContentView(_ diff: PRDiff, isReviewDelta: Bool = false) -> some View {
        HStack(spacing: 0) {
            if showsFileSidebar {
                fileSidebar(diff)
                Divider()
            }
            VStack(spacing: 0) {
                diffFilesView(diff, isReviewDelta: isReviewDelta)
                if !isReviewDelta && isSelectionEnabled && showsPostingBar {
                    postingBar
                        .padding(12)
                }
            }
        }
    }

    private func diffFilesView(_ diff: PRDiff, isReviewDelta: Bool) -> some View {
        VStack(spacing: 0) {
            // Toolbar with file picker and stats
            diffToolbar(diff, isReviewDelta: isReviewDelta)

            if isReviewDelta {
                reviewDeltaFindingsLane
            }

            Divider()

            // All-files scrollable view with lazy loading
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 16) {
                        ForEach(diff.files.prefix(visibleFileCount), id: \.displayPath) { file in
                            FileDiffSection(
                                file: file,
                                recommendations: isReviewDelta ? .constant([]) : $recommendations,
                                expandedFiles: $expandedFiles,
                                viewMode: viewMode,
                                targetLine: file.displayPath == diff.files[safe: selectedFileIndex]?.displayPath ? targetLineInView : nil,
                                isSelectable: !isReviewDelta && isSelectionEnabled,
                                store: isReviewDelta ? nil : store,
                                reviewId: isReviewDelta ? nil : reviewId,
                                prNumber: prNumber,
                                repoPath: repoPath,
                                review: isReviewDelta ? nil : review,
                                externalThreads: isReviewDelta ? [] : externalThreads(for: file),
                                externalConversationIsReviewSnapshot: conversationIsReviewSnapshot,
                                newExternalCommentIDs: newExternalCommentIDs,
                                focusedExternalThreadID: focusedExternalThreadID,
                                investigationFor: { id in investigation(for: id) },
                                progressFor: { id in center.progress[id] },
                                canResume: canResume
                            )
                            .id(file.displayPath)
                        }

                        // Sentinel for lazy loading more files
                        if visibleFileCount < diff.files.count {
                            ProgressView("Loading more files...")
                                .frame(maxWidth: .infinity)
                                .padding()
                                .onAppear {
                                    visibleFileCount = min(visibleFileCount + 3, diff.files.count)
                                }
                        }
                    }
                    .padding(.vertical)
                }
                .onAppear {
                    scrollProxy = proxy
                    // Handle any pending navigation intent (e.g., user clicked recommendation before diff loaded)
                    if let intent = navigationIntent, intent != lastProcessedIntent {
                        scrollToFileAndLine(proxy: proxy, file: initialFile, line: targetLine, diff: diff, intent: intent)
                    }
                }
                .accessibilityIdentifier("review-diff-scroll")
                .onChange(of: selectedFileIndex) { _, newIndex in
                    if let path = diff.files[safe: newIndex]?.displayPath {
                        // Ensure file is loaded
                        if newIndex >= visibleFileCount {
                            visibleFileCount = newIndex + 1
                        }
                        withAnimation {
                            proxy.scrollTo(path, anchor: .top)
                        }
                    }
                }
                // Handle navigation when intent changes (diff is already loaded at this point)
                .onChange(of: navigationIntent) { _, newIntent in
                    guard let intent = newIntent, intent != lastProcessedIntent else { return }
                    scrollToFileAndLine(proxy: proxy, file: initialFile, line: targetLine, diff: diff, intent: intent)
                }
                // Expand a file when a finding first appears on it. Any edit or checkbox replaces
                // the array, so expanding every file with a finding re-opened files you collapsed.
                .onChange(of: recommendations) { old, new in
                    expandedFiles.formUnion(Self.newlyCommented(before: old.map(\.file), after: new.map(\.file)))
                }
                .onChange(of: externalThreads) { old, threads in
                    guard showExternalComments else { return }
                    expandedFiles.formUnion(Self.newlyCommented(before: old.map(\.filePath),
                                                                after: threads.map(\.filePath)))
                    if let lastIndex = diff.files.lastIndex(where: { file in
                        threads.contains { $0.filePath == file.displayPath }
                    }) {
                        visibleFileCount = max(visibleFileCount, lastIndex + 1)
                    }
                }
                .onChange(of: showExternalComments) { _, isShowing in
                    guard isShowing else { return }
                    for thread in externalThreads {
                        if let path = thread.filePath { expandedFiles.insert(path) }
                    }
                    if let lastIndex = diff.files.lastIndex(where: { file in
                        externalThreads.contains { $0.filePath == file.displayPath }
                    }) {
                        visibleFileCount = max(visibleFileCount, lastIndex + 1)
                    }
                }
            }
        }
    }

    private var reviewDeltaFindings: [ReviewDeltaFinding] {
        guard let review else { return [] }
        let carriedIDs = Set(review.carriedRecommendationIds ?? [])
        let savedStatuses = review.findingOutcomes?.resolved ?? preloadedResolvedFindings
        var entries = savedStatuses.map {
            ReviewDeltaFinding(id: $0.id, title: $0.title, file: $0.file, line: $0.line,
                               status: $0.status, isNewInReview: false, note: $0.note)
        }
        entries += recommendations.map { finding in
            let carried = carriedIDs.contains(finding.id.uuidString)
            return ReviewDeltaFinding(
                id: finding.id.uuidString,
                title: finding.title,
                file: finding.file,
                line: finding.line,
                status: carried ? .open : nil,
                isNewInReview: review.findingOutcomes != nil && !carried,
                note: nil
            )
        }
        return entries
    }

    private var reviewDeltaFindingsLane: some View {
        let findings = reviewDeltaFindings
        return DisclosureGroup(isExpanded: $isReviewDeltaFindingsExpanded) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(findings) { finding in
                    HStack(alignment: .top, spacing: 8) {
                        Text(finding.statusLabel)
                            .font(AppTypography.font(.caption2).weight(.semibold))
                            .foregroundStyle(finding.statusColor)
                            .frame(width: 104, alignment: .leading)
                        if canNavigateToFinding(finding, in: reviewDelta) {
                            Button {
                                guard let reviewDelta, let scrollProxy, let file = finding.file else { return }
                                scrollToFileAndLine(proxy: scrollProxy, file: file, line: finding.line, diff: reviewDelta)
                            } label: {
                                Label(finding.title, systemImage: "arrow.turn.down.right")
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text(finding.title)
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if let file = finding.file {
                            Text(file + (finding.line.map { ":\($0)" } ?? ""))
                                .font(AppTypography.font(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    if let note = finding.note, !note.isEmpty {
                        Text(note)
                            .font(AppTypography.font(.caption2))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 112)
                    }
                }
            }
            .padding(.top, 6)
        } label: {
            HStack(spacing: 8) {
                Text("Previous review findings")
                    .font(AppTypography.font(.caption).weight(.semibold))
                if let sinceSha = review?.findingOutcomes?.shortSha {
                    Text("Last AI status since \(sinceSha)")
                        .font(AppTypography.font(.caption2))
                        .foregroundStyle(.secondary)
                } else {
                    Text("Statuses not refreshed")
                        .font(AppTypography.font(.caption2))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(findings.count)")
                    .font(AppTypography.font(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 7)
        .background(Color.appControlBackground)
        .accessibilityIdentifier("review-delta-findings-lane")
    }

    private func canNavigateToFinding(_ finding: ReviewDeltaFinding, in diff: PRDiff?) -> Bool {
        guard let diff, let file = finding.file else { return false }
        guard let fileDiff = diff.files.first(where: { $0.displayPath == file }) else { return false }
        guard let line = finding.line else { return true }
        return fileDiff.hunks.contains { hunk in
            hunk.lines.contains { $0.newLineNumber == line }
        }
    }

    private func setShowingReviewDelta(_ shouldShow: Bool) {
        isShowingReviewDelta = shouldShow
        guard shouldShow, reviewDelta == nil, !isLoadingReviewDelta else { return }
        Task { await loadReviewDelta() }
    }

    private func loadReviewDelta() async {
        guard let previousSha = review?.commitSha, !previousSha.isEmpty else {
            reviewDeltaState = .unavailable
            return
        }
        isLoadingReviewDelta = true
        reviewDeltaState = .loading
        defer { isLoadingReviewDelta = false }

        do {
            let commits = try await GitHubService.fetchPRCommitRange(prNumber: prNumber, repoPath: repoPath)
            reviewDeltaHeadSha = commits.headSha
            switch await DeltaDiff.readOnlyComparisonFromGitHub(
                repoPath: repoPath,
                previousSha: previousSha,
                headSha: commits.headSha
            ) {
            case .changes(let diffText, _):
                let parsed = PRDiff(files: DiffParser.parse(diffText))
                reviewDelta = parsed
                reviewDeltaState = .available
                visibleFileCount = min(3, parsed.files.count)
                expandedFiles = []
            case .noChanges:
                reviewDelta = PRDiff(files: [])
                reviewDeltaState = .noChanges
            case .unrelatedHistory:
                reviewDelta = nil
                reviewDeltaState = .unrelatedHistory
            case .unavailable:
                reviewDelta = nil
                reviewDeltaState = .unavailable
            }
        } catch {
            reviewDelta = nil
            reviewDeltaState = .unavailable
        }
    }

    /// Files that gained their first finding or thread, the only ones a change should expand
    nonisolated static func newlyCommented(before: [String?], after: [String?]) -> Set<String> {
        Set(after.compactMap { $0 }).subtracting(before.compactMap { $0 })
    }

    /// Two-phase scroll: first scroll to file (forces LazyVStack to render), then to line
    /// Uses intent parameter to track which navigation request we're processing
    private func scrollToFileAndLine(proxy: ScrollViewProxy, file: String?, line: Int?, diff: PRDiff,
                                     intent: UUID? = nil, targetID: String? = nil) {
        guard let file = file else { return }

        // Mark this intent as processed to prevent re-scrolling on tab switch
        if let intent = intent {
            lastProcessedIntent = intent
        }

        // Ensure target file is expanded (auto-expand when navigating)
        expandedFiles.insert(file)

        // Ensure file is in visible range
        if let index = diff.files.firstIndex(where: { $0.displayPath == file }) {
            selectedFileIndex = index
            if index >= visibleFileCount {
                visibleFileCount = index + 1
            }
        }

        scrollTask?.cancel()
        scrollTask = Task { @MainActor in
            // Phase 1: Scroll to file header (forces outer LazyVStack to render the section)
            proxy.scrollTo(file, anchor: .top)

            guard let targetID = targetID ?? line.map({ "\(file)-line-\($0)" }) else { return }
            targetLineInView = line

            // Phase 2: Multiple scroll attempts with progressive delays.
            // After Phase 1 renders the file section, VStack (not LazyVStack) renders all hunks
            // immediately. But SwiftUI still needs layout passes to finalize element positions.
            for delay in [200, 400, 600] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                withAnimation(.easeInOut(duration: 0.3)) {
                    proxy.scrollTo(targetID, anchor: .center)
                }
            }
        }
    }

    // MARK: - Toolbar

    private func scrollToExternalThread(_ thread: ReviewConversationThread) {
        guard let diff, let scrollProxy, let file = thread.filePath else { return }
        showExternalComments = true
        focusedExternalThreadID = thread.id
        scrollToFileAndLine(proxy: scrollProxy, file: file, line: thread.line, diff: diff,
                            targetID: "external-\(thread.id)")
    }

    private var showsPostingBar: Bool {
        selectedRecommendationCount > 0 || isPostingReview || reviewPostingError != nil || reviewPostingNotice != nil
            || reviewPostingSuccess
    }

    /// The same bar as the findings list: present only while there is something to post or report
    private var postingBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let reviewPostingError {
                AppNotice(title: "Could not post selected comments", message: reviewPostingError,
                          tone: .destructive, onDismiss: { self.reviewPostingError = nil })
            }
            if let reviewPostingNotice {
                AppNotice(title: "Some findings left their lines", message: reviewPostingNotice,
                          tone: .warning, onDismiss: { self.reviewPostingNotice = nil })
            }
            if reviewPostingSuccess {
                AppNotice(title: "Comments posted", tone: .success)
                    .task {
                        try? await Task.sleep(for: .seconds(3))
                        reviewPostingSuccess = false
                    }
            }
            if selectedRecommendationCount > 0 || isPostingReview {
                HStack(spacing: 8) {
                    Text("\(selectedRecommendationCount) selected")
                        .font(AppTypography.font(.callout).weight(.semibold))
                    Button("Select all") {
                        for index in recommendations.indices where !recommendations[index].isApplied {
                            recommendations[index].isApproved = true
                        }
                    }
                    .disabled(recommendations.allSatisfy { $0.isApproved || $0.isApplied })
                    Button("Clear") {
                        for index in recommendations.indices where !recommendations[index].isApplied {
                            recommendations[index].isApproved = false
                        }
                    }
                    .disabled(selectedRecommendationCount == 0)
                    Spacer(minLength: 8)
                    Button {
                        requestPost(ids: Set(recommendations.filter { $0.isApproved && !$0.isApplied }.map(\.id)),
                                    scope: "across all files")
                    } label: {
                        if isPostingReview {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Post Selected (\(selectedRecommendationCount))", systemImage: "paperplane.fill")
                        }
                    }
                    .buttonStyle(.consistentPrimary)
                    .disabled(selectedRecommendationCount == 0 || isPostingReview || isDraftingThreadReply)
                    .accessibilityIdentifier("diff-post-selected")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.appControlBackground, in: .rect(cornerRadius: AppCornerRadius.card, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                        .stroke(Color.secondary.opacity(0.2), lineWidth: AppStroke.hairline)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("diff-selection-bar")
    }

    /// Every changed file with its size and markers, so the reader can see the whole PR at once
    private func fileSidebar(_ diff: PRDiff) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            let additions = diff.files.reduce(0) { $0 + $1.additions }
            let deletions = diff.files.reduce(0) { $0 + $1.deletions }
            Text("\(diff.filesChanged) files · +\(additions) −\(deletions)")
                .font(.appMetadata)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(diff.files.indices, id: \.self) { index in
                        fileSidebarRow(diff.files[index], isSelected: index == selectedFileIndex) {
                            selectedFileIndex = index
                            expandedFiles.insert(diff.files[index].displayPath)
                        }
                    }
                }
                .padding(6)
            }
        }
        .frame(width: 260)
        .background(Color.appControlBackground)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("diff-file-list")
    }

    private func fileSidebarRow(_ file: FileDiff, isSelected: Bool, select: @escaping () -> Void) -> some View {
        let name = file.displayPath.split(separator: "/").last.map(String.init) ?? file.displayPath
        let folder = file.displayPath.dropLast(name.count).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let findings = recommendationCount(for: file)
        let comments = externalThreads.filter { $0.filePath == file.displayPath }.count
        return Button(action: select) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                fileStatusBadge(file.statusIndicator)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name)
                        .font(AppTypography.font(.callout, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !folder.isEmpty {
                        Text(folder)
                            .font(.appFinePrint)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
                Spacer(minLength: 4)
                if findings > 0 {
                    AppStatusBadge(label: "\(findings)", systemImage: "exclamationmark.bubble", tone: .warning)
                        .help("\(findings) Verdi finding\(findings == 1 ? "" : "s")")
                }
                if comments > 0 {
                    AppStatusBadge(label: "\(comments)", systemImage: "bubble.left.and.text.bubble.right",
                                   tone: .discussion)
                        .help("\(comments) GitHub thread\(comments == 1 ? "" : "s")")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background(isSelected ? Color.appAction.opacity(0.12) : .clear,
                    in: .rect(cornerRadius: AppCornerRadius.compact, style: .continuous))
        .help("\(file.displayPath) · +\(file.additions) −\(file.deletions)")
        .accessibilityLabel("\(file.displayPath), \(findings) findings, \(comments) GitHub threads")
        .accessibilityIdentifier("diff-file-\(file.displayPath)")
    }

    /// A reply chosen in the findings list is still being drafted
    private var isDraftingThreadReply: Bool {
        reviewId.map { ReviewWorkspaceRegistry.shared.workspace(for: $0).isDraftingThreadReply } ?? false
    }

    private func requestPost(ids: Set<UUID>, scope: String) {
        guard !ids.isEmpty, !isPostingReview, !isDraftingThreadReply else { return }
        pendingPostIDs = ids
        pendingPostScope = scope
        if confirmBeforePosting {
            showPostConfirmation = true
        } else {
            Task { await postSelectedReview(ids: ids, verdict: .comment, summary: nil) }
        }
    }

    private func postSelectedReview(ids: Set<UUID>, verdict: GitHubService.ReviewVerdict, summary: String?) async {
        // A second Return or click must not post the same review twice
        guard !isPostingReview else { return }
        let toPost = ReviewPostingSelection.eligible(recommendations).filter { ids.contains($0.id) }
        guard !toPost.isEmpty, let store, let reviewId else { return }
        isPostingReview = true
        reviewPostingError = nil
        reviewPostingNotice = nil
        reviewPostingSuccess = false
        defer { isPostingReview = false }

        let coordinator = ReviewPostingCoordinator.live(
            prNumber: prNumber,
            repoPath: repoPath,
            severityScheme: SeveritySchemeSettings.scheme(forRepoPath: repoPath),
            knownCommitSha: review?.commitSha
        )
        // Chosen in the findings list; the diff window posts them the same way
        let threadReplies = ReviewWorkspaceRegistry.shared.workspace(for: reviewId).threadReplies
        let outcome = await coordinator.post(toPost, verdict: verdict, summary: summary,
                                             threadReplies: threadReplies)

        if !outcome.postedIds.isEmpty {
            let postedIDs = Set(outcome.postedIds)
            let posted = recommendations.filter { postedIDs.contains($0.id) }
            recommendations = ReviewPostingSelection.applying(postedIds: outcome.postedIds, to: recommendations)
            FeedbackStore.shared.addAcceptances(posted, repoPath: repoPath, prURL: review?.prURL.absoluteString,
                                                reviewId: reviewId)
            store.markRecommendationsPosted(reviewId: reviewId,
                                            recommendationIds: posted.map { $0.id.uuidString },
                                            verdict: outcome.postedVerdict?.rawValue,
                                            commentIds: outcome.commentIds)
        }
        for message in outcome.errors {
            Logger.error("PostComment", "Posting failed on #\(prNumber) in \(repoPath)", context: ["detail": message])
        }
        reviewPostingNotice = outcome.movedOffLineNotice
        reviewPostingError = outcome.postingError
        reviewPostingSuccess = outcome.postingError == nil && !outcome.postedIds.isEmpty
    }

    private func diffToolbar(_ diff: PRDiff, isReviewDelta: Bool) -> some View {
        HStack(spacing: 12) {
            // Searchable file picker (jump to file). The sidebar replaces it in the diff window.
            if showsFileSidebar {
                EmptyView()
            } else if diff.files.count > 1 {
                Button {
                    showFilePicker = true
                } label: {
                    HStack(spacing: 6) {
                        if let file = diff.files[safe: selectedFileIndex] {
                            fileStatusBadge(file.statusIndicator)
                            Text(PathFormatting.shortenPath(file.displayPath, depth: FeatureFlags.shared.filePathDisplayDepth))
                                .font(AppTypography.font(.callout, design: .monospaced))
                                .lineLimit(1)
                            if diffToolbarLayout == .compact {
                                Text("\(selectedFileIndex + 1) of \(diff.files.count)")
                                    .font(AppTypography.font(.caption))
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text("Select file...")
                        }
                        Image(systemName: "chevron.down")
                            .font(AppTypography.font(.caption))
                    }
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showFilePicker) {
                    filePickerPopover(diff)
                }
            } else if let file = diff.files.first {
                HStack(spacing: 6) {
                    fileStatusBadge(file.statusIndicator)
                    Text(PathFormatting.shortenPath(file.displayPath, depth: FeatureFlags.shared.filePathDisplayDepth))
                        .font(AppTypography.font(.callout, design: .monospaced))
                }
            }

            Spacer()

            if diffToolbarLayout == .compact {
                compactViewMenu(isReviewDelta: isReviewDelta)
            } else {
                classicViewControls(diff, isReviewDelta: isReviewDelta)
            }

            // Recommendation count with dropdown; the diff window lists findings in its inspector
            if !isReviewDelta && !recommendations.isEmpty && showsFindingsMenu {
                findingsMenu
            }

            if let windowControls {
                windowControlButtons(windowControls)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(Color.appControlBackground)
    }

    /// Split or Unified, Diff or Since review, and the GitHub comments, in one menu
    private func compactViewMenu(isReviewDelta: Bool) -> some View {
        Menu {
            Picker("Layout", selection: $viewMode) {
                ForEach(DiffViewMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.inline)

            if review?.commitSha != nil {
                Picker("Compare", selection: Binding(
                    get: { isShowingReviewDelta },
                    set: { setShowingReviewDelta($0) }
                )) {
                    Text("Diff").tag(false)
                    Text("Since review").tag(true)
                }
                .pickerStyle(.inline)
            }

            if !isReviewDelta && !externalThreads.isEmpty {
                Section("GitHub comments") {
                    Toggle("Show inline comments in diff", isOn: $showExternalComments)
                    Menu("Jump to comment") { externalThreadJumpButtons }
                }
            }
        } label: {
            Label(compactViewMenuTitle(isReviewDelta: isReviewDelta), systemImage: "slider.horizontal.3")
                .font(AppTypography.font(.callout))
        }
        .fixedSize()
        .help("Layout, comparison and GitHub comments")
        .accessibilityIdentifier("review.diff.view-menu")
    }

    private func compactViewMenuTitle(isReviewDelta: Bool) -> String {
        var parts = [viewMode.rawValue]
        if review?.commitSha != nil { parts.append(isShowingReviewDelta ? "Since review" : "Diff") }
        if !isReviewDelta && !externalThreads.isEmpty { parts.append("\(externalThreads.count) GitHub") }
        return parts.joined(separator: " · ")
    }

    private func externalThreadJumpTitle(_ thread: ReviewConversationThread) -> String {
        let author = thread.comments.first?.author ?? "GitHub reviewer"
        let path = PathFormatting.shortenPath(thread.filePath ?? "", depth: FeatureFlags.shared.filePathDisplayDepth)
        return "\(author) · \(path):\(thread.line ?? 0)"
    }

    @ViewBuilder
    private var externalThreadJumpButtons: some View {
        ForEach(navigableExternalThreads) { thread in
            Button {
                scrollToExternalThread(thread)
            } label: {
                Label {
                    Text(externalThreadJumpTitle(thread))
                } icon: {
                    Image(systemName: thread.comments.first?.authorKind == .bot ? "cpu" : "person.circle")
                }
            }
        }
        if navigableExternalThreads.isEmpty {
            Text("No comments on changed files")
        }
    }

    @ViewBuilder
    private func classicViewControls(_ diff: PRDiff, isReviewDelta: Bool) -> some View {
        // View mode toggle
        Picker("", selection: $viewMode) {
            ForEach(DiffViewMode.allCases) { mode in
                Text(mode.rawValue)
                    .tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 130)

        if review?.commitSha != nil { reviewDiffRangePicker }

        if !isReviewDelta && !externalThreads.isEmpty {
            Menu {
                externalThreadJumpButtons
                Divider()
                Toggle("Show inline comments in diff", isOn: $showExternalComments)
                    .accessibilityIdentifier("review.diff.external-comments-toggle")
            } label: {
                Label("\(externalThreads.count) external", systemImage: "bubble.left.and.text.bubble.right")
                    .font(AppTypography.font(.caption))
            }
            .controlSize(.small)
            .help(conversationIsReviewSnapshot
                  ? "Jump to GitHub comments captured when this review started"
                  : "Jump to current GitHub comments for this older review")
            .accessibilityIdentifier("review.diff.external-comments-menu")
        }

        // Total stats: files count. The sidebar shows it in the diff window.
        if !showsFileSidebar {
            HStack(spacing: 4) {
                Image(systemName: "doc.on.doc")
                    .foregroundStyle(.secondary)
                Text("\(diff.filesChanged) files")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var findingsMenu: some View {
        Menu {
            ForEach(recommendations) { rec in
                Button {
                    scrollToRecommendation(rec)
                } label: {
                    // A posted finding shows the same mark as on its card, in place of its severity
                    Label(rec.title, systemImage: rec.isApplied ? "checkmark.circle.fill" : rec.severity.icon)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.bubble")
                    .foregroundStyle(Color.appWarning)
                Text("\(recommendations.count) recs")
                    .font(AppTypography.font(.caption))
            }
        }
    }

    private func windowControlButtons(_ controls: DiffWindowControls) -> some View {
        HStack(spacing: 6) {
            ExpandableIconButton(
                controls.showsFileList ? "Hide Files" : "Show Files",
                systemImage: "sidebar.leading",
                accessibilityIdentifier: "diff-files-toggle",
                action: controls.toggleFileList
            )
            .help(controls.showsFileList ? "Hide the list of changed files" : "List the changed files beside the diff")
            ExpandableIconButton(
                "Verification history",
                systemImage: "chart.bar.doc.horizontal",
                accessibilityIdentifier: "verification-history",
                action: controls.showVerificationHistory
            )
            .help("Verification history")
            ExpandableIconButton(
                controls.showsInspector ? "Hide Inspector" : "Show Inspector",
                systemImage: "sidebar.trailing",
                accessibilityIdentifier: "diff-inspector-toggle",
                action: controls.toggleInspector
            )
            .help(controls.showsInspector ? "Hide findings and discussion" : "Show findings and discussion")
        }
        .fixedSize()
    }

    // MARK: - Searchable File Picker Popover

    @ViewBuilder
    private func filePickerPopover(_ diff: PRDiff) -> some View {
        VStack(spacing: 0) {
            // Search field at top
            TextField("Search files...", text: $fileSearchText)
                .textFieldStyle(.roundedBorder)
                .padding()

            Divider()

            // Scrollable file list
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(filteredFiles, id: \.displayPath) { file in
                        Button {
                            if let index = diff.files.firstIndex(where: { $0.displayPath == file.displayPath }) {
                                selectedFileIndex = index
                            }
                            showFilePicker = false
                            fileSearchText = ""
                        } label: {
                            HStack {
                                Text("[\(file.statusIndicator)]")
                                    .font(AppTypography.font(.caption, design: .monospaced))
                                    .foregroundStyle(statusTone(file.statusIndicator).foreground)
                                Text(PathFormatting.shortenPath(file.displayPath, depth: FeatureFlags.shared.filePathDisplayDepth))
                                    .font(AppTypography.font(.body, design: .monospaced))
                                    .lineLimit(1)
                                Spacer()
                                // Stats
                                HStack(spacing: 4) {
                                    Text("+\(file.additions)")
                                        .foregroundStyle(Color.appSuccess)
                                    Text("-\(file.deletions)")
                                        .foregroundStyle(Color.appError)
                                }
                                .font(AppTypography.font(.caption))
                                .fontDesign(.monospaced)
                                // Recommendation count badge
                                if recommendationCount(for: file) > 0 {
                                    Text("\(recommendationCount(for: file))")
                                        .font(AppTypography.font(.caption2))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.appWarning.opacity(0.2))
                                        .foregroundStyle(Color.appWarning)
                                        .clipShape(.rect(cornerRadius: AppCornerRadius.compact, style: .continuous))
                                }
                            }
                            .padding(.horizontal)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .background(
                            diff.files[safe: selectedFileIndex]?.displayPath == file.displayPath
                                ? Color.appAction.opacity(0.1)
                                : Color.clear
                        )
                    }
                }
            }
            .frame(maxHeight: 400)
        }
        .frame(width: 600)
    }

    // MARK: - Scroll to Recommendation

    private func scrollToRecommendation(_ rec: PRRecommendation) {
        guard let file = rec.file, let diff = diff, let proxy = scrollProxy else { return }

        // Use two-phase scroll for toolbar dropdown navigation
        scrollToFileAndLine(proxy: proxy, file: file, line: rec.line, diff: diff)
    }

    // MARK: - File Status Badge

    @ViewBuilder
    private func fileStatusBadge(_ status: String) -> some View {
        AppStatusBadge(label: status, tone: statusTone(status), monospaced: true)
    }

    private func statusTone(_ status: String) -> AppStatusTone {
        switch status {
        case "A": return .success
        case "D": return .destructive
        case "R": return .action
        default: return .warning
        }
    }

    // MARK: - Binary File View

    private func binaryFileView(_ file: FileDiff) -> some View {
        ContentUnavailableView(
            "Binary File",
            systemImage: "doc.fill",
            description: Text("\(file.displayPath) is a binary file and cannot be displayed")
        )
    }

    // MARK: - File Expansion

    /// Initialize expansion state based on which files have recommendations
    /// Only expands files that have at least one recommendation, keeping others collapsed
    private func initializeFileExpansion(_ diff: PRDiff) {
        var filesToExpand = Set(recommendations.compactMap { $0.file })
        if showExternalComments {
            filesToExpand.formUnion(externalThreads.compactMap(\.filePath))
        }
        expandedFiles = filesToExpand
    }

    // MARK: - Load Diff

    /// The live result wins over the saved one, as in the recommendation list
    private func investigation(for id: UUID) -> FindingInvestigation? {
        FindingInvestigation.current(for: id, live: center.results, saved: savedInvestigations)
    }

    private func loadDiff() async {
        isLoading = true
        errorMessage = nil
        diff = nil
        selectedFileIndex = 0

        do {
            let loadedDiff = try await DiffFetcher.fetchCachedParsedDiff(
                prNumber: prNumber,
                repoPath: repoPath,
                commitSha: commitSha
            )
            show(loadedDiff)
            onDiffLoaded?(loadedDiff)
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    private var diffKey: String { "\(repoPath):\(prNumber):\(commitSha ?? "")" }

    private func show(_ loadedDiff: PRDiff) {
        diff = loadedDiff
        loadedDiffKey = diffKey
        isLoading = false
        // Only files with findings start expanded
        initializeFileExpansion(loadedDiff)

        if let file = initialFile,
           let index = loadedDiff.files.firstIndex(where: { $0.displayPath == file }) {
            selectedFileIndex = index
        }

        // Every file with a finding is within the LazyVStack's loaded range
        let filesWithRecs = Set(recommendations.compactMap { $0.file })
        if let lastRecIndex = loadedDiff.files.lastIndex(where: { filesWithRecs.contains($0.displayPath) }) {
            visibleFileCount = max(visibleFileCount, lastRecIndex + 1)
        }
    }
}

@MainActor
private struct ReviewDeltaFinding: Identifiable {
    let id: String
    let title: String
    let file: String?
    let line: Int?
    let status: FindingStatus?
    let isNewInReview: Bool
    let note: String?

    var statusLabel: String {
        if isNewInReview { return "New in review" }
        switch status {
        case .addressed: return "Addressed"
        case .open: return "Still open"
        case .obsolete: return "Obsolete"
        case nil: return "Saved finding"
        }
    }

    var statusColor: Color {
        switch status {
        case .addressed: return Color.appSuccess
        case .open: return Color.appWarning
        case .obsolete: return .secondary
        case nil: return .secondary
        }
    }
}

// MARK: - File Diff Section

/// A collapsible section displaying a single file's diff with header and inline recommendations
struct FileDiffSection: View {
    let file: FileDiff
    @Binding var recommendations: [PRRecommendation]
    @Binding var expandedFiles: Set<String>
    let viewMode: DiffViewMode
    var targetLine: Int?
    var isSelectable: Bool
    var store: ReviewedPRStore?
    var reviewId: UUID?
    let prNumber: String
    let repoPath: String
    /// Set when the findings belong to a saved review, which is what Investigate needs
    var review: ReviewedPR?
    /// GitHub inline discussion captured before the review. These are read-only context and never
    /// enter the recommendation selection/posting flow.
    var externalThreads: [ReviewConversationThread] = []
    var externalConversationIsReviewSnapshot = true
    var newExternalCommentIDs: Set<String> = []
    var focusedExternalThreadID: String?
    var investigationFor: (UUID) -> FindingInvestigation? = { _ in nil }
    var progressFor: (UUID) -> InvestigationProgress? = { _ in nil }
    var canResume = false


    /// Whether this file section is expanded (computed from parent state)
    private var isExpanded: Bool {
        expandedFiles.contains(file.displayPath)
    }

    /// Toggle expansion state in parent
    private func toggleExpanded() {
        withAnimation(.easeInOut(duration: 0.2)) {
            if expandedFiles.contains(file.displayPath) {
                expandedFiles.remove(file.displayPath)
            } else {
                expandedFiles.insert(file.displayPath)
            }
        }
    }

    private var fileRecommendations: [PRRecommendation] {
        recommendations.filter { $0.file == file.displayPath }
    }

    /// Threads can retain their original GitHub line after later edits remove that line from the
    /// patch. Keep them visible and explicitly unplaced instead of silently losing context.
    private var unplacedExternalThreads: [ReviewConversationThread] {
        let currentLines = Set(file.hunks.flatMap(\.lines).compactMap(\.newLineNumber))
        return externalThreads.filter { thread in
            guard let line = thread.line else { return true }
            return !currentLines.contains(line)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // File header
            fileHeader

            if isExpanded {
                // Diff content
                if file.isBinary {
                    binaryFileView
                } else {
                    SideBySideDiffView(
                        file: file,
                        recommendations: $recommendations,
                        viewMode: viewMode,
                        targetLine: targetLine,
                        isSelectable: isSelectable,
                        isEmbedded: true,
                        store: store,
                        review: review,
                        externalThreads: externalThreads,
                        externalConversationIsReviewSnapshot: externalConversationIsReviewSnapshot,
                        newExternalCommentIDs: newExternalCommentIDs,
                        focusedExternalThreadID: focusedExternalThreadID,
                        investigationFor: investigationFor,
                        progressFor: progressFor,
                        canResume: canResume
                    )
                }

                if !unplacedExternalThreads.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("External comments without a current line", systemImage: "arrow.triangle.branch")
                            .font(AppTypography.font(.caption).weight(.semibold))
                            .foregroundStyle(Color.appRepository)
                        Text(externalConversationIsReviewSnapshot
                             ? "These comments were captured at review time, but their original line is not present in this diff."
                             : "These current GitHub comments refer to a line that is not present in this diff.")
                            .font(AppTypography.font(.caption))
                            .foregroundStyle(.secondary)
                        ForEach(unplacedExternalThreads) { thread in
                            UnplacedExternalThreadCard(
                                thread: thread,
                                isReviewSnapshot: externalConversationIsReviewSnapshot
                            )
                            .id("external-\(thread.id)")
                        }
                    }
                    .padding(12)
                    .background(Color.appRepository.opacity(0.04))
                }
            }
        }
        .background(Color.appEditorBackground)
        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                .stroke(Color.appSeparator, lineWidth: 1)
        )
        .padding(.horizontal)
    }

    // MARK: - File Header

    private var fileHeader: some View {
        Button {
            toggleExpanded()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)

                fileStatusBadge(file.statusIndicator)

                Text(PathFormatting.shortenPath(file.displayPath, depth: FeatureFlags.shared.filePathDisplayDepth))
                    .font(AppTypography.font(.callout, design: .monospaced))
                    .lineLimit(1)
                    .foregroundStyle(.primary)

                Spacer()

                // Stats
                HStack(spacing: 8) {
                    Text("+\(file.additions)")
                        .foregroundStyle(Color.appSuccess)
                    Text("-\(file.deletions)")
                        .foregroundStyle(Color.appError)
                }
                .font(AppTypography.font(.caption))
                .fontDesign(.monospaced)

                // Recommendation count badge
                if !fileRecommendations.isEmpty {
                    HStack(spacing: 2) {
                        Image(systemName: "exclamationmark.bubble")
                        Text("\(fileRecommendations.count)")
                    }
                    .font(AppTypography.font(.caption2))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.appWarning.opacity(0.2))
                    .foregroundStyle(Color.appWarning)
                    .clipShape(.rect(cornerRadius: AppCornerRadius.compact, style: .continuous))
                }

                if !externalThreads.isEmpty {
                    HStack(spacing: 2) {
                        Image(systemName: "bubble.left.and.text.bubble.right")
                        Text("\(externalThreads.count)")
                    }
                    .font(AppTypography.font(.caption2))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.appRepository.opacity(0.12))
                    .foregroundStyle(Color.appRepository)
                    .clipShape(.rect(cornerRadius: AppCornerRadius.compact, style: .continuous))
                    .help(externalConversationIsReviewSnapshot
                          ? "External GitHub discussion captured at review time"
                          : "Current GitHub discussion for this older review")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(Color.appControlBackground)
    }

    // MARK: - File Status Badge

    @ViewBuilder
    private func fileStatusBadge(_ status: String) -> some View {
        AppStatusBadge(label: status, tone: statusTone(status), monospaced: true)
    }

    private func statusTone(_ status: String) -> AppStatusTone {
        switch status {
        case "A": return .success
        case "D": return .destructive
        case "R": return .action
        default: return .warning
        }
    }

    // MARK: - Binary File View

    private var binaryFileView: some View {
        ContentUnavailableView(
            "Binary File",
            systemImage: "doc.fill",
            description: Text("\(file.displayPath) is a binary file and cannot be displayed")
        )
        .frame(height: 150)
    }

}

/// Confirms the posting scope and lets the reviewer read the exact optional summary before sending.
struct PostSelectedReviewSheet: View {
    let findingCount: Int
    let scope: String
    let reviewContent: String
    let canApprove: Bool
    /// Where the review goes, for example "PR #3 in owner/repo"; named so the reader can check it
    var destination: String?
    var initialVerdict: GitHubService.ReviewVerdict = .comment
    /// How many of the findings go up as replies in threads other reviewers started
    var threadReplyCount = 0
    let onPost: (GitHubService.ReviewVerdict, String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var includeSummary = false
    @State private var verdict: GitHubService.ReviewVerdict = .comment
    @State private var summaryDraft = ""
    @State private var summaryMode: SummaryMode = .preview

    private enum SummaryMode: String, CaseIterable {
        case preview = "Preview"
        case edit = "Edit"
    }

    private var summary: String {
        ReviewMarkdownParser.prose(from: reviewContent)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Post \(findingCount) selected \(findingCount == 1 ? "finding" : "findings")?")
                .font(AppTypography.font(.title2).bold())
            Text("These selected findings \(scope) will be sent to GitHub as one review"
                 + (destination.map { " on \($0)." } ?? "."))
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("post-destination")
            if threadReplyCount > 0 {
                Text(threadReplyCount == 1
                     ? "1 of them is posted as a reply in another reviewer's thread, not in the review."
                     : "\(threadReplyCount) of them are posted as replies in other reviewers' threads, not in the review.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("post-thread-replies")
            }

            Picker("Review verdict", selection: $verdict) {
                Text("Comment").tag(GitHubService.ReviewVerdict.comment)
                if canApprove {
                    Text("Approve").tag(GitHubService.ReviewVerdict.approve)
                }
                Text("Request changes").tag(GitHubService.ReviewVerdict.requestChanges)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("post-review-verdict")

            Toggle("Also include the written summary", isOn: $includeSummary)
                .disabled(summary.isEmpty)
                .accessibilityIdentifier("post-include-summary")
            if summary.isEmpty {
                Text("This review has no written summary to include.")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            } else {
                HStack {
                    // The preview shows the whole written review, which lists every finding. With
                    // the toggle off it read as the payload, against a title that said one finding.
                    Text(includeSummary ? "Summary to post" : "Written summary, not included")
                        .font(AppTypography.font(.headline))
                        .foregroundStyle(includeSummary ? .primary : .secondary)
                    Spacer()
                    Picker("Summary view", selection: $summaryMode) {
                        ForEach(SummaryMode.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 160)
                    .accessibilityIdentifier("post-summary-mode")
                }
                Group {
                    switch summaryMode {
                    case .preview:
                        ScrollView {
                            MarkdownText(markdown: summaryDraft, emptyMessage: "Nothing to preview")
                                .padding(12)
                        }
                        .accessibilityIdentifier("post-summary-preview")
                    case .edit:
                        TextEditor(text: $summaryDraft)
                            .font(AppTypography.font(.body))
                            .accessibilityIdentifier("post-summary-editor")
                    }
                }
                .frame(minHeight: 280, maxHeight: .infinity)
                .layoutPriority(1)
                .background(Color.appControlBackground)
                .clipShape(.rect(cornerRadius: AppCornerRadius.card))
                .opacity(includeSummary ? 1 : 0.45)
                Text(includeSummary
                     // The summary is the whole written review, so it can name findings that
                     // are not selected; said here, because nothing else on the sheet does.
                     ? "This text is the whole written review and can name findings you did not select. "
                        + "Edit changes only this copy, not the saved review."
                     : "Only the selected \(findingCount == 1 ? "finding is" : "findings are") posted, as inline comments. "
                        + "Turn on the summary to post this text too.")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("cancel-post-selected")
                Button("Post \(findingCount) Selected") {
                    let editedSummary = summaryDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    onPost(verdict, includeSummary && !editedSummary.isEmpty ? editedSummary : nil)
                    dismiss()
                }
                .buttonStyle(.consistentPrimary)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("confirm-post-selected")
            }
        }
        .padding(20)
        .frame(minWidth: 700, minHeight: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("post-confirmation-sheet")
        .onAppear {
            summaryDraft = summary
            verdict = initialVerdict == .approve && !canApprove ? .comment : initialVerdict
        }
    }
}

/// External discussion whose original GitHub line can no longer be placed in the rendered patch.
/// It deliberately has no finding controls or severity styling.
private struct UnplacedExternalThreadCard: View {
    let thread: ReviewConversationThread
    let isReviewSnapshot: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "bubble.left.and.text.bubble.right")
                    .foregroundStyle(Color.appRepository)
                Text(thread.comments.first?.author ?? "GitHub reviewer")
                    .font(AppTypography.font(.caption).weight(.semibold))
                if thread.comments.first?.authorKind == .bot {
                    AppStatusBadge(label: "Bot", tone: .neutral)
                }
                AppStatusBadge(label: thread.isOutdated ? "Outdated" : "Location changed", tone: .neutral)
                AppStatusBadge(label: isReviewSnapshot ? "At review time" : "Current GitHub", tone: .neutral)
                if let line = thread.line {
                    Text("formerly L\(line)")
                        .font(AppTypography.font(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(Array(thread.comments.enumerated()), id: \.element.id) { index, comment in
                if index > 0 { Divider() }
                MarkdownText(markdown: comment.body, emptyMessage: "No comment text")
            }
        }
        .padding(10)
        .background(Color.appRepository.opacity(0.07))
        .clipShape(.rect(cornerRadius: AppCornerRadius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous)
                .stroke(Color.appRepository.opacity(0.22), lineWidth: AppStroke.hairline)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("External GitHub conversation by \(thread.comments.map(\.author).joined(separator: ", ")) with changed location")
        .accessibilityIdentifier("diff-external-thread-\(thread.id)")
    }
}

// MARK: - Array Safe Subscript Extension

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

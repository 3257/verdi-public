import SwiftUI
import AppKit
import SessionReplayKit

/// View to display a PR review: its findings, with the diff in a window of its own
struct PRReviewView: View {
    let review: ReviewedPR
    let store: ReviewedPRStore
    var isSheet: Bool = false  // Only show close button when presented as sheet

    @State private var showReviewEffort = false
    @State private var paletteActions = ReviewPaletteActions()
    @AppStorage(LayoutOptions.reviewScreenKey) private var reviewLayout = ReviewScreenLayout.classic
    @AppStorage(LayoutOptions.reviewHeaderKey) private var headerLayout = ReviewHeaderLayout.classic

    private let featureFlags = FeatureFlags.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow

    /// Shared with the diff window, so both show the same selections and posted marks
    private var workspace: ReviewWorkspace { ReviewWorkspaceRegistry.shared.workspace(for: review.id) }
    private var recommendations: [PRRecommendation] { workspace.findingState.recommendations }
    private var reviewContent: String { workspace.reviewContent }

    var body: some View {
        let workspace = workspace
        VStack(alignment: .leading, spacing: 0) {
            header(workspace)
                .padding()
                .background(Color.appControlBackground)

            Divider()

            Group {
                if !recommendations.isEmpty || review.findingOutcomes != nil {
                    RecommendationListView(
                        prNumber: review.prNumber,
                        repoPath: review.repoPath,
                        reviewId: review.id,
                        store: store,
                        workspace: workspace,
                        onNavigateToFile: openDiff,
                        review: review,
                        reviewContent: reviewContent,
                        preloadedResolvedFindings: workspace.resolvedFindings,
                        conversation: workspace.conversation(for: review),
                        preloadedInvestigations: workspace.investigations,
                        preloadedContextPack: workspace.contextPack,
                        preloadedSeverityScheme: workspace.severityScheme
                    )
                    .padding()
                } else if workspace.isLoaded, !reviewContent.isEmpty {
                    // With nothing to post, the post sheet never shows the notes, so show them here
                    VStack(spacing: 0) {
                        ReviewSummaryView(content: reviewContent, onNavigateToFile: openDiff,
                                          parsedBlocks: workspace.proseBlocks)
                            .accessibilityIdentifier("review-notes-without-findings")
                        // No findings: approving is how this review is finished on GitHub
                        ApproveReviewBar(reviewId: review.id, store: store, onShowInDiff: openDiff)
                            .padding()
                    }
                } else if workspace.isLoaded {
                    ContentUnavailableView(
                        "No Recommendations",
                        systemImage: "list.bullet.clipboard",
                        description: Text("This review has no actionable recommendations")
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .task(id: review.id) {
            await workspace.load(review, store: store)
        }
        .task(id: review.id) {
            await workspace.loadLegacyConversation(for: review)
        }
        .focusedSceneValue(\.reviewPaletteActions, paletteActions.updating { paletteItems(workspace) })
        .sheet(isPresented: $showReviewEffort) {
            if let effort = review.effort {
                SavedReviewEffortSheet(effort: effort, usage: review.usage)
            }
        }
        .trackScreen(AppScreen.github(.prReview(
            prNumber: Int(review.prNumber) ?? 0,
            repo: review.repoPath
        )))
    }

    // MARK: - Header

    /// Title on one line, everything else on one quiet line with the actions at its end
    @ViewBuilder
    private func header(_ workspace: ReviewWorkspace) -> some View {
        if reviewLayout == .tidy {
            tidyHeader(workspace)
        } else {
            classicHeader(workspace)
        }
    }

    /// The tidy layout: actions first, then the title on its own line and one quiet metadata line
    private func tidyHeader(_ workspace: ReviewWorkspace) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Spacer(minLength: 8)
                actions(workspace)
                if isSheet {
                    ExpandableIconButton("Cancel", systemImage: "xmark") {
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                ReviewStateIcon(review: review)
                    .font(AppTypography.font(.title3))
                Text(review.prTitle)
                    .font(AppTypography.font(.title3).weight(.semibold))
                    .lineLimit(2)
            }
            // One line when it fits. The details never shrink, so without the fallbacks a narrow
            // column made the whole screen wider than the window and squeezed the fate badge.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    tidyNumber
                    Text("·").foregroundStyle(.tertiary)
                    metadata
                }
                VStack(alignment: .leading, spacing: 4) {
                    tidyNumber
                    wrappingMetadata
                }
            }
            ContinueInTerminalMessage(review: review)
            if workspace.contextPack?.reviewedWithoutLocalClone == true {
                LocalCloneNotice(repoPath: review.repoPath)
            }
            ReviewEvidenceNotice(pack: workspace.contextPack)
        }
    }

    private func classicHeader(_ workspace: ReviewWorkspace) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                ReviewStateIcon(review: review)
                    .font(AppTypography.font(.title3))
                // The number, its fate and the repository read as they do in the lists
                ReviewPRNumberLink(review: review, isLink: headerLayout.linksPRNumber)
                if let fate = review.fate {
                    FateBadge(fate: fate)
                }
                Text(review.prTitle)
                    .font(AppTypography.font(.headline))
                    .lineLimit(2)
                Spacer(minLength: 8)
                if isSheet {
                    ExpandableIconButton("Cancel", systemImage: "xmark") {
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                wrappingMetadata
                actions(workspace)
            }

            ContinueInTerminalMessage(review: review)
            if workspace.contextPack?.reviewedWithoutLocalClone == true {
                LocalCloneNotice(repoPath: review.repoPath)
            }
            ReviewEvidenceNotice(pack: workspace.contextPack)
        }
    }

    private var tidyNumber: some View {
        HStack(spacing: 6) {
            if let fate = review.fate {
                FateBadge(fate: fate)
            }
            ReviewPRNumberLink(review: review, isLink: headerLayout.linksPRNumber)
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
    }

    /// The details on one line, or split after the repository when the column is too narrow
    private var wrappingMetadata: some View {
        ViewThatFits(in: .horizontal) {
            metadata
            VStack(alignment: .leading, spacing: 4) {
                metadataLine { metadataWho }
                metadataLine { metadataWhen }
            }
        }
    }

    private var metadata: some View {
        metadataLine {
            metadataWho
            Text("·").foregroundStyle(.tertiary)
            metadataWhen
        }
    }

    @ViewBuilder
    private var metadataWho: some View {
        Text(review.author)
        Text("·").foregroundStyle(.tertiary)
        RepositoryBadge(repoPath: review.repoPath)
    }

    @ViewBuilder
    private var metadataWhen: some View {
        Text("Reviewed \(review.reviewedAt, format: .dateTime.day().month(.abbreviated).hour().minute())")
        if let sha = review.shortCommitSha {
            Text("·").foregroundStyle(.tertiary)
            AppStatusBadge(label: sha, monospaced: true)
                .help("Reviewed at commit \(sha)")
        }
        ReviewCostBadge(review: review, store: store, workspace: workspace) { showReviewEffort = true }
    }

    private func metadataLine<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 6) { content() }
            .font(AppTypography.font(.caption))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    /// The header's actions in the chosen layout. Every layout keeps every action; the newer ones
    /// separate what costs money from what does not, and put Open PR on the PR number.
    @ViewBuilder
    private func actions(_ workspace: ReviewWorkspace) -> some View {
        let canReview = featureFlags.prReviewEnabled
        let canReviewChanges = review.commitSha != nil && workspace.contextPack != nil
        switch headerLayout {
        case .classic:
            classicActions(workspace)
        case .grouped:
            HStack(spacing: 6) {
                ExpandableIconButton("Open PR", systemImage: "safari") { NSWorkspace.shared.open(review.prURL) }
                if canReview {
                    ReviewHeaderDivider()
                    ContinueInTerminalButton(review: review, pack: workspace.contextPack, store: store)
                    ReviewHeaderDivider()
                    if canReviewChanges {
                        ReviewActionButton(title: "Review changes", systemImage: ReviewActionSymbols.changes,
                                           repoPath: review.repoPath, showsTitle: true,
                                           start: triggerIncrementalReview)
                    }
                    ReviewActionButton(title: "Re-review", systemImage: ReviewActionSymbols.fullReview,
                                       repoPath: review.repoPath, showsTitle: true, start: triggerReReview)
                }
                ReviewHeaderDivider()
                openDiffButton
            }
            .fixedSize()
        case .merged:
            HStack(spacing: 6) {
                if canReview {
                    ContinueInTerminalButton(review: review, pack: workspace.contextPack, store: store)
                    ReviewAgainButton(canReviewChanges: canReviewChanges, repoPath: review.repoPath,
                                      startChanges: triggerIncrementalReview, startFull: triggerReReview)
                }
                openDiffButton
            }
            .fixedSize()
        case .menu:
            HStack(spacing: 6) {
                ReviewActionsMenu(review: review, pack: workspace.contextPack, store: store,
                                  canReview: canReview, canReviewChanges: canReviewChanges,
                                  startChanges: triggerIncrementalReview, startFull: triggerReReview)
                openDiffButton
            }
            .fixedSize()
        }
    }

    /// Open Diff named in full: the screen's way into the deep view
    private var openDiffButton: some View {
        Button("Open Diff", systemImage: "rectangle.split.2x1") {
            openWindow(id: ReviewDiffWindow.windowID, value: review.id)
        }
        .buttonStyle(.bordered)
        .help("Open the diff in its own window")
        .accessibilityIdentifier("open-diff-window")
    }

    private func classicActions(_ workspace: ReviewWorkspace) -> some View {
        HStack(spacing: 6) {
            ExpandableIconButton("Open PR", systemImage: "safari") {
                NSWorkspace.shared.open(review.prURL)
            }

            if reviewLayout != .tidy {
                ExpandableIconButton("Open Diff", systemImage: "rectangle.split.2x1",
                                     accessibilityIdentifier: "open-diff-window") {
                    openWindow(id: ReviewDiffWindow.windowID, value: review.id)
                }
                .help("Open the diff in its own window")
            }

            if featureFlags.prReviewEnabled {
                ContinueInTerminalButton(review: review, pack: workspace.contextPack, store: store)

                // Cheaper follow-up once new commits land: only the delta is reviewed
                if review.commitSha != nil, workspace.contextPack != nil {
                    ReviewActionButton(
                        title: "Review changes",
                        systemImage: ReviewActionSymbols.changes,
                        repoPath: review.repoPath,
                        start: triggerIncrementalReview
                    )
                }
                ReviewActionButton(
                    title: "Re-review",
                    systemImage: ReviewActionSymbols.fullReview,
                    repoPath: review.repoPath,
                    start: triggerReReview
                )
            }

            // The tidy layout names the way into the deep view instead of hiding it in an icon
            if reviewLayout == .tidy {
                Button("Open Diff", systemImage: "rectangle.split.2x1") {
                    openWindow(id: ReviewDiffWindow.windowID, value: review.id)
                }
                .buttonStyle(.bordered)
                .help("Open the diff in its own window")
                .accessibilityIdentifier("open-diff-window")
            }
        }
        .fixedSize()
    }

    /// The header's actions for the ⌘K palette, with the same availability as the buttons
    private func paletteItems(_ workspace: ReviewWorkspace) -> [CommandPaletteItem] {
        var items = [
            CommandPaletteItem(id: "review.open-pr", title: "Open PR on GitHub", systemImage: "safari",
                               section: .review) { NSWorkspace.shared.open(review.prURL) },
            CommandPaletteItem(id: "review.open-diff", title: "Open Diff", systemImage: "rectangle.split.2x1",
                               section: .review) { openWindow(id: ReviewDiffWindow.windowID, value: review.id) }
        ]
        if review.effort != nil {
            items.append(CommandPaletteItem(id: "review.effort", title: "Review effort",
                                            systemImage: "chart.bar.doc.horizontal", section: .review) {
                showReviewEffort = true
            })
        }
        guard featureFlags.prReviewEnabled else { return items }
        let terminal = ReviewTerminalCenter.shared
        if terminal.unavailableReason(for: review, pack: workspace.contextPack) == nil, !terminal.isPreparing(review) {
            for option in terminal.options(for: workspace.contextPack) {
                items.append(CommandPaletteItem(id: "review.terminal.\(option.id)", title: option.title,
                                                subtitle: "Continue in Terminal", systemImage: "terminal",
                                                section: .review) {
                    terminal.start(option, review: review, store: store)
                })
            }
        }
        if review.commitSha != nil, workspace.contextPack != nil {
            items.append(CommandPaletteItem(id: "review.changes", title: "Review changes",
                                            subtitle: "Only the commits since this review",
                                            systemImage: ReviewActionSymbols.changes, section: .review) {
                triggerIncrementalReview(.default)
            })
        }
        items.append(CommandPaletteItem(id: "review.re-review", title: "Re-review",
                                        subtitle: "A full review with the default configuration",
                                        systemImage: ReviewActionSymbols.fullReview, section: .review) {
            triggerReReview(.default)
        })
        return items
    }

    /// Opens the diff window at a file, from a finding or from a link in the written review
    private func openDiff(file: String, line: Int?) {
        workspace.diffTarget = DiffNavigationTarget(file: file, line: line)
        openWindow(id: ReviewDiffWindow.windowID, value: review.id)
    }

    private func triggerIncrementalReview(_ request: ReviewRequest) {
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

    private func triggerReReview(_ request: ReviewRequest) {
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
}

// MARK: - Captured conversation

/// GitHub discussion is presented as source material beside the review, never as another finding.
/// The snapshot timestamp makes the boundary explicit: later GitHub activity did not influence this
/// review and can eventually be shown in a separate "since this review" lane.
struct ReviewConversationView: View {
    let snapshot: ReviewConversationSnapshot?
    let repoPath: String
    let prNumber: String
    let review: ReviewedPR
    let store: ReviewedPRStore
    let savedInvestigations: [UUID: FindingInvestigation]
    let canResumeInvestigations: Bool
    let onNavigateToFile: (String, Int?) -> Void
    /// A fetch the diff window already made, so opening the tab does not fetch again
    var initialLiveSnapshot: ReviewConversationSnapshot?
    /// Hands a refresh back, so the diff shows the same comments as this tab
    var onLiveSnapshot: ((ReviewConversationSnapshot) -> Void)?

    @State private var investigationCenter = InvestigationCenter.shared

    @State private var showPeople = true
    @State private var showBots = true
    @State private var archiveExpanded = false
    @State private var liveSnapshot: ReviewConversationSnapshot?
    @State private var isLoadingLive = false
    @State private var liveLoadFailed = false

    /// A refresh made here wins over the fetch handed in
    private var live: ReviewConversationSnapshot? { liveSnapshot ?? initialLiveSnapshot }

    private var displayedSnapshot: ReviewConversationSnapshot? { snapshot ?? live }

    private func threadCard(_ thread: ReviewConversationThread, canReply: Bool = false) -> some View {
        ReviewConversationThreadCard(
            thread: thread,
            review: review,
            store: store,
            savedInvestigations: savedInvestigations,
            investigationCenter: investigationCenter,
            canResumeInvestigations: canResumeInvestigations,
            liveThread: liveThread(matching: thread),
            canReply: canReply,
            onNavigateToFile: onNavigateToFile,
            onReply: postReply,
            onSetResolved: setThreadResolved
        )
    }

    private var visibleThreads: [ReviewConversationThread] {
        filtered(displayedSnapshot?.threads ?? [])
    }

    private var sinceReviewThreads: [ReviewConversationThread] {
        guard let snapshot, let live else { return [] }
        return filtered(live.changes(since: snapshot), keepStateOnlyChanges: true)
    }

    private func filtered(
        _ threads: [ReviewConversationThread],
        keepStateOnlyChanges: Bool = false
    ) -> [ReviewConversationThread] {
        threads.compactMap { thread in
            let comments = thread.comments.filter { comment in
                (showPeople && comment.authorKind == .person) || (showBots && comment.authorKind == .bot)
            }
            guard !comments.isEmpty || (keepStateOnlyChanges && thread.changeSummary != nil) else { return nil }
            var copy = thread
            copy.comments = comments
            return copy
        }
    }

    private var openThreads: [ReviewConversationThread] {
        visibleThreads.filter(\.isOpenInlineThread)
    }

    private var generalDiscussion: [ReviewConversationThread] {
        visibleThreads.filter { $0.kind != .inline }
    }

    private var archivedThreads: [ReviewConversationThread] {
        visibleThreads.filter { $0.kind == .inline && !$0.isOpenInlineThread }
    }

    var body: some View {
        Group {
            if let displayedSnapshot {
                ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header(displayedSnapshot, isHistorical: snapshot != nil)

                    if visibleThreads.isEmpty && sinceReviewThreads.isEmpty {
                        ContentUnavailableView(
                            displayedSnapshot.threads.isEmpty ? "No Conversation" : "No Matching Comments",
                            systemImage: "bubble.left.and.bubble.right",
                            description: Text(displayedSnapshot.threads.isEmpty
                                ? (snapshot == nil ? "There is no GitHub discussion on this PR." : "There was no GitHub discussion when this review started.")
                                : "Turn on People or Bots to show captured comments.")
                        )
                    } else {
                        conversationSection(
                            "Since this review",
                            subtitle: "New GitHub replies and threads; they did not influence the saved review",
                            threads: sinceReviewThreads,
                            marksNew: true,
                            canReply: snapshot == nil || live != nil,
                            onReply: postReply,
                            onSetResolved: setThreadResolved
                        )
                        conversationSection(
                            "Open threads",
                            subtitle: snapshot == nil ? "Current unresolved inline discussion" : "Unresolved inline discussion at review time",
                            threads: openThreads,
                            canReply: snapshot == nil || live != nil,
                            onReply: postReply,
                            onSetResolved: setThreadResolved
                        )
                        conversationSection(
                            "General discussion", subtitle: "PR comments and review summaries", threads: generalDiscussion,
                            canReply: false, onReply: postReply, onSetResolved: setThreadResolved
                        )

                        if !archivedThreads.isEmpty {
                            DisclosureGroup(isExpanded: $archiveExpanded) {
                                VStack(spacing: 10) {
                                    ForEach(archivedThreads) { thread in
                                        threadCard(thread, canReply: snapshot == nil || live != nil)
                                    }
                                }
                                .padding(.top, 10)
                            } label: {
                                HStack(spacing: 6) {
                                    Text("Resolved & outdated")
                                        .font(.appSectionTitle)
                                    AppStatusBadge(label: "\(archivedThreads.count)")
                                }
                                // On the label, not the group: on the group SwiftUI gives the
                                // identifier to every thread card inside and hides their own.
                                .accessibilityIdentifier("conversation-resolved-archive")
                            }
                        }
                    }
                }
                .padding()
                .frame(maxWidth: 900, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .accessibilityIdentifier("review-conversation-scroll")
            } else {
                if isLoadingLive {
                    ProgressView("Loading GitHub conversation…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView {
                        Label(liveLoadFailed ? "Conversation Unavailable" : "Loading Conversation", systemImage: "bubble.left.and.bubble.right")
                    } description: {
                        Text(liveLoadFailed
                             ? "This review predates snapshots, and GitHub could not be reached."
                             : "This review predates snapshots. Verdi will show the current GitHub conversation instead.")
                    } actions: {
                        Button("Try Again") { Task { await loadLiveConversation() } }
                            .buttonStyle(.consistent)
                    }
                }
            }
        }
        .task(id: "\(repoPath)#\(prNumber)") {
            guard initialLiveSnapshot == nil else { return }
            await loadLiveConversation()
        }
    }

    private func header(_ snapshot: ReviewConversationSnapshot, isHistorical: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(isHistorical ? "Conversation at review time" : "Current GitHub conversation")
                        .font(.appSectionTitle)
                    Text(isHistorical
                         ? "Captured \(snapshot.capturedAt.formatted(date: .abbreviated, time: .shortened)). This is the evidence the review saw; newer activity is separated below."
                         : "This review predates snapshots, so this live view is context only—not evidence the reviewer saw.")
                        .font(.appMetadata)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if snapshot.isTruncated {
                    AppStatusBadge(label: "Partial snapshot", systemImage: "ellipsis", tone: .warning)
                        .help("GitHub had more than 100 items in at least one conversation lane")
                }
                Button {
                    Task { await loadLiveConversation() }
                } label: {
                    Image(systemName: isLoadingLive ? "arrow.trianglehead.2.clockwise.rotate.90" : "arrow.clockwise")
                }
                .buttonStyle(.plain)
                .disabled(isLoadingLive)
                .help("Refresh from GitHub")
            }

            // The badges take a second row when the column is narrow. In one row they were
            // squeezed until "Live update unavailable" wrapped a few letters to a line.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    conversationFilterChips
                    Spacer(minLength: 6)
                    conversationStateBadges(snapshot)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) { conversationFilterChips }
                    HStack(spacing: 6) { conversationStateBadges(snapshot) }
                }
            }
        }
        .padding(12)
        .background(Color.appQuietFill, in: .rect(cornerRadius: AppCornerRadius.card, style: .continuous))
    }

    @ViewBuilder
    private var conversationFilterChips: some View {
        AppFilterToggleChip(label: "People", systemImage: "person", tone: .action, isSelected: showPeople) {
            showPeople.toggle()
        }
        AppFilterToggleChip(label: "Bots", systemImage: "cpu", tone: .action, isSelected: showBots) {
            showBots.toggle()
        }
    }

    @ViewBuilder
    private func conversationStateBadges(_ snapshot: ReviewConversationSnapshot) -> some View {
        if snapshot.openThreadCount > 0 {
            AppStatusBadge(label: "\(snapshot.openThreadCount) open", systemImage: "bubble.left", tone: .action)
        }
        if liveLoadFailed {
            AppStatusBadge(label: "Live update unavailable", systemImage: "wifi.slash", tone: .warning)
        }
    }

    @ViewBuilder
    private func conversationSection(
        _ title: String,
        subtitle: String,
        threads: [ReviewConversationThread],
        marksNew: Bool = false,
        canReply: Bool,
        onReply: @escaping (Int, String) async throws -> Void,
        onSetResolved: @escaping (String, Bool) async throws -> Void
    ) -> some View {
        if !threads.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title)
                        .font(.appSectionTitle)
                    AppStatusBadge(label: "\(threads.count)")
                    if marksNew { AppStatusBadge(label: "New", tone: .action) }
                    Text(subtitle)
                        .font(.appMetadata)
                        .foregroundStyle(.secondary)
                }
                VStack(spacing: 10) {
                    ForEach(threads) { thread in
                        threadCard(thread, canReply: canReply)
                    }
                }
            }
        }
    }

    @MainActor
    private func loadLiveConversation() async {
        guard !isLoadingLive else { return }
        isLoadingLive = true
        liveLoadFailed = false
        let fetched = await ReviewConversationService.fetch(repoPath: repoPath, prNumber: prNumber)
        liveSnapshot = fetched
        liveLoadFailed = fetched == nil
        isLoadingLive = false
        if let fetched { onLiveSnapshot?(fetched) }
    }

    private func liveThread(matching thread: ReviewConversationThread) -> ReviewConversationThread? {
        live?.threads.first { $0.id == thread.id }
    }

    private func postReply(commentDatabaseID: Int, body: String) async throws {
        try await ReviewConversationService.reply(
            repoPath: repoPath, prNumber: prNumber, commentDatabaseID: commentDatabaseID, body: body
        )
        await loadLiveConversation()
    }

    private func setThreadResolved(_ threadID: String, isResolved: Bool) async throws {
        try await ReviewConversationService.setResolved(threadID: threadID, isResolved: isResolved, repoPath: repoPath)
        await loadLiveConversation()
    }
}

private struct ReviewConversationThreadCard: View {
    let thread: ReviewConversationThread
    let review: ReviewedPR
    let store: ReviewedPRStore
    let savedInvestigations: [UUID: FindingInvestigation]
    let investigationCenter: InvestigationCenter
    let canResumeInvestigations: Bool
    let liveThread: ReviewConversationThread?
    let canReply: Bool
    let onNavigateToFile: (String, Int?) -> Void
    let onReply: (Int, String) async throws -> Void
    let onSetResolved: (String, Bool) async throws -> Void

    @State private var isReplying = false
    @State private var replyDraft = ""
    @State private var isSubmitting = false
    @State private var actionError: String?
    @State private var remoteIsResolved: Bool?

    private var rootCommentDatabaseID: Int? {
        let source = liveThread ?? thread
        return source.comments.first(where: { $0.inReplyToId == nil })?.databaseId
    }

    private var isResolvedOnGitHub: Bool {
        remoteIsResolved ?? liveThread?.isResolved ?? thread.isResolved
    }

    var body: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(thread.isOpenInlineThread ? Color.appAction : Color.secondary.opacity(0.25))
                .frame(width: 3)

            VStack(alignment: .leading, spacing: 10) {
                threadHeader
                ForEach(Array(thread.comments.enumerated()), id: \.element.id) { index, comment in
                    if index > 0 { Divider() }
                    commentView(comment)
                    let identity = FindingInvestigation.identity(forExternalCommentID: comment.id)
                    ExternalCommentInvestigationControls(
                        comment: comment,
                        investigation: FindingInvestigation.current(
                            for: identity, live: investigationCenter.results, saved: savedInvestigations
                        ),
                        progress: investigationCenter.progress[identity],
                        canResume: canResumeInvestigations,
                        onInvestigate: { resume in
                            let finding = PRRecommendation(file: thread.filePath, line: thread.line,
                                                           title: "External review comment", comment: comment.body)
                            HeadlessPRReview.investigate(finding: finding, review: review, store: store,
                                                         resume: resume, externalComment: comment, externalThread: thread)
                        },
                        onStop: {
                            HeadlessPRReview.stopInvestigation(externalCommentID: comment.id,
                                                               prNumber: review.prNumber, repoPath: review.repoPath)
                        }
                    )
                }
                if thread.kind == .inline, canReply {
                    HStack(spacing: 8) {
                        if rootCommentDatabaseID != nil {
                            Button(isReplying ? "Cancel reply" : "Reply") {
                                isReplying.toggle()
                                actionError = nil
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("conversation-reply-\(thread.id)")
                        }
                        Button(isResolvedOnGitHub ? "Reopen thread" : "Resolve thread") {
                            Task {
                                do {
                                    try await onSetResolved(thread.id, !isResolvedOnGitHub)
                                    remoteIsResolved = !isResolvedOnGitHub
                                    actionError = nil
                                } catch { actionError = error.localizedDescription }
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(isSubmitting || thread.isOutdated)
                        .accessibilityIdentifier("conversation-resolve-\(thread.id)")
                    }
                    if isReplying {
                        TextEditor(text: $replyDraft)
                            .frame(minHeight: 72, maxHeight: 140)
                            .accessibilityLabel("Reply text")
                            .accessibilityIdentifier("conversation-reply-editor-\(thread.id)")
                        Button("Send reply") {
                            guard let rootCommentDatabaseID else { return }
                            isSubmitting = true
                            Task {
                                do {
                                    try await onReply(rootCommentDatabaseID, replyDraft)
                                    replyDraft = ""
                                    isReplying = false
                                    actionError = nil
                                } catch { actionError = error.localizedDescription }
                                isSubmitting = false
                            }
                        }
                        .buttonStyle(.consistent)
                        .disabled(isSubmitting || replyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("conversation-send-reply-\(thread.id)")
                    }
                    if let actionError {
                        Text(actionError).font(.appMetadata).foregroundStyle(.red)
                    }
                }
            }
            .padding(12)
        }
        .background(Color.appControlBackground, in: .rect(cornerRadius: AppCornerRadius.card, style: .continuous))
        .clipShape(.rect(cornerRadius: AppCornerRadius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                .stroke(Color.secondary.opacity(0.12), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conversation-thread-\(thread.id)")
        .accessibilityLabel(conversationThreadAccessibilityLabel)
        .accessibilityValue(thread.isResolved ? "Resolved" : thread.isOutdated ? "Outdated" : "Open")
        .accessibilityAction(named: "Open in diff") {
            if let file = thread.filePath { onNavigateToFile(file, thread.line) }
        }
    }

    private var conversationThreadAccessibilityLabel: String {
        let location = thread.filePath.map { $0 + (thread.line.map { ":\($0)" } ?? "") }
            ?? (thread.kind == .reviewSummary ? "review summary" : "general discussion")
        let authors = thread.comments.map(\.author).joined(separator: ", ")
        return "Review thread at \(location) by \(authors)"
    }

    @ViewBuilder
    private var threadHeader: some View {
        HStack(spacing: 6) {
            if let file = thread.filePath {
                Button {
                    onNavigateToFile(file, thread.line)
                } label: {
                    Label(file + (thread.line.map { ":\($0)" } ?? ""), systemImage: "arrow.turn.down.right")
                        .font(.appCodeMetadata.weight(.medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.appAction)
                .help("Open this thread in the diff")
            } else {
                Label(thread.kind == .reviewSummary ? "Review summary" : "General discussion",
                      systemImage: thread.kind == .reviewSummary ? "checkmark.bubble" : "bubble.left")
                    .font(.appMetadata.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if isResolvedOnGitHub {
                AppStatusBadge(label: "Resolved", systemImage: "checkmark", tone: .neutral)
            }
            if thread.isOutdated {
                AppStatusBadge(label: "Outdated", systemImage: "clock.arrow.circlepath", tone: .neutral)
            }
            if let state = thread.reviewState {
                AppStatusBadge(label: state.replacing("_", with: " ").capitalized, tone: .neutral)
            }
            if let change = thread.changeSummary {
                AppStatusBadge(label: change, systemImage: "clock.arrow.circlepath", tone: .action)
            }
        }
    }

    private func commentView(_ comment: ReviewConversationComment) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: comment.authorKind == .bot ? "cpu" : "person.crop.circle")
                    .foregroundStyle(comment.authorKind == .bot ? .secondary : Color.appAction)
                Text(comment.author)
                    .font(.appMetadata.weight(.semibold))
                if comment.authorKind == .bot {
                    AppStatusBadge(label: "Bot", tone: .neutral)
                }
                Text.age(since: comment.createdAt)
                    .font(.appFinePrint)
                    .foregroundStyle(.secondary)
                Spacer()
                if let url = comment.url {
                    Link(destination: url) {
                        Image(systemName: "arrow.up.right")
                    }
                    .buttonStyle(.plain)
                    .help("Open comment on GitHub")
                }
            }
            MarkdownText(markdown: comment.body, emptyMessage: "No comment text")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("comment-\(comment.id)")
        .accessibilityLabel(commentAccessibilityLabel(comment))
        .accessibilityAction(named: "Open in diff") {
            if let file = thread.filePath { onNavigateToFile(file, thread.line) }
        }
    }

    private func commentAccessibilityLabel(_ comment: ReviewConversationComment) -> String {
        var parts = [comment.authorKind == .bot ? "Bot \(comment.author)" : comment.author]
        if let file = thread.filePath {
            parts.append(file + (thread.line.map { " line \($0)" } ?? ""))
        } else {
            parts.append(thread.kind == .reviewSummary ? "review summary" : "general discussion")
        }
        if isResolvedOnGitHub { parts.append("resolved") }
        if thread.isOutdated { parts.append("outdated") }
        let body = comment.body.replacing("\n", with: " ")
        if !body.isEmpty { parts.append(String(body.prefix(240))) }
        return parts.joined(separator: ", ")
    }
}

struct ExternalCommentInvestigationControls: View {
    let comment: ReviewConversationComment
    let investigation: FindingInvestigation?
    let progress: InvestigationProgress?
    let canResume: Bool
    let onInvestigate: (Bool) -> Void
    let onStop: () -> Void
    var isAvailable = true
    /// Icon buttons instead of labelled ones, for the compact diff layout
    var isCompact = false

    var body: some View {
        if isAvailable {
        HStack(alignment: .top, spacing: 8) {
            if progress?.isRunning == true {
                Text(progress?.line ?? "Investigating…").font(.appMetadata).foregroundStyle(.secondary)
                Button("Stop", action: onStop)
                    .accessibilityIdentifier("external-comment-stop-\(comment.id)")
            } else {
                if let error = progress?.error {
                    Text(error).font(.appMetadata).foregroundStyle(.red)
                }
                if let investigation {
                    AppStatusBadge(label: investigation.verdict.displayName, tone: .action)
                    Text(investigation.summary).font(.appMetadata).lineLimit(3)
                }
                if isCompact {
                    ExpandableIconButton(investigation == nil ? "Investigate" : "Investigate again",
                                         systemImage: "magnifyingglass",
                                         accessibilityIdentifier: "external-comment-investigate-\(comment.id)") {
                        onInvestigate(false)
                    }
                    .controlSize(.small)
                    if canResume, investigation?.sessionId != nil {
                        ExpandableIconButton("Resume", systemImage: "arrow.uturn.backward",
                                             accessibilityIdentifier: "external-comment-resume-\(comment.id)") {
                            onInvestigate(true)
                        }
                    }
                } else {
                    Button(investigation == nil ? "Investigate" : "Investigate again") { onInvestigate(false) }
                        .accessibilityIdentifier("external-comment-investigate-\(comment.id)")
                    if canResume, investigation?.sessionId != nil {
                        Button("Resume") { onInvestigate(true) }
                            .accessibilityIdentifier("external-comment-resume-\(comment.id)")
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("external-comment-investigation-\(comment.id)")
        }
    }
}

import AppKit
import Observation
import SwiftUI

/// Reference ownership keeps event callbacks reading the current findings, even when SwiftUI
/// retains a keyboard handler from an earlier render. An array Binding can retain that render's
/// value and overwrite newer selections when a later key mutates an element.
@MainActor
@Observable
final class ReviewFindingState {
    var recommendations: [PRRecommendation] = []

    func toggleApproval(id: UUID) {
        guard let index = recommendations.firstIndex(where: { $0.id == id }),
              !recommendations[index].isApplied else { return }
        recommendations[index].isApproved.toggle()
    }
}

/// View displaying recommendations with checkboxes for selection and posting
struct RecommendationListView: View {
    @Environment(\.openSettings) private var openSettings
    let prNumber: String
    let repoPath: String
    let reviewId: UUID
    let store: ReviewedPRStore
    /// Shared with the diff window; also keeps the external-comment check and post-anyway
    /// choices, which would otherwise reset (and pay for the check again) on every open
    let workspace: ReviewWorkspace

    private var findingState: ReviewFindingState { workspace.findingState }

    private var recommendations: [PRRecommendation] {
        get { findingState.recommendations }
        nonmutating set { findingState.recommendations = newValue }
    }
    var onNavigateToFile: ((String, Int?) -> Void)?
    /// The review these recommendations belong to; enables Investigate when set
    var review: ReviewedPR? = nil
    /// The saved review Markdown, used to recover the follow-up details of reviews stored before
    /// they were saved structurally
    var reviewContent: String = ""
    var preloadedResolvedFindings: [ResolvedFinding] = []
    /// Immutable discussion captured with this review; only open inline threads are compared.
    var conversation: ReviewConversationSnapshot?
    var preloadedInvestigations: [UUID: FindingInvestigation] = [:]
    var preloadedContextPack: ReviewContextPack?
    var preloadedSeverityScheme: SeverityScheme = .standard

    @State private var center = InvestigationCenter.shared
    @State private var displayedVerification: InvestigationProgress?
    /// The finding whose follow-up chat is open
    @State private var chatFinding: PRRecommendation?
    @State private var isPosting = false
    /// What the post sheet showed when it opened; nil when posting without the sheet
    @State private var confirmedPostIDs: Set<UUID>?
    @State private var postingError: String?
    /// Findings GitHub would not take on their line, posted in the review body instead
    @State private var movedOffLineNotice: String?
    /// Set on a successful post, naming which path was used (one review, or one by one as a fallback)
    @State private var successMessage: String?
    /// Findings a post left behind, offered a reason until one is chosen or the bar is dismissed
    @State private var skipCandidates: [UUID] = []
    /// An edited summary from the confirmation sheet; nil means findings only.
    @State private var summaryToPost: String?
    @State private var postVerdict: GitHubService.ReviewVerdict = .comment
    @AppStorage("review.post.confirmBeforePosting") private var confirmBeforePosting = true
    @State private var showPostConfirmation = false
    /// Empty has the same meaning as the watcher filters: every severity is shown.
    @State private var enabledSeverities: Set<RecommendationSeverity> = []
    /// Nil shows both; posted findings then sit in a group that starts closed.
    @State private var postedFilter: PostedFindingFilter?
    @State private var isPostedGroupExpanded = false
    @AppStorage(LayoutOptions.reviewScreenKey) private var reviewLayout = ReviewScreenLayout.classic
    @AppStorage(LayoutOptions.findingsKey) private var findingsPresentation = FindingsPresentation.list
    @AppStorage(LayoutOptions.findingActionsKey) private var actionsLayout = FindingActionsLayout.classic
    /// Findings kept or skipped in the deck, for its progress line
    @State private var deckDecidedIds: Set<UUID> = []

    /// The finding the keyboard and the Findings menu act on. The mouse moves it too, so the
    /// ring is never somewhere other than where the last click was.
    @State private var focusedFindingId: UUID?
    /// The latest focus change came from a click on the row, not from a key
    @State private var focusedByPointer = false
    @FocusState private var findingsHaveKeyboardFocus: Bool
    /// The finding whose comment editor is open. Hoisted out of the row because the keys have to
    /// know: while text is being typed the list must not read it as navigation.
    @State private var editingFindingId: UUID?
    /// Asks a row's action bar for the same confirmation its Delete button opens, so the key and
    /// the button ask the same question.
    @State private var deleteRequestId: UUID?

    // Loaded when the review changes, not on every render. Each of these used to read a file or
    // re-run a parse from inside `body`, and `investigation(for:)` did it once per finding, so a
    // review with nine findings read its investigations nine times for every redraw.
    /// The repository's words for the chips and posted comments
    @State private var severityScheme: SeverityScheme = .standard
    @State private var savedInvestigations: [UUID: FindingInvestigation] = [:]
    @State private var canResume = false
    @State private var externalDuplicates: [UUID: [ExternalCommentDuplicate]] = [:]
    @State private var nearbyComments: [UUID: [ExternalCommentDuplicate]] = [:]
    @State private var isCheckingExternalComments = false
    private var postAnywayFindingIds: Set<UUID> {
        get { workspace.postAnywayFindingIds }
        nonmutating set { workspace.postAnywayFindingIds = newValue }
    }
    /// The previous findings this review closed, for the follow-up disclosure
    @State private var resolvedFollowUp: [ResolvedFinding] = []
    /// The login the routed account posts as; Approve is hidden when it matches the PR author
    @State private var posterLogin: String?
    @State private var didResolvePosterLogin = false

    private var filteredRecommendations: [PRRecommendation] {
        recommendations.filter { finding in
            (enabledSeverities.isEmpty || enabledSeverities.contains(finding.severity))
                && (postedFilter?.includes(finding) ?? true)
        }
    }

    /// The discussion and findings the external-comment check compares; nil when there is nothing to compare
    private var externalCommentCheckKey: ExternalCommentCheckKey? {
        guard let conversation, !recommendations.isEmpty else { return nil }
        return ExternalCommentCheckKey(conversation: conversation, recommendations: recommendations)
    }

    private var openFindings: [PRRecommendation] { filteredRecommendations.filter { !$0.isApplied } }
    private var postedFindings: [PRRecommendation] { filteredRecommendations.filter(\.isApplied) }

    /// Posted findings fold away unless the reader asked for them by filter or by opening the group
    private var showsPostedFindings: Bool {
        postedFilter == .posted || isPostedGroupExpanded
    }

    /// The findings in the order they are drawn, which is the order the ring moves through.
    /// Filtered-out and folded findings are not in it, so a hidden finding never steals the focus.
    private var orderedIds: [UUID] {
        let open = Self.bySeverity(openFindings).flatMap { $0.items.map(\.id) }
        guard showsPostedFindings else { return open }
        return open + Self.bySeverity(postedFindings).flatMap { $0.items.map(\.id) }
    }

    private static func bySeverity(
        _ findings: [PRRecommendation]
    ) -> [(severity: RecommendationSeverity, items: [PRRecommendation])] {
        let grouped = Dictionary(grouping: findings) { $0.severity }
        return grouped.keys.sorted { $0.sortOrder < $1.sortOrder }.map { ($0, grouped[$0] ?? []) }
    }

    /// Why posting will put this finding in the review body; nil when it posts on its line, or
    /// before the diff is loaded. Asks the same rule posting uses.
    private func offDiffReason(for finding: PRRecommendation) -> String? {
        guard let file = finding.file, !finding.isApplied, workspace.diff != nil else { return nil }
        guard let commentable = workspace.commentableLinesByFile[file] else {
            return "Its file is not in this diff."
        }
        return finding.unplacedReason(commentableLines: commentable)
    }

    /// "New since" says something only when some findings are not new
    private var newSinceSha: String? {
        guard let outcomes = review?.findingOutcomes, !(review?.carriedRecommendationIds ?? []).isEmpty else { return nil }
        return outcomes.shortSha
    }

    private var showsSelectionBar: Bool {
        selectedCount > 0 || isPosting || latestBundle?.isRunning == true
    }

    private var focusedFinding: PRRecommendation? {
        focusedFindingId.flatMap { id in recommendations.first { $0.id == id } }
    }

    private var selectedCount: Int {
        recommendations.filter { $0.isApproved && !$0.isApplied }.count
    }

    private var selectedFindings: [PRRecommendation] {
        recommendations.filter { $0.isApproved && !$0.isApplied }
    }

    private var isVerifying: Bool {
        latestBundle?.isRunning == true || recommendations.contains { center.isRunning($0.id) }
    }

    private var latestBundle: InvestigationProgress? {
        center.bundleProgressByReview[reviewId]
    }

    private var appliedCount: Int {
        recommendations.filter { $0.isApplied }.count
    }

    /// Not offered for posting because a comment on the PR already says it; the problem still stands
    private var repeatedFindings: [ApprovalConcerns.Repeated] {
        recommendations.compactMap { finding in
            guard !finding.isApplied, !postAnywayFindingIds.contains(finding.id),
                  let comments = externalDuplicates[finding.id] else { return nil }
            return ApprovalConcerns.Repeated(finding: finding, comments: comments)
        }
    }

    /// Clears whatever hides the finding, then moves the focus to it, which scrolls the list
    private func showFinding(_ id: UUID) {
        guard let finding = recommendations.first(where: { $0.id == id }) else { return }
        if !enabledSeverities.isEmpty { enabledSeverities.insert(finding.severity) }
        if let postedFilter, !postedFilter.includes(finding) { self.postedFilter = nil }
        if finding.isApplied { isPostedGroupExpanded = true }
        focusedByPointer = false
        focusedFindingId = id
    }

    /// GitHub refuses self-approval with a 422; hidden here rather than surfaced as a mystery.
    private var canApprove: Bool {
        guard didResolvePosterLogin else { return false }
        guard let author = review?.author else { return true }
        return GitHubService.canApprove(author: author, posterLogin: posterLogin)
    }

    private func investigation(for id: UUID) -> FindingInvestigation? {
        FindingInvestigation.current(for: id, live: center.results, saved: savedInvestigations)
    }

    private var listContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            // What the follow-up commits did to the previous findings, when this is an incremental review
            if let outcomes = review?.findingOutcomes {
                FollowUpSection(
                    outcomes: outcomes,
                    resolved: outcomes.resolved ?? resolvedFollowUp,
                    previousPostedSummary: previousPostedSummary,
                    marksNewFindings: newSinceSha != nil,
                    onNavigateToFile: onNavigateToFile
                )
            }

            // The written review, folded; before the diff got its own window it had a tab here
            if !workspace.proseBlocks.isEmpty {
                ReviewNotesSection(blocks: workspace.proseBlocks, onNavigateToFile: onNavigateToFile)
            }

            if reviewLayout == .tidy {
                tidyFilterRow
            } else {
                filterRow
            }

            if isCheckingExternalComments {
                Label("Checking existing PR comments…", systemImage: "text.bubble")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("external-comment-dedup-progress")
            }

            if let error = postingError {
                AppNotice(
                    title: "Could not post selected comments",
                    message: error,
                    tone: .destructive,
                    onCopy: {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(error, forType: .string)
                    },
                    onDismiss: { postingError = nil }
                )
                if error.localizedCaseInsensitiveContains("could not resolve to a repository")
                    || error.localizedCaseInsensitiveContains("repository not found")
                    || error.localizedCaseInsensitiveContains("bad credentials") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("The GitHub identity may not have access, or the repository path may be incorrect. In Settings → Repositories, edit this project, choose its GitHub account or token, and use Test access before saving.")
                            .font(AppTypography.font(.caption))
                            .foregroundStyle(.secondary)
                        Button("Open Settings…") { openSettings() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityIdentifier("posting-account-settings")
                    }
                }
            }

            if let notice = movedOffLineNotice {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "arrow.turn.down.right")
                        .foregroundStyle(Color.appWarning)
                    Text(notice)
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(Color.appWarning)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Dismiss") { movedOffLineNotice = nil }
                        .font(AppTypography.font(.caption))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Color.appWarning.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous))
            }

            if let successMessage {
                AppNotice(title: successMessage, tone: .success)
                .onAppear {
                    Task {
                        try? await Task.sleep(for: .seconds(3))
                        self.successMessage = nil
                    }
                }
            }

            if !skipCandidates.isEmpty {
                SkipReasonBar(count: skipCandidates.count, onChoose: recordSkips) { skipCandidates = [] }
            }

            Divider()

            if findingsPresentation == .deck {
                deckBody
            } else {
            ScrollViewReader { proxy in
            RecommendationScrollBody(warning: latestBundle?.isRunning == true ? latestBundle?.warning : nil) {
                // Only four severity groups. Eager measurement gives scrollTo stable row
                // geometry rather than repeatedly estimating a nested lazy section's height.
                VStack(alignment: .leading, spacing: 8) {
                    if postedFilter != .posted {
                        ForEach(Self.bySeverity(openFindings), id: \.severity) { group in
                            severitySection(group.severity, items: group.items, showsHeader: true)
                        }
                    }
                    if postedFilter == .posted {
                        ForEach(Self.bySeverity(postedFindings), id: \.severity) { group in
                            severitySection(group.severity, items: group.items, showsHeader: true)
                        }
                    } else if !postedFindings.isEmpty {
                        PostedFindingsGroup(count: postedFindings.count, isExpanded: $isPostedGroupExpanded)
                        if isPostedGroupExpanded {
                            ForEach(Self.bySeverity(postedFindings), id: \.severity) { group in
                                severitySection(group.severity, items: group.items, showsHeader: false)
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .accessibilityIdentifier("recommendations-scroll")
            .onChange(of: focusedFindingId) { _, id in
                // A row the pointer focused is already under it; centring it moved it away
                // from the click, and the tidy layout collapsed the previous row at the same time
                defer { focusedByPointer = false }
                guard let id, !focusedByPointer else { return }
                proxy.scrollTo(id, anchor: .center)
            }
            }
            }

            if showsSelectionBar {
                selectionBar
            } else if review != nil {
                // Nothing selected to post: approving without comments is still a way to finish
                ApproveReviewBar(reviewId: reviewId, store: store,
                                 repeatedFindings: repeatedFindings,
                                 postedFindings: recommendations.filter(\.isApplied),
                                 onShowInDiff: onNavigateToFile, onShowFinding: showFinding)
            }
        }
    }

    private func severitySection(
        _ severity: RecommendationSeverity,
        items: [PRRecommendation],
        showsHeader: Bool
    ) -> some View {
        SeveritySection(
            severity: severity,
            label: severityScheme.heading(for: severity),
            items: items,
            showsHeader: showsHeader,
            isTidy: reviewLayout == .tidy,
            actionsLayout: actionsLayout,
            isInDeck: findingsPresentation == .deck,
            editingFindingId: $editingFindingId,
            deleteRequestId: $deleteRequestId,
            focusedId: focusedFindingId,
            onFocus: focusFinding,
            newSinceSha: newSinceSha,
            offDiffReason: offDiffReason(for:),
            onToggle: { id in
                focusFinding(id)
                toggleApproval(id: id)
                // A checkbox click is a deck decision too, but it stays on the card so the reader sees the result
                if findingsPresentation == .deck { deckDecidedIds.insert(id) }
            },
            onNavigateToFile: onNavigateToFile,
            investigationFor: { id in investigation(for: id) },
            progressFor: { id in center.progress[id] },
            canResume: review != nil && canResume,
            carriedIds: Set((review?.carriedRecommendationIds ?? []).compactMap(UUID.init)),
            externalDuplicates: externalDuplicates,
            nearbyComments: nearbyComments,
            postAnywayFindingIds: postAnywayFindingIds,
            onPostAnyway: { id in
                workspace.threadReplyTargets[id] = nil
                workspace.threadReplyDrafts[id] = nil
                postAnywayFindingIds.insert(id)
                if let index = recommendations.firstIndex(where: { $0.id == id }) {
                    recommendations[index].isApproved = true
                }
            },
            threadReplyFindingIds: Set(workspace.threadReplyTargets.keys),
            onReplyInThread: { id in
                guard let rootId = externalDuplicates[id]?.compactMap(\.rootCommentDatabaseId).first else { return }
                workspace.threadReplyTargets[id] = rootId
                // Unlocks selection the way Post anyway does; the target decides how it posts
                postAnywayFindingIds.insert(id)
                if let index = recommendations.firstIndex(where: { $0.id == id }) {
                    recommendations[index].isApproved = true
                }
                draftThreadReply(for: id)
            },
            threadReplyDrafts: workspace.threadReplyDrafts,
            onEditThreadReply: { id, text in workspace.threadReplyDrafts[id] = .ready(text) },
            onDropDuplicate: dropDuplicateFinding,
            onInvestigate: review == nil ? nil : { item, resume in
                if let review { HeadlessPRReview.investigate(finding: item, review: review, store: store, resume: resume) }
            },
            onStopInvestigation: review == nil ? nil : { item in
                if let review { HeadlessPRReview.stopInvestigation(finding: item, review: review) }
            },
            onAsk: review == nil ? nil : { item in
                focusFinding(item.id)
                chatFinding = item
            },
            onApplySuggestion: { item, fix in
                if let index = recommendations.firstIndex(where: { $0.id == item.id }) {
                    recommendations[index].applySuggestion(fix)
                }
            },
            onAppendToComment: { item, addendum in
                if let index = recommendations.firstIndex(where: { $0.id == item.id }),
                   !recommendations[index].comment.contains(addendum) {
                    recommendations[index].comment += addendum
                }
            },
            onUpdateComment: { item, newComment in
                if let index = recommendations.firstIndex(where: { $0.id == item.id }) {
                    recommendations[index].comment = newComment
                }
            },
            onDelete: { item, reason in
                recommendations = FindingDeletionHandler.delete(
                    item,
                    from: recommendations,
                    reason: reason,
                    target: RejectionTarget(repoPath: repoPath, review: review, reviewStore: store)
                )
            }
        )
    }

    var body: some View {
        listContent
        // Handle keys above the scroll view and its controls, using one native focus owner.
        // The focused finding is presentation state, not another AppKit focus transfer.
        .focusable(interactions: .edit)
        .focusEffectDisabled()
        .focused($findingsHaveKeyboardFocus)
        .onKeyPress(.downArrow, phases: .down) { _ in handleKey(.next) }
        .onKeyPress(.upArrow, phases: .down) { _ in handleKey(.previous) }
        .onKeyPress(.rightArrow, phases: .down) { _ in findingsPresentation == .deck ? handleKey(.next) : .ignored }
        .onKeyPress(.leftArrow, phases: .down) { _ in findingsPresentation == .deck ? handleKey(.previous) : .ignored }
        .onKeyPress(.space, phases: .down) { _ in
            findingsPresentation == .deck ? handleDeckDecision(keep: true) : handleKey(.toggleSelection)
        }
        .onKeyPress(.return, phases: .down) { _ in handleKey(.openInDiff) }
        .onKeyPress(.delete, phases: .down) { _ in handleKey(.delete) }
        .onKeyPress(characters: Self.findingKeys, phases: .down, action: handleLetterKey)
        .onChange(of: center.results) { old, new in
            for index in recommendations.indices {
                let id = recommendations[index].id
                if new[id]?.verdict == .refuted, new[id] != old[id] {
                    recommendations[index].isApproved = false
                }
            }
        }
        // The diff that posting checks lines against, so the rows can say beforehand which findings
        // will post in the review body, and the deck can show the change under a finding. Only
        // fetched when there is something to post with a file.
        .task(id: reviewId) {
            guard let review, recommendations.contains(where: { $0.file != nil && !$0.isApplied }) else { return }
            await workspace.loadDiff(for: review)
        }
        // The review's own data, read once per review rather than once per finding per redraw
        .task(id: reviewId) {
            didResolvePosterLogin = false
            severityScheme = preloadedSeverityScheme
            savedInvestigations = preloadedInvestigations
            // Off the main actor: the router's first call per process shells out to gh.
            posterLogin = await Task.detached(priority: .utility) { [repoPath] in
                GitHubAccountRouter.account(forRepoPath: repoPath) ?? GitHubIdentityStore.current()?.login
            }.value
            guard !Task.isCancelled else { return }
            didResolvePosterLogin = true
            guard review != nil else {
                savedInvestigations = [:]
                canResume = false
                return
            }
            let provider = PRReviewProviderManager.shared.provider(forRepoPath: repoPath)
            canResume = preloadedContextPack?.canResumeReviewer(with: provider.type) == true
        }
        .onChange(of: preloadedInvestigations) { _, value in
            savedInvestigations = value
        }
        .onChange(of: preloadedContextPack) { _, pack in
            let provider = PRReviewProviderManager.shared.provider(forRepoPath: repoPath)
            canResume = pack?.canResumeReviewer(with: provider.type) == true
        }
        .task(id: externalCommentCheckKey) {
            guard let conversation, let key = externalCommentCheckKey else {
                externalDuplicates = [:]
                nearbyComments = [:]
                isCheckingExternalComments = false
                return
            }
            let inlineComments = ExternalCommentDeduplicator.inlineComments(in: conversation)
            nearbyComments = ExternalCommentDeduplicator.locationMatches(
                recommendations: recommendations,
                comments: inlineComments
            )
            // Nothing to compare with: no check, and no "Checking" line flashing on the screen
            guard !inlineComments.isEmpty else {
                externalDuplicates = [:]
                isCheckingExternalComments = false
                return
            }
            if let cached = workspace.externalCommentMatches(for: key) {
                // Selections made since the check, including Post anyway, stay as they are
                externalDuplicates = cached
                isCheckingExternalComments = false
                return
            }
            externalDuplicates = [:]
            isCheckingExternalComments = true
            let provider = PRReviewProviderManager.shared.provider(forRepoPath: repoPath)
            let matches = await ExternalCommentDeduplicator.run(
                recommendations: recommendations,
                snapshot: conversation,
                provider: provider,
                executablePath: provider.cliExecutablePath,
                repoPath: repoPath,
                reviewKey: "external-comment-dedup-\(reviewId.uuidString)"
            )
            guard !Task.isCancelled else { return }
            workspace.rememberExternalCommentMatches(matches, for: key)
            externalDuplicates = matches
            recommendations = ExternalCommentDeduplicator.unselectMatchedFindings(recommendations, matches: matches)
            isCheckingExternalComments = false
        }
        .onChange(of: preloadedSeverityScheme) { _, value in
            severityScheme = value
        }
        // Legacy findings arrive with the review screen snapshot, off the main actor.
        .task(id: preloadedResolvedFindings) {
            guard let outcomes = review?.findingOutcomes, outcomes.resolved == nil else {
                resolvedFollowUp = []
                return
            }
            resolvedFollowUp = preloadedResolvedFindings
        }
        // The Findings menu drives the same commands from anywhere in the window. It reads this
        // value, so the menu is enabled exactly while a review's findings are on screen.
        .focusedSceneValue(\.findingActions, FindingCommandActions(
            available: Set(FindingCommand.allCases.filter(isAvailable)),
            perform: perform
        ))
        .sheet(isPresented: $showPostConfirmation) {
            PostSelectedReviewSheet(
                findingCount: selectedCount,
                scope: "across the review",
                reviewContent: reviewContent,
                canApprove: canApprove,
                destination: "PR #\(prNumber) in \(repoPath)",
                initialVerdict: postVerdict,
                threadReplyCount: ReviewPostingSelection.eligible(recommendations)
                    .filter { workspace.threadReplyTargets[$0.id] != nil }.count
            ) { verdict, summary in
                summaryToPost = summary
                Task { await postSelected(verdict: verdict) }
            }
        }
        .sheet(item: $chatFinding) { finding in
            if let review { FindingChatSheet(finding: finding, review: review, store: store) }
        }
        .sheet(item: $displayedVerification) { progress in
            BundleVerificationProgressSheet(progress: progress) {
                if let review, let leader = progress.processRecommendationID {
                    ReviewProcessRegistry.shared.cancel(
                        prNumber: InvestigationCenter.processNumber(prNumber: review.prNumber, recommendationId: leader),
                        repoPath: review.repoPath
                    )
                }
            }
        }
    }

    /// How the previous review's posted findings fared, for the follow-up line
    private var previousPostedSummary: String? {
        guard let review, review.findingOutcomes != nil else { return nil }
        let current = store.review(withId: review.id) ?? review
        return ReviewFindingSummary(
            currentTotal: recommendations.count,
            currentPosted: appliedCount,
            outcomes: current.findingOutcomes,
            previousPostedIds: current.previousReview(in: store.reviewedPRs).map { Set($0.postedRecommendationIds) }
        ).postedPreviousShortSummary
    }

    private var notPostedCount: Int { recommendations.count - appliedCount }

    /// Severity and posted state in one row. Matches the watcher filter model: no selected
    /// severity means every severity is shown. Levels with no findings are left out.
    private var filterRow: some View {
        HStack(alignment: .top, spacing: 8) {
            FlowLayout(spacing: 6) {
                AppFilterToggleChip(label: "All", tone: .action,
                                    isSelected: enabledSeverities.isEmpty && postedFilter == nil) {
                    enabledSeverities = []
                    postedFilter = nil
                }
                .help("Show every finding")

                let presentSeverities = RecommendationSeverity.allCases.filter { level in
                    recommendations.contains { $0.severity == level }
                }
                ForEach(presentSeverities, id: \.self) { severity in
                    let count = recommendations.filter { $0.severity == severity }.count
                    let isEnabled = enabledSeverities.contains(severity)
                    AppFilterToggleChip(
                        label: "\(severityScheme.heading(for: severity)) (\(count))",
                        systemImage: severity.icon,
                        tone: severityTone(for: severity),
                        isSelected: isEnabled
                    ) {
                        if isEnabled {
                            enabledSeverities.remove(severity)
                        } else {
                            enabledSeverities.insert(severity)
                        }
                    }
                }

                // Only worth a filter when the review has some of each
                if appliedCount > 0, appliedCount < recommendations.count {
                    ForEach(PostedFindingFilter.allCases, id: \.self) { filter in
                        AppFilterToggleChip(
                            label: "\(filter.label) (\(filter == .posted ? appliedCount : notPostedCount))",
                            tone: .action,
                            isSelected: postedFilter == filter,
                            accessibilityIdentifier: "findings-filter-\(filter.rawValue)"
                        ) {
                            postedFilter = postedFilter == filter ? nil : filter
                        }
                    }
                }
            }
            Spacer(minLength: 8)
            if findingsPresentation == .list, !recommendations.isEmpty {
                ShowDeckButton { findingsPresentation = .deck }
            }
        }
    }

    /// The tidy layout's filters: posted state as one segmented control, severities in a menu
    private var tidyFilterRow: some View {
        HStack(spacing: 10) {
            if appliedCount > 0 {
                Picker("Posted state", selection: $postedFilter) {
                    Text("To post · \(notPostedCount)").tag(PostedFindingFilter?.some(.notPosted))
                    Text("Posted · \(appliedCount)").tag(PostedFindingFilter?.some(.posted))
                    Text("All · \(recommendations.count)").tag(PostedFindingFilter?.none)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("findings-posted-filter")
            }

            let presentSeverities = RecommendationSeverity.allCases.filter { level in
                recommendations.contains { $0.severity == level }
            }
            if presentSeverities.count > 1 {
                Menu {
                    Button("All severities") { enabledSeverities = [] }
                    Divider()
                    ForEach(presentSeverities, id: \.self) { severity in
                        let count = recommendations.filter { $0.severity == severity }.count
                        Toggle("\(severityScheme.heading(for: severity)) (\(count))", isOn: Binding(
                            get: { enabledSeverities.contains(severity) },
                            set: { isOn in
                                if isOn {
                                    enabledSeverities.insert(severity)
                                } else {
                                    enabledSeverities.remove(severity)
                                }
                            }
                        ))
                    }
                } label: {
                    Label(severityMenuTitle, systemImage: "line.3.horizontal.decrease.circle")
                }
                .fixedSize()
                .accessibilityIdentifier("findings-severity-menu")
            }

            Spacer(minLength: 8)

            Text("J K move · Space select")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            if findingsPresentation == .list, !recommendations.isEmpty {
                ShowDeckButton { findingsPresentation = .deck }
            }
        }
    }

    private var severityMenuTitle: String {
        guard !enabledSeverities.isEmpty else { return "Severity: All" }
        let names = RecommendationSeverity.allCases.filter(enabledSeverities.contains).map(severityScheme.heading(for:))
        return "Severity: \(names.joined(separator: ", "))"
    }

    /// Selection actions, shown only while something is selected, posting or being verified,
    /// so the list carries no disabled controls the rest of the time.
    private var selectionBar: some View {
        HStack(spacing: 8) {
            Text("\(selectedCount) selected")
                .font(AppTypography.font(.callout).weight(.semibold))
                .accessibilityIdentifier("findings-selected-count")

            Button("Select all") { selectAll() }
                .disabled(filteredRecommendations.allSatisfy {
                    $0.isApproved || $0.isApplied || (externalDuplicates[$0.id] != nil && !postAnywayFindingIds.contains($0.id))
                })
                .accessibilityIdentifier("findings-select-all")

            Button("Clear") { deselectAll() }
                .disabled(selectedCount == 0)
                .accessibilityIdentifier("findings-clear-selection")

            Spacer(minLength: 8)

            if let review {
                BundleVerificationControl(
                    progress: latestBundle, selectedCount: selectedCount,
                    hasOtherVerification: isVerifying, isPosting: isPosting,
                    onVerify: {
                        HeadlessPRReview.investigateSelected(findings: selectedFindings, review: review, store: store)
                    }, onOpenProgress: { displayedVerification = $0 }
                )
            }

            postSelectedButton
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
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("findings-selection-bar")
    }

    /// The letters this list claims. Every other letter over it is text someone may be reading
    /// or selecting, so it is left alone.
    private static let findingKeys = CharacterSet(charactersIn: "jkeixar")

    /// What the review can do to the focused finding right now. One answer for the keys and for
    /// the Findings menu, so a greyed-out item and a key that does nothing always agree.
    private func isAvailable(_ command: FindingCommand) -> Bool {
        // An open comment editor owns the keyboard and the menu. ⌘↩ would otherwise post the
        // comment as it was before the edit, and ⌘⌫ would offer to delete the finding in edit.
        guard editingFindingId == nil else { return false }
        return switch command {
        case .next, .previous: !orderedIds.isEmpty
        case .toggleSelection: focusedFinding.map { !$0.isApplied } ?? false
        case .openInDiff: focusedFinding?.canOpenInDiff(hasNavigationHandler: onNavigateToFile != nil) ?? false
        case .edit: focusedFinding?.canEditComment(hasEditHandler: true) ?? false
        case .investigate: review != nil && focusedFinding != nil
        case .delete: focusedFinding?.canBeDeleted(hasDeleteHandler: true) ?? false
        case .post: selectedCount > 0 && !isPosting
        }
    }

    private func focusFinding(_ id: UUID) {
        focusedByPointer = focusedFindingId != id
        focusedFindingId = id
        findingsHaveKeyboardFocus = true
    }

    /// Every command goes through the handler the button uses, so a finding cannot behave one
    /// way by mouse and another by key.
    private func perform(_ command: FindingCommand) {
        guard isAvailable(command) else { return }
        switch command {
        case .next:
            focusedFindingId = FindingKeyboard.nextId(from: focusedFindingId, in: orderedIds, step: 1)
        case .previous:
            focusedFindingId = FindingKeyboard.nextId(from: focusedFindingId, in: orderedIds, step: -1)
        case .toggleSelection:
            if let focusedFindingId { toggleApproval(id: focusedFindingId) }
        case .openInDiff:
            if let finding = focusedFinding, let file = finding.file {
                onNavigateToFile?(file, finding.line)
            }
        case .edit:
            editingFindingId = focusedFindingId
        case .investigate:
            if let finding = focusedFinding, let review {
                HeadlessPRReview.investigate(finding: finding, review: review, store: store, resume: false)
            }
        case .delete:
            deleteRequestId = focusedFindingId
        case .post:
            requestPost(verdict: .comment)
        }
    }

    /// Opens the follow-up chat for the focused finding, or the deck's card
    private func askAboutFocusedFinding() -> Bool {
        guard review != nil, editingFindingId == nil else { return false }
        let id = findingsPresentation == .deck ? deckCurrentId : focusedFindingId
        guard let id, let finding = recommendations.first(where: { $0.id == id }) else { return false }
        chatFinding = finding
        return true
    }

    /// Investigates the focused finding by resuming the reviewer's own session
    private func resumeReviewerForFocusedFinding() -> Bool {
        guard canResume, isAvailable(.investigate), let finding = focusedFinding ?? deckCurrentId.flatMap({ id in
            recommendations.first { $0.id == id }
        }), let review, !center.isRunning(finding.id) else { return false }
        HeadlessPRReview.investigate(finding: finding, review: review, store: store, resume: true)
        return true
    }

    /// J and K move, E edits, I investigates, R resumes the reviewer, A asks about a finding,
    /// and X skips in the deck
    private func handleLetterKey(_ press: KeyPress) -> KeyPress.Result {
        // ⌘K and the like belong to the menus, not to the bare letter keys
        guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
        switch press.characters {
        case "j": return handleKey(.next)
        case "k": return handleKey(.previous)
        case "e": return handleKey(.edit)
        case "i": return handleKey(.investigate)
        case "a": return askAboutFocusedFinding() ? .handled : .ignored
        case "r": return resumeReviewerForFocusedFinding() ? .handled : .ignored
        case "x" where findingsPresentation == .deck: return handleDeckDecision(keep: false)
        default: return .ignored
        }
    }

    // MARK: - Triage deck

    /// The deck shows the focused finding; with none focused, the first one in the list
    private var deckCurrentId: UUID? {
        let ids = orderedIds
        if let focusedFindingId, ids.contains(focusedFindingId) { return focusedFindingId }
        return ids.first
    }

    private var deckBody: some View {
        let ids = orderedIds
        let currentId = deckCurrentId
        let position = currentId.flatMap { ids.firstIndex(of: $0) }
        let finding = currentId.flatMap { id in recommendations.first { $0.id == id } }
        let nextFinding = position.flatMap { index in
            index + 1 < ids.count ? recommendations.first { $0.id == ids[index + 1] } : nil
        }
        return VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                deckStatusLine(position: position, finding: finding, ids: ids, showsCounts: true)
                deckStatusLine(position: position, finding: finding, ids: ids, showsCounts: false)
            }

            if let finding {
                // A short finding sits at its own height with the keys under it; a long one scrolls
                DeckCardScroller { deckCard(finding) }
                    .layoutPriority(1)
                    .accessibilityIdentifier("deck-card")

                deckControls(for: finding)

                deckExcerpt(for: finding)

                if let nextFinding {
                    HStack(spacing: 6) {
                        Text("Next")
                            .foregroundStyle(.secondary)
                        Image(systemName: nextFinding.severity.icon)
                            .foregroundStyle(.secondary)
                        Text(nextFinding.title)
                            .lineLimit(1)
                    }
                    .font(AppTypography.font(.caption))
                } else if deckDecidedIds.isSuperset(of: ids), !ids.isEmpty {
                    Label(selectedCount > 0
                          ? "Every finding is decided. Post the kept ones below."
                          : "Every finding is decided and none is kept.",
                          systemImage: "checkmark.circle")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(Color.appSuccess)
                        .accessibilityIdentifier("deck-done")
                }
                Spacer(minLength: 0)
            } else {
                ContentUnavailableView("No Findings to Triage", systemImage: "checkmark.circle",
                                       description: Text("Every finding in this filter is posted or hidden."))
                    .frame(maxHeight: .infinity)
            }
        }
        .onAppear { if focusedFindingId == nil { focusedFindingId = ids.first } }
        // The deck shows discussion beside the change, so it needs the current one, as the diff window does
        .task(id: reviewId) {
            guard let review, workspace.liveConversation == nil else { return }
            await workspace.loadLiveConversation(for: review)
        }
        .onChange(of: reviewId) { _, _ in deckDecidedIds = [] }
    }

    private func deckStatusLine(position: Int?, finding: PRRecommendation?, ids: [UUID],
                                showsCounts: Bool) -> some View {
        HStack(spacing: 10) {
            if let position {
                Text("Finding \(position + 1) of \(ids.count)")
                    .font(AppTypography.font(.callout).weight(.semibold))
                    .accessibilityIdentifier("deck-position")
            }
            if let finding {
                // As large as the position beside it and in the severity's colour, so it reads at a glance
                let tone = severityTone(for: finding.severity)
                let heading = severityScheme.heading(for: finding.severity)
                Label(heading, systemImage: finding.severity.icon)
                    .font(AppTypography.font(.callout).weight(.semibold))
                    .foregroundStyle(tone.foreground)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(tone.fill, in: .rect(cornerRadius: AppCornerRadius.compact, style: .continuous))
                    .accessibilityLabel("Severity: \(heading)")
                    .accessibilityIdentifier("deck-severity")
            }
            if showsCounts {
                ProgressView(value: Double(deckDecidedIds.intersection(ids).count), total: Double(max(ids.count, 1)))
                    .frame(maxWidth: 160)
                    .accessibilityLabel("Decided \(deckDecidedIds.intersection(ids).count) of \(ids.count)")
            }
            Spacer(minLength: 8)
            if showsCounts {
                Text("Kept \(selectedCount) · Decided \(deckDecidedIds.intersection(ids).count) of \(ids.count)")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("deck-counts")
            }
            Button("Show List", systemImage: "list.bullet") { findingsPresentation = .list }
                .controlSize(.small)
                .help("Show every finding as a list. Settings → Layout sets the default.")
                .accessibilityIdentifier("deck-show-list")
        }
    }

    /// GitHub inline threads for the deck's excerpt: the current discussion once fetched, else what
    /// the review saw
    private var deckThreads: [ReviewConversationThread] {
        guard let review else { return [] }
        return (workspace.liveConversation ?? workspace.conversation(for: review))?.diffThreads ?? []
    }

    /// Comments posted after the review, marked as in the diff window
    private var deckNewCommentIDs: Set<String> {
        guard let snapshot = review?.conversation, let live = workspace.liveConversation else { return [] }
        return live.commentIDs(newSince: snapshot)
    }

    /// The change under the finding: its hunk only, from the diff the review already loaded
    @ViewBuilder
    private func deckExcerpt(for finding: PRRecommendation) -> some View {
        if let diff = workspace.diff {
            switch DiffExcerpt.make(for: finding, in: diff) {
            case .excerpt(let excerpt):
                DiffExcerptView(excerpt: excerpt, threads: excerpt.threads(from: deckThreads),
                                newCommentIDs: deckNewCommentIDs)
            case .notInDiff(let reason):
                Label(reason + " Open in Diff shows the whole file.", systemImage: "text.badge.xmark")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                    // Bounded, never fixedSize: AppKit measures the column at zero width, where this
                    // wrapped to one letter per line and made the window taller than the screen
                    .lineLimit(3)
                    .accessibilityIdentifier("deck-diff-excerpt-missing")
            case .noLocation:
                EmptyView()
            }
        }
    }

    private func deckCard(_ finding: PRRecommendation) -> some View {
        severitySection(finding.severity, items: [finding], showsHeader: false)
            .padding(4)
    }

    /// The deck's bar in the chosen layout. Narrow columns keep the key caps and drop the titles,
    /// which stay in help and accessibility; narrower still, the keys take two rows. The last
    /// choice is what a column too narrow for every choice gets, and AppKit makes its width the
    /// column's minimum, squeezing the other columns, so the last choice must be the narrowest.
    @ViewBuilder
    private func deckControls(for finding: PRRecommendation) -> some View {
        switch actionsLayout {
        case .classic:
            ViewThatFits(in: .horizontal) {
                deckKeys(for: finding, showsTitles: true)
                deckKeys(for: finding, showsTitles: false)
                VStack(alignment: .leading, spacing: 8) {
                    deckActionKeys(for: finding, showsTitles: false)
                    deckMoveKeys(for: finding)
                }
            }
        case .bar:
            let set = deckActionSet(for: finding)
            // Each choice names its width, so this is the only ViewThatFits measuring the bar
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    FindingActionBar(set: set, showsKeys: true, showsTitles: true)
                    Spacer(minLength: 8)
                    deckDecisionKeys(for: finding, showsSkip: true, showsTitles: true)
                }
                VStack(alignment: .leading, spacing: 8) {
                    FindingActionBar(set: set, showsKeys: true, showsTitles: true)
                    deckDecisionKeys(for: finding, showsSkip: true, showsTitles: true)
                }
                VStack(alignment: .leading, spacing: 8) {
                    FindingActionBar(set: set, showsKeys: false, showsTitles: false)
                    deckDecisionKeys(for: finding, showsSkip: true, showsTitles: false)
                }
            }
        case .strip, .agentMenu:
            let set = deckActionSet(for: finding)
            VStack(alignment: .leading, spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    deckLeanBar(for: finding, set: set, showsTitles: true)
                    deckLeanBar(for: finding, set: set, showsTitles: false)
                }
                // The card's own buttons answer to keys too; the line says which
                FindingKeyHint(set: set, actions: actionsLayout == .strip
                               ? [.investigate, .ask, .edit, .delete]
                               : [.investigate, .resumeReviewer, .ask, .edit, .delete])
            }
        }
    }

    /// Card strip and Agent menu: the bar holds only Skip, Open in Diff and the decisions
    private func deckLeanBar(for finding: PRRecommendation, set: FindingActionSet, showsTitles: Bool) -> some View {
        HStack(spacing: 8) {
            FindingActionButton(action: .skip, showsKey: true, showsTitle: showsTitles) {
                _ = handleDeckDecision(keep: false)
            }
            .disabled(finding.isApplied)
            .accessibilityIdentifier("deck-skip")
            if set.offers(.openInDiff) {
                FindingActionButton(action: .openInDiff, showsKey: true, showsTitle: showsTitles) {
                    set.perform(.openInDiff)
                }
            }
            Spacer(minLength: 8)
            deckDecisionKeys(for: finding, showsSkip: false, showsTitles: showsTitles)
        }
    }

    /// Previous, (Skip,) Keep and Next, the same in every layout built from the catalog
    private func deckDecisionKeys(for finding: PRRecommendation, showsSkip: Bool, showsTitles: Bool) -> some View {
        HStack(spacing: 8) {
            FindingActionButton(action: .previous, showsKey: true, showsTitle: false) { perform(.previous) }
            if showsSkip {
                FindingActionButton(action: .skip, showsKey: true, showsTitle: showsTitles) {
                    _ = handleDeckDecision(keep: false)
                }
                .disabled(finding.isApplied)
                .accessibilityIdentifier("deck-skip")
            }
            FindingActionButton(action: .keep, showsKey: true, isEmphasized: true) {
                _ = handleDeckDecision(keep: true)
            }
            .disabled(finding.isApplied)
            .accessibilityIdentifier("deck-keep")
            FindingActionButton(action: .next, showsKey: true, showsTitle: false) { perform(.next) }
        }
        .fixedSize()
    }

    /// What the deck's card can do, through the same handlers as the keys
    private func deckActionSet(for finding: PRRecommendation) -> FindingActionSet {
        var set = FindingActionSet(hasInvestigation: investigation(for: finding.id) != nil)
        if isAvailable(.investigate), !center.isRunning(finding.id) {
            set[.investigate] = { perform(.investigate) }
            if canResume { set[.resumeReviewer] = { _ = resumeReviewerForFocusedFinding() } }
        }
        if review != nil { set[.ask] = { _ = askAboutFocusedFinding() } }
        if isAvailable(.edit) { set[.edit] = { perform(.edit) } }
        if isAvailable(.delete) { set[.delete] = { perform(.delete) } }
        if isAvailable(.openInDiff) { set[.openInDiff] = { perform(.openInDiff) } }
        return set
    }

    private func deckKeys(for finding: PRRecommendation, showsTitles: Bool) -> some View {
        HStack(spacing: 8) {
            deckActionKeys(for: finding, showsTitles: showsTitles)
            Spacer(minLength: 8)
            deckMoveKeys(for: finding)
        }
    }

    private func deckActionKeys(for finding: PRRecommendation, showsTitles: Bool) -> some View {
        HStack(spacing: 8) {
            DeckKeyButton(title: "Skip", key: "X", systemImage: "xmark", showsTitle: showsTitles) {
                _ = handleDeckDecision(keep: false)
            }
            .disabled(finding.isApplied)
            .accessibilityIdentifier("deck-skip")
            DeckKeyButton(title: "Edit", key: "E", systemImage: "pencil", showsTitle: showsTitles) { perform(.edit) }
                .disabled(!isAvailable(.edit))
            DeckKeyButton(title: "Investigate", key: "I", systemImage: "magnifyingglass", showsTitle: showsTitles) {
                perform(.investigate)
            }
            .disabled(!isAvailable(.investigate))
            DeckKeyButton(title: "Ask", key: "A", systemImage: FindingAction.ask.systemImage,
                          showsTitle: showsTitles) { _ = askAboutFocusedFinding() }
                .disabled(review == nil)
                .accessibilityIdentifier("deck-ask")
            DeckKeyButton(title: "Open in Diff", key: "↩", systemImage: FindingAction.openInDiff.systemImage,
                          showsTitle: showsTitles) { perform(.openInDiff) }
                .disabled(!isAvailable(.openInDiff))
        }
    }

    private func deckMoveKeys(for finding: PRRecommendation) -> some View {
        HStack(spacing: 8) {
            DeckKeyButton(title: "Previous", key: "←", systemImage: "chevron.left", showsTitle: false) {
                perform(.previous)
            }
            DeckKeyButton(title: "Keep", key: "Space", systemImage: "checkmark", isEmphasized: true) {
                _ = handleDeckDecision(keep: true)
            }
            .disabled(finding.isApplied)
            .accessibilityIdentifier("deck-keep")
            DeckKeyButton(title: "Next", key: "→", systemImage: "chevron.right", showsTitle: false) { perform(.next) }
        }
    }

    /// Keep selects the finding for posting and Skip clears it; both then move to the next one
    private func handleDeckDecision(keep: Bool) -> KeyPress.Result {
        guard editingFindingId == nil, let id = deckCurrentId,
              let finding = recommendations.first(where: { $0.id == id }), !finding.isApplied else { return .ignored }
        focusedFindingId = id
        if finding.isApproved != keep { toggleApproval(id: id) }
        deckDecidedIds.insert(id)
        focusedFindingId = FindingKeyboard.nextId(from: id, in: orderedIds, step: 1)
        return .handled
    }

    /// A key acts only while the list itself is being read: an open comment editor owns the
    /// keyboard, and a key with nothing to act on is left to whatever else wants it.
    private func handleKey(_ command: FindingCommand) -> KeyPress.Result {
        guard FindingKeyboard.shouldHandle(isEditing: editingFindingId != nil, isAvailable: isAvailable(command)) else { return .ignored }
        perform(command)
        return .handled
    }

    private func selectAll() {
        let filteredIds = Set(filteredRecommendations.map(\.id))
        for index in recommendations.indices where filteredIds.contains(recommendations[index].id)
            && !recommendations[index].isApplied
            && (externalDuplicates[recommendations[index].id] == nil || postAnywayFindingIds.contains(recommendations[index].id)) {
            recommendations[index].isApproved = true
        }
    }

    private func deselectAll() {
        let filteredIds = Set(filteredRecommendations.map(\.id))
        for index in recommendations.indices where filteredIds.contains(recommendations[index].id) && !recommendations[index].isApplied {
            recommendations[index].isApproved = false
        }
    }

    private func severityColor(for severity: RecommendationSeverity) -> Color {
        switch severity {
        case .critical: return Color.appError
        case .warning: return Color.appAccent
        case .suggestion: return .appPrimary
        case .nitpick: return .gray
        }
    }

    private func severityTone(for severity: RecommendationSeverity) -> AppStatusTone {
        switch severity {
        case .critical: .destructive
        case .warning: .warning
        case .suggestion: .action
        case .nitpick: .neutral
        }
    }

    private func toggleApproval(id: UUID) {
        guard externalDuplicates[id] == nil || postAnywayFindingIds.contains(id) else { return }
        findingState.toggleApproval(id: id)
    }

    private func dropDuplicateFinding(id: UUID) {
        guard let index = recommendations.firstIndex(where: { $0.id == id }),
              let match = externalDuplicates[id]?.first else { return }
        let reason = "Already reported by @\(match.comment.author) in an existing PR comment"
        FindingDeletionHandler.recordRejection(
            recommendations[index],
            reason: reason,
            target: RejectionTarget(repoPath: repoPath, review: review, reviewStore: store)
        )
        recommendations.remove(at: index)
        externalDuplicates.removeValue(forKey: id)
        postAnywayFindingIds.remove(id)
        workspace.threadReplyTargets[id] = nil
        workspace.threadReplyDrafts[id] = nil
    }

    /// Asks the model for the short reply. The task outlives the view on purpose: it is bounded
    /// by the dedup timeout and writes only to the workspace, which the diff window posts from too.
    private func draftThreadReply(for id: UUID) {
        guard let finding = recommendations.first(where: { $0.id == id }),
              let matched = externalDuplicates[id], workspace.threadReplyDrafts[id] != .drafting else { return }
        // The whole thread, replies included, so the draft does not repeat a later reply
        let rootId = workspace.threadReplyTargets[id]
        let thread = conversation.map { ExternalCommentDeduplicator.inlineComments(in: $0) }?
            .filter { $0.rootCommentDatabaseId == rootId } ?? []
        let comments = thread.isEmpty ? matched : thread
        workspace.threadReplyDrafts[id] = .drafting
        let workspace = workspace
        let repoPath = repoPath
        let reviewKey = "thread-reply-\(reviewId.uuidString)-\(id.uuidString)"
        Task {
            let provider = PRReviewProviderManager.shared.provider(forRepoPath: repoPath)
            let draft = await ThreadReplyDrafter.run(
                finding: finding, comments: comments, provider: provider,
                executablePath: provider.cliExecutablePath, repoPath: repoPath, reviewKey: reviewKey
            )
            // Post anyway or Drop since the click: the draft has no finding to belong to
            guard workspace.threadReplyTargets[id] != nil else { return }
            workspace.threadReplyDrafts[id] = draft
            if draft == .nothingToAdd {
                // Nothing to post: back to the unselected duplicate
                workspace.threadReplyTargets[id] = nil
                workspace.postAnywayFindingIds.remove(id)
                if let index = workspace.findingState.recommendations.firstIndex(where: { $0.id == id }) {
                    workspace.findingState.recommendations[index].isApproved = false
                }
            }
        }
    }

    /// Posts every selected finding as one review: inline comments where the diff can place them,
    /// the rest as paragraphs in the review body. Falls back to the one-by-one path, unchanged,
    /// when GitHub refuses the review call, so a finding is never lost to it.
    private func postSelected(verdict: GitHubService.ReviewVerdict) async {
        // Checked here, where every path arrives: a second Return or click queued a second
        // task before the first one set the flag, and the PR got the same review twice.
        guard !isPosting else { return }
        // The findings the sheet named when it opened, less any deselected since. Read fresh
        // here, a selection made in the diff window while the sheet was open went up with a
        // verdict and a summary chosen for another set.
        let confirmed = confirmedPostIDs
        confirmedPostIDs = nil
        let toPost = ReviewPostingSelection.eligible(recommendations)
            .filter { confirmed?.contains($0.id) ?? true }
        guard !toPost.isEmpty else { return }

        isPosting = true
        postingError = nil
        movedOffLineNotice = nil

        let coordinator = ReviewPostingCoordinator.live(
            prNumber: prNumber,
            repoPath: repoPath,
            severityScheme: severityScheme,
            knownCommitSha: review?.commitSha
        )
        let outcome = await coordinator.post(toPost, verdict: verdict, summary: summaryToPost,
                                             threadReplies: workspace.threadReplies)
        apply(outcome)

        isPosting = false
    }

    /// Applies what the coordinator did: mark the findings it posted, record the acceptances and
    /// the review's posted ids, and surface the same success/fallback banners as before.
    private func apply(_ outcome: ReviewPostingCoordinator.Outcome) {
        if !outcome.postedIds.isEmpty {
            let postedIDs = Set(outcome.postedIds)
            let posted = recommendations.filter { postedIDs.contains($0.id) }
            recommendations = ReviewPostingSelection.applying(postedIds: outcome.postedIds, to: recommendations)
            // Posted means the team acts on findings like these
            FeedbackStore.shared.addAcceptances(posted, repoPath: repoPath, prURL: review?.prURL.absoluteString,
                                                reviewId: reviewId)
            // Only the verdict GitHub took: a fallback that could not post an approval is not approved
            store.markRecommendationsPosted(reviewId: reviewId, recommendationIds: posted.map { $0.id.uuidString },
                                            verdict: outcome.postedVerdict?.rawValue, commentIds: outcome.commentIds)
            skipCandidates = recommendations.filter { !$0.isApplied }.map(\.id)
        }

        // The banner below only helps while this review is on screen. Posting continues when you
        // move to another PR, so a failure is recorded as well as shown.
        for message in outcome.errors {
            Logger.error("PostComment", "Posting failed on #\(prNumber) in \(repoPath)", context: ["detail": message])
        }

        movedOffLineNotice = outcome.movedOffLineNotice
        postingError = outcome.postingError
        successMessage = outcome.successMessage
    }

    private func recordSkips(_ reason: SkipReason) {
        let ids = Set(skipCandidates)
        let count = reason.record(recommendations.filter { ids.contains($0.id) },
                                  target: RejectionTarget(repoPath: repoPath, review: review, reviewStore: store))
        skipCandidates = []
        successMessage = count == 1 ? "Recorded \"\(reason.title)\" for 1 finding."
            : "Recorded \"\(reason.title)\" for \(count) findings."
    }

    private var postSelectedButton: some View {
        Button {
            requestPost(verdict: .comment)
        } label: {
            if isPosting {
                ProgressView()
                    .controlSize(.small)
            } else {
                Label("Post Selected (\(selectedCount))", systemImage: "paperplane.fill")
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .buttonStyle(.consistentPrimary)
        .controlSize(.small)
        .disabled(selectedCount == 0 || isPosting || isCheckingExternalComments || isVerifying || isDraftingThreadReply)
        .accessibilityIdentifier("post-verdict-comment")
        .accessibilityValue(
            didResolvePosterLogin ? (canApprove ? "Approve available" : "Approve unavailable") : "Approval options loading"
        )
        .findingAction("Post with Approve", when: canApprove && selectedCount > 0 && !isPosting) {
            requestPost(verdict: .approve)
        }
        .findingAction("Post with Request changes", when: selectedCount > 0 && !isPosting) {
            requestPost(verdict: .requestChanges)
        }
    }

    private var isDraftingThreadReply: Bool { workspace.isDraftingThreadReply }

    private func requestPost(verdict: GitHubService.ReviewVerdict = .comment) {
        guard selectedCount > 0, !isPosting, !isCheckingExternalComments, !isVerifying,
              !isDraftingThreadReply else { return }
        postVerdict = verdict
        if confirmBeforePosting {
            confirmedPostIDs = Set(ReviewPostingSelection.eligible(recommendations).map(\.id))
            showPostConfirmation = true
        } else {
            confirmedPostIDs = nil
            summaryToPost = nil
            Task { await postSelected(verdict: verdict) }
        }
    }

}

/// The reply a duplicate finding will add to the existing thread, or why there is none
private struct ThreadReplyDraftView: View {
    let draft: ThreadReplyDraft
    let onEdit: (String) -> Void
    let fieldIdentifier: String

    var body: some View {
        switch draft {
        case .drafting:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Drafting a short reply…")
            }
            .font(AppTypography.font(.caption))
            .foregroundStyle(.secondary)
        case .ready(let text):
            VStack(alignment: .leading, spacing: 2) {
                Text("Reply to post. Edit it here; an empty reply posts the finding's comment.")
                    .font(AppTypography.font(.caption2))
                    .foregroundStyle(.secondary)
                TextField("Reply", text: Binding(get: { text }, set: onEdit), axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .font(AppTypography.font(.caption))
                    .lineLimit(1...8)
                    .accessibilityIdentifier(fieldIdentifier)
            }
        case .unavailable:
            Text("A short reply could not be drafted. The finding's comment posts as the reply.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        case .nothingToAdd:
            Text("The thread already covers this finding. There is nothing to add.")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
    }
}

/// Keep verification notices scrollable and give their text a readable measurement width.
/// AppKit probes columns at zero width; unconstrained wrapping can otherwise report thousands
/// of points of minimum height. The detail column itself has a 400-point minimum width.
struct RecommendationScrollBody<Content: View>: View {
    var warning: String?
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppSpacing.control) {
                if let warning {
                    AppMessageBanner(message: warning)
                        .frame(minWidth: 320, alignment: .leading)
                }
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

enum PostedFindingFilter: String, CaseIterable {
    case notPosted = "not-posted"
    case posted

    var label: String {
        switch self {
        case .notPosted: "Not posted"
        case .posted: "Posted"
        }
    }

    func includes(_ finding: PRRecommendation) -> Bool {
        switch self {
        case .notPosted: !finding.isApplied
        case .posted: finding.isApplied
        }
    }
}

/// Posted findings need no more work, so they fold into one closed line under the open ones
private struct PostedFindingsGroup: View {
    let count: Int
    @Binding var isExpanded: Bool

    var body: some View {
        Button {
            isExpanded.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(AppTypography.font(.caption2))
                    .foregroundStyle(.secondary)
                    .frame(width: 10)
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color.appSuccess)
                Text("Posted (\(count))")
                    .font(AppTypography.font(.subheadline))
                    .fontWeight(.semibold)
                Spacer(minLength: 0)
                Text(isExpanded ? "Hide" : "Show")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            }
            .padding(8)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background(Color.appQuietFill, in: .rect(cornerRadius: AppCornerRadius.card, style: .continuous))
        .padding(.top, 8)
        .accessibilityIdentifier("posted-findings-group")
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    }
}

// MARK: - Follow-up

/// What the commits since the previous review did to its findings: a disclosure, collapsed to one
/// line of counts, that opens to the addressed and obsolete findings with the agent's note on each.
/// The deck's card at its own height, scrolling when the deck has less room. One copy of the
/// card: a vertical `ViewThatFits` built two, each with its own editor and verdict state, and
/// swapped them when the card's height crossed the room left, losing typed text.
private struct DeckCardScroller<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var contentHeight: CGFloat?

    var body: some View {
        ScrollView {
            content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: contentHeight)
    }
}

/// Mirrors the investigation block under a finding.
private struct FollowUpSection: View {
    let outcomes: FindingOutcomes
    let resolved: [ResolvedFinding]
    /// How the previous review's posted findings fared
    var previousPostedSummary: String?
    /// The rows carry a "New since" badge only when some findings were carried over
    var marksNewFindings = true
    var onNavigateToFile: ((String, Int?) -> Void)?

    /// Closed by default: the counts answer the usual question, and opening is one click.
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // A plain button rather than a DisclosureGroup: outside a Form or a List that control
            // lays out unpredictably on macOS, which this app has already been bitten by once.
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(AppTypography.font(.caption2))
                        .foregroundStyle(.secondary)
                        .frame(width: 10)
                    Image(systemName: "plus.forwardslash.minus")
                        .foregroundStyle(Color.appAction)
                    Text("Follow-up since \(outcomes.shortSha)")
                        .font(AppTypography.font(.subheadline))
                        .fontWeight(.semibold)
                    Text(outcomes.summaryWithoutSha)
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                    if let previousPostedSummary {
                        Text("· \(previousPostedSummary)")
                            .font(AppTypography.font(.caption))
                            .foregroundStyle(.secondary)
                            .help("Only findings posted from the previous review; obsolete findings are separate from addressed findings.")
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("review-finding-status-summary")

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    if resolved.isEmpty {
                        Text(outcomes.previousTotal == 0
                             ? "The previous review had no findings."
                             : "The new commits closed none of the previous findings; every one is still open below.")
                            .font(AppTypography.font(.caption))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ForEach(resolved) { finding in
                            ResolvedFindingRow(finding: finding, onNavigateToFile: onNavigateToFile)
                        }
                    }
                    if outcomes.newFindings > 0 {
                        Text(marksNewFindings
                             ? "\(outcomes.newFindings) new finding\(outcomes.newFindings == 1 ? "" : "s") tagged \"new since \(outcomes.shortSha)\" below."
                             : "Every finding below is new since \(outcomes.shortSha).")
                            .font(AppTypography.font(.caption))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.leading, 16)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.appAction.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous))
    }
}

/// One closed finding: status, title, location and the agent's reason. Click opens the file.
private struct ResolvedFindingRow: View {
    let finding: ResolvedFinding
    var onNavigateToFile: ((String, Int?) -> Void)?

    private var canNavigate: Bool { finding.file != nil && onNavigateToFile != nil }

    var body: some View {
        Button {
            if let file = finding.file { onNavigateToFile?(file, finding.line) }
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: finding.status == .addressed ? "checkmark.circle.fill" : "minus.circle.fill")
                    .foregroundStyle(finding.status == .addressed ? Color.appSuccess : .gray)
                    .help(finding.status == .addressed ? "Fixed by the new commits" : "The code or the concern is gone")
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        if let type = finding.type {
                            Image(systemName: type.icon)
                                .font(AppTypography.font(.caption))
                                .foregroundStyle(.secondary)
                        }
                        Text(finding.title)
                            .font(AppTypography.font(.callout))
                            .fontWeight(.medium)
                        Text(finding.status == .addressed ? "addressed" : "obsolete")
                            .font(AppTypography.font(.caption2))
                            .foregroundStyle(finding.status == .addressed ? Color.appSuccess : .secondary)
                    }
                    if !finding.location.isEmpty {
                        Text(finding.location)
                            .font(AppTypography.font(.caption).monospaced())
                            .foregroundStyle(.secondary)
                    }
                    if let note = finding.note, !note.isEmpty {
                        Text(note)
                            .font(AppTypography.font(.caption))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!canNavigate)
    }
}

// MARK: - Supporting Views

private struct SeveritySection: View {
    let severity: RecommendationSeverity
    /// The repository's word for this level
    let label: String
    let items: [PRRecommendation]
    /// Off inside the folded Posted group, which already names what it holds
    var showsHeader = true
    /// The tidy layout: a small header and one-line rows until a row is focused
    var isTidy = false
    var actionsLayout = FindingActionsLayout.classic
    /// The deck draws its own bar under the card
    var isInDeck = false
    /// Which finding is being edited, owned by the list so the keys can stay out of the text
    @Binding var editingFindingId: UUID?
    /// Which finding has been asked to confirm its deletion
    @Binding var deleteRequestId: UUID?
    /// The finding the ring is on
    var focusedId: UUID?
    var onFocus: ((UUID) -> Void)?
    /// Set on incremental reviews: findings not carried over are new since this commit
    var newSinceSha: String? = nil
    /// Why the diff cannot carry a finding; nil when it can or the diff is not loaded
    var offDiffReason: (PRRecommendation) -> String? = { _ in nil }
    let onToggle: (UUID) -> Void
    var onNavigateToFile: ((String, Int?) -> Void)?
    var investigationFor: (UUID) -> FindingInvestigation? = { _ in nil }
    var progressFor: (UUID) -> InvestigationProgress? = { _ in nil }
    var canResume = false
    var carriedIds: Set<UUID> = []
    var externalDuplicates: [UUID: [ExternalCommentDuplicate]] = [:]
    var nearbyComments: [UUID: [ExternalCommentDuplicate]] = [:]
    var postAnywayFindingIds: Set<UUID> = []
    var onPostAnyway: (UUID) -> Void = { _ in }
    var threadReplyFindingIds: Set<UUID> = []
    var onReplyInThread: (UUID) -> Void = { _ in }
    var threadReplyDrafts: [UUID: ThreadReplyDraft] = [:]
    var onEditThreadReply: (UUID, String) -> Void = { _, _ in }
    var onDropDuplicate: (UUID) -> Void = { _ in }
    var onInvestigate: ((PRRecommendation, Bool) -> Void)?
    var onStopInvestigation: ((PRRecommendation) -> Void)?
    var onAsk: ((PRRecommendation) -> Void)?
    var onApplySuggestion: ((PRRecommendation, DiffSuggestion) -> Void)?
    var onAppendToComment: ((PRRecommendation, String) -> Void)?
    var onUpdateComment: ((PRRecommendation, String) -> Void)?
    var onDelete: ((PRRecommendation, String?) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if showsHeader && isTidy {
                HStack(spacing: 6) {
                    Image(systemName: severity.icon)
                        .foregroundStyle(severityColor)
                        .font(AppTypography.font(.caption))
                    Text("\(label.uppercased()) · \(items.count)")
                        .font(AppTypography.font(.caption).weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 10)
                .accessibilityElement(children: .combine)
            } else if showsHeader {
                HStack(spacing: 6) {
                    Image(systemName: severity.icon)
                        .foregroundStyle(severityColor)
                    Text(label)
                        .font(AppTypography.font(.subheadline))
                        .fontWeight(.semibold)
                    Text("(\(items.count))")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 8)
            }

            // Items
            ForEach(items) { item in
                RecommendationRow(
                    recommendation: item,
                    onToggle: { onToggle(item.id) },
                    isEditing: Binding(
                        get: { editingFindingId == item.id },
                        set: { editingFindingId = $0 ? item.id : nil }
                    ),
                    isDeleteRequested: Binding(
                        get: { deleteRequestId == item.id },
                        set: { deleteRequestId = $0 ? item.id : nil }
                    ),
                    isFocused: focusedId == item.id,
                    isTidy: isTidy,
                    actionsLayout: actionsLayout,
                    isInDeck: isInDeck,
                    onFocus: { onFocus?(item.id) },
                    onNavigateToFile: onNavigateToFile,
                    investigation: investigationFor(item.id),
                    progress: progressFor(item.id),
                    canResume: canResume,
                    isCarriedOver: carriedIds.contains(item.id),
                    newSinceSha: carriedIds.contains(item.id) ? nil : newSinceSha,
                    offDiffReason: offDiffReason(item),
                    externalDuplicates: externalDuplicates[item.id] ?? [],
                    nearbyComments: nearbyComments[item.id] ?? [],
                    isPostAnyway: postAnywayFindingIds.contains(item.id),
                    onPostAnyway: { onPostAnyway(item.id) },
                    isThreadReply: threadReplyFindingIds.contains(item.id),
                    onReplyInThread: { onReplyInThread(item.id) },
                    threadReplyDraft: threadReplyDrafts[item.id],
                    onEditThreadReply: { onEditThreadReply(item.id, $0) },
                    onDropDuplicate: { onDropDuplicate(item.id) },
                    onInvestigate: onInvestigate.map { handler in { resume in handler(item, resume) } },
                    onStopInvestigation: onStopInvestigation.map { handler in { handler(item) } },
                    onAsk: onAsk.map { handler in { handler(item) } },
                    onApplySuggestion: onApplySuggestion.map { handler in { fix in handler(item, fix) } },
                    onAppendToComment: onAppendToComment.map { handler in { text in handler(item, text) } },
                    onUpdateComment: onUpdateComment.map { handler in { newComment in handler(item, newComment) } },
                    onDelete: onDelete.map { handler in { reason in handler(item, reason) } }
                )
                .id(item.id)
            }
        }
    }

    private var severityColor: Color {
        switch severity {
        case .critical: return Color.appError
        case .warning: return Color.appAccent
        case .suggestion: return .appPrimary
        case .nitpick: return .gray
        }
    }
}

/// Keep presentation and focus changes out of the lazy SwiftUI row's state. The explanation
/// uses only native labels, so measuring its window cannot re-enter the recommendation layout.
/// The confidence level as its bar symbol; a click explains it in a popover
struct RecommendationConfidenceButton: NSViewRepresentable {
    let confidence: RecommendationConfidence
    let findingID: UUID
    var tint: NSColor = .secondaryLabelColor

    func makeCoordinator() -> Coordinator {
        Coordinator(confidence: confidence, findingID: findingID)
    }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton()
        button.title = ""
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.target = context.coordinator
        button.action = #selector(Coordinator.toggleExplanation(_:))
        button.setAccessibilityHelp("Explains the evidence behind confidence and its limits")
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.update(confidence: confidence, findingID: findingID)
        button.image = NSImage(systemSymbolName: confidence.icon, variableValue: confidence.iconLevel ?? 1,
                               accessibilityDescription: nil)
        button.contentTintColor = tint
        button.toolTip = "\(confidence.label). Click for what it means."
        button.setAccessibilityLabel(confidence.label)
        button.setAccessibilityIdentifier("recommendation-confidence-\(findingID.uuidString)")
        button.symbolConfiguration = NSImage.SymbolConfiguration(
            pointSize: AppTypography.pointSize(.caption), weight: .regular
        )
    }

    static func dismantleNSView(_ button: NSButton, coordinator: Coordinator) {
        coordinator.close()
        button.target = nil
    }

    @MainActor
    final class Coordinator: NSObject {
        private var confidence: RecommendationConfidence
        private var findingID: UUID
        private(set) var popover: NSPopover?

        init(confidence: RecommendationConfidence, findingID: UUID) {
            self.confidence = confidence
            self.findingID = findingID
        }

        func update(confidence: RecommendationConfidence, findingID: UUID) {
            guard self.confidence != confidence || self.findingID != findingID else { return }
            close()
            self.confidence = confidence
            self.findingID = findingID
        }

        @objc func toggleExplanation(_ button: NSButton) {
            if popover?.isShown == true {
                close()
                return
            }
            guard button.window != nil else { return }

            let controller = NSViewController()
            let content = NSStackView()
            content.orientation = .vertical
            content.alignment = .leading
            content.spacing = 8
            content.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
            let labels: [(String, NSFont, NSColor)] = [
                (confidence.label, .boldSystemFont(ofSize: AppTypography.pointSize(.headline)), .labelColor),
                (confidence.explanation, .systemFont(ofSize: AppTypography.pointSize(.body)), .labelColor),
                ("Confidence describes evidence. Severity describes impact. They are separate judgments.",
                 .systemFont(ofSize: AppTypography.pointSize(.caption)), .secondaryLabelColor)
            ]
            for (index, (text, font, color)) in labels.enumerated() {
                let label = NSTextField(wrappingLabelWithString: text)
                label.font = font
                label.textColor = color
                label.preferredMaxLayoutWidth = 288
                label.translatesAutoresizingMaskIntoConstraints = false
                label.widthAnchor.constraint(equalToConstant: 288).isActive = true
                if index == 1 {
                    label.setAccessibilityIdentifier("recommendation-confidence-explanation")
                }
                content.addArrangedSubview(label)
            }
            controller.view = content
            let explanation = NSPopover()
            explanation.behavior = .transient
            explanation.animates = false
            explanation.contentViewController = controller
            explanation.contentSize = content.fittingSize
            popover = explanation
            explanation.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
        }

        func close() {
            popover?.close()
            popover = nil
        }
    }
}

private struct RecommendationRow: View {
    let recommendation: PRRecommendation
    let onToggle: () -> Void
    /// Owned by the list: the keyboard has to know when text is being typed into this row
    @Binding var isEditing: Bool
    /// Set to ask the action bar for its delete confirmation
    @Binding var isDeleteRequested: Bool
    /// Draws the ring, so the keyboard and the mouse agree on where the reader is
    var isFocused = false
    /// The tidy layout: the comment takes one line and nearby discussion is a count until focused
    var isTidy = false
    var actionsLayout = FindingActionsLayout.classic
    /// The deck draws its own bar under the card, so the row draws no bar of its own
    var isInDeck = false
    var onFocus: (() -> Void)?
    var onNavigateToFile: ((String, Int?) -> Void)?
    var investigation: FindingInvestigation?
    var progress: InvestigationProgress?
    var canResume = false
    var isCarriedOver = false
    /// Short commit of the previous review when this finding is new since it
    var newSinceSha: String? = nil
    /// Why the diff cannot carry this finding, so it posts in the review body
    var offDiffReason: String? = nil
    var externalDuplicates: [ExternalCommentDuplicate] = []
    var nearbyComments: [ExternalCommentDuplicate] = []
    var isPostAnyway = false
    var onPostAnyway: () -> Void = {}
    /// Posts as a reply under the matching thread instead of a comment of its own
    var isThreadReply = false
    var onReplyInThread: () -> Void = {}
    var threadReplyDraft: ThreadReplyDraft?
    var onEditThreadReply: (String) -> Void = { _ in }
    var onDropDuplicate: () -> Void = {}
    var onInvestigate: ((Bool) -> Void)?
    var onStopInvestigation: (() -> Void)?
    /// Opens the follow-up chat about this finding
    var onAsk: (() -> Void)?
    var onApplySuggestion: ((DiffSuggestion) -> Void)?
    var onAppendToComment: ((String) -> Void)?
    var onUpdateComment: ((String) -> Void)?
    var onDelete: ((String?) -> Void)?

    @State private var editedComment = ""
    @State private var isHovering = false
    /// The verdict's text opens from its chip, so a long summary does not sit under every finding
    @State private var isVerdictExpanded = false

    private var canNavigate: Bool {
        recommendation.canOpenInDiff(hasNavigationHandler: onNavigateToFile != nil)
    }

    private var canEdit: Bool { recommendation.canEditComment(hasEditHandler: onUpdateComment != nil) }
    private var canDelete: Bool { recommendation.canBeDeleted(hasDeleteHandler: onDelete != nil) }
    private var isInvestigating: Bool { progress?.isRunning == true }

    /// In the tidy layout only the focused finding shows its whole comment and nearby discussion
    private var isCollapsed: Bool { isTidy && !isFocused && !isEditing }

    /// Comments near the finding, open or settled, that are not already reported as its duplicate
    private var additionalNearbyComments: [ExternalCommentDuplicate] {
        nearbyComments.filter { nearby in !externalDuplicates.contains { $0.id == nearby.id } }
    }

    /// Row actions appear where the reader is: under the pointer, or on the keyboard's finding
    private var showsRowActions: Bool { (isHovering || isFocused) && !isEditing }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            // Checkbox
            Button(action: onToggle) {
                Image(systemName: checkboxImage)
                    .foregroundStyle(checkboxColor)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .disabled(recommendation.isApplied || (!externalDuplicates.isEmpty && !isPostAnyway))
            .accessibilityLabel("Select recommendation: \(recommendation.title)")
            .accessibilityValue(recommendation.selectionStateDescription)
            .accessibilityHint(externalDuplicates.isEmpty ? "" : "Already reported by \(externalAuthors). Choose Reply in thread to add this finding to that discussion, or Post anyway to post it separately.")
            .accessibilityIdentifier("recommendation-selection-\(recommendation.id.uuidString)")
            // Everything the keyboard does to a finding, by name, using the labels of the
            // buttons it mirrors. The row's gestures and buttons are reachable by mouse only;
            // these give the same actions to anyone driving the app by keyboard or assistive
            // technology, and let a test exercise them without taking over the pointer.
            .findingAction("Select", when: !recommendation.isApplied && (externalDuplicates.isEmpty || isPostAnyway)) {
                onFocus?()
                onToggle()
            }
            .findingAction("Open in diff", when: canNavigate) {
                navigateToFile()
            }
            .findingAction("Edit", when: recommendation.canEditComment(hasEditHandler: onUpdateComment != nil)) {
                onFocus?()
                isEditing = true
            }
            .findingAction("Investigate", when: onInvestigate != nil) {
                onFocus?()
                onInvestigate?(false)
            }
            .findingAction("Ask about this finding", when: onAsk != nil) {
                onAsk?()
            }
            .findingAction("Delete", when: recommendation.canBeDeleted(hasDeleteHandler: onDelete != nil)) {
                onFocus?()
                isDeleteRequested = true
            }

            // The navigation gesture is scoped to the finding's own text inside contentView.
            // Wrapping the whole content made every control below it dead: the investigate
            // buttons for a finding with no file, and the editor and its Save/Cancel while editing.
            contentView

            Spacer()
        }
        .padding(8)
        .contentShape(.rect)
        .onHover { isHovering = $0 }
        .contextMenu { rowMenu }
        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                .stroke(recommendation.isApproved && !recommendation.isApplied ? Color.appAction.opacity(0.5) : Color.clear, lineWidth: AppStroke.hairline)
        )
        // The ring is the palette's own primary, never the severity colour: it says where the
        // reader is, and a critical finding is no more focused than a nitpick.
        .overlay(
            RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                .stroke(isFocused ? Color.appPrimary : Color.clear, lineWidth: AppStroke.focusRing)
        )
        // The editor opens from the keyboard as well as from the Edit button, so the text it
        // starts with is seeded here rather than only in the button.
        .onChange(of: isEditing) { _, editing in
            if editing { editedComment = recommendation.comment }
        }
    }

    @ViewBuilder
    private var contentView: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Title, location and comment all open the file in the diff, as they always did.
            // They are grouped so the gesture covers the finding's description and nothing
            // else: a gesture over the whole row disabled the controls underneath it.
            VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: recommendation.type.icon)
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)

                Text(recommendation.title)
                    .font(AppTypography.font(.callout))
                    .fontWeight(.medium)
                    .foregroundStyle(recommendation.isApplied ? .secondary : .primary)
                    .contentShape(.rect)
                    .onTapGesture { navigateToFile() }
                    .allowsHitTesting(canNavigate && !isEditing)

                Spacer(minLength: 8)

                titleLineActions
            }

            // Where it is and what is known about it, on one line under the title, so every
            // badge starts at the same edge whatever the title's length
            HStack(spacing: 6) {
                if hasLocation {
                    Button(action: navigateToFile) {
                        Text(shortLocation)
                            .font(.appCodeMetadata)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canNavigate || isEditing)
                    .help(recommendation.locationDescription)
                    .accessibilityLabel("Open \(recommendation.locationDescription) in diff")
                    .accessibilityIdentifier("recommendation-location-\(recommendation.id.uuidString)")
                }

                // The reviewer's confidence until a check returns a verdict, which is newer
                // evidence; one mark for every level, so a missing mark never means High
                if investigation == nil || isInvestigating {
                    RecommendationConfidenceButton(
                        confidence: recommendation.confidence,
                        findingID: recommendation.id,
                        tint: NSColor(confidenceTone.foreground)
                    )
                    .frame(width: 20, height: 20)
                }

                if let block = recommendation.postableSuggestion {
                    Image(systemName: "wand.and.stars")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(Color.appAction)
                        .help("Posts as a one-click GitHub suggestion:\n\(block.replacement)")
                        .accessibilityLabel("Posts as a suggestion")
                }

                if isCarriedOver {
                    AppStatusBadge(label: "Still open", tone: .action)
                        .help("Reported by the previous review and not addressed by the new commits")
                } else if let newSinceSha {
                    AppStatusBadge(label: "New since \(newSinceSha)", tone: .success)
                        .help("Found in the commits since the previous review")
                }

                FindingLineBadge(recommendation: recommendation, offDiffReason: offDiffReason)

                if let investigation, !isInvestigating {
                    VerdictChip(verdict: investigation.verdict, isExpanded: $isVerdictExpanded)
                }

                if isCollapsed && !additionalNearbyComments.isEmpty {
                    AppStatusBadge(label: "\(additionalNearbyComments.count) nearby",
                                   systemImage: "text.bubble", tone: .neutral)
                        .help("Open comments within ten lines in the same file. Move to this finding to read them.")
                        .accessibilityIdentifier("nearby-comments-count-\(recommendation.id.uuidString)")
                }

                // The tidy layout keeps an unfocused finding to two lines
                if isCollapsed {
                    Text(recommendation.comment)
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        // Truncates before the badges beside it wrap
                        .layoutPriority(-1)
                        .contentShape(.rect)
                        .onTapGesture { navigateToFile() }
                        .allowsHitTesting(canNavigate)
                }
            }

            if !isEditing && !isCollapsed {
                Text(recommendation.comment)
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .contentShape(.rect)
                    .onTapGesture { navigateToFile() }
                    .allowsHitTesting(canNavigate)
            }
            }

            if !externalDuplicates.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    AppStatusBadge(
                        label: "Already reported by \(externalAuthors)",
                        systemImage: "text.bubble",
                        tone: .warning
                    )
                    externalCommentDetails(externalDuplicates)
                    HStack(spacing: 8) {
                        if externalDuplicates.contains(where: { $0.rootCommentDatabaseId != nil }) {
                            Button(isThreadReply ? "Reply in thread selected" : "Reply in thread", action: onReplyInThread)
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .help("Post this finding as a reply under the existing comment, so its detail lands in the same thread")
                                .accessibilityIdentifier("external-duplicate-reply-\(recommendation.id.uuidString)")
                        }
                        Button(isPostAnyway && !isThreadReply ? "Post anyway selected" : "Post anyway", action: onPostAnyway)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityIdentifier("external-duplicate-post-anyway-\(recommendation.id.uuidString)")
                        Button("Drop", action: onDropDuplicate)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityHint("Remove this finding and remember that another reviewer already reported it")
                            .accessibilityIdentifier("external-duplicate-drop-\(recommendation.id.uuidString)")
                    }
                    if let threadReplyDraft {
                        ThreadReplyDraftView(draft: threadReplyDraft, onEdit: onEditThreadReply,
                                             fieldIdentifier: "external-duplicate-reply-draft-\(recommendation.id.uuidString)")
                    }
                }
                .padding(8)
                .background(Color.appWarning.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.compact, style: .continuous))
                .accessibilityIdentifier("external-duplicate-\(recommendation.id.uuidString)")
            }

            let additionalComments = additionalNearbyComments
            if !additionalComments.isEmpty && !isCollapsed {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 10) {
                        externalCommentDetails(additionalComments)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                } label: {
                    Label("Nearby discussion (\(additionalComments.count))", systemImage: "text.bubble")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                }
                .help("Open comments within ten lines in the same file. They may describe a different concern.")
                .padding(10)
                .background(Color.secondary.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.compact, style: .continuous))
                .accessibilityIdentifier("nearby-comments-\(recommendation.id.uuidString)")
            }

            // Outside the tappable group: the editor must keep focus and keystrokes.
            if isEditing {
                RecommendationCommentEditor(recommendation: recommendation, text: $editedComment)
            }

            // One bar: only on the finding being read, so the other rows stay one block of text
            if actionsLayout == .bar, !isInDeck, isFocused, !isEditing {
                FindingActionBar(set: actionSet)
                    .padding(.top, 4)
            }

            if onInvestigate != nil {
                InvestigationPanel(
                    findingTitle: recommendation.title,
                    investigation: investigation,
                    progress: progress,
                    canResume: canResume,
                    hasSuggestion: recommendation.postableSuggestion != nil,
                    isAttached: recommendation.comment.contains("**Investigation ("),
                    showsVerdict: isVerdictExpanded,
                    showsStartButtons: false,
                    onInvestigate: onInvestigate,
                    onStop: onStopInvestigation,
                    onApplySuggestion: onApplySuggestion,
                    onAppendToComment: onAppendToComment
                )
            }

            // Idle Edit and Delete live in `rowActions`; this keeps Save, Cancel and the
            // delete confirmation, which the keyboard opens too.
            RecommendationActionRow(
                recommendation: recommendation,
                isEditing: $isEditing,
                editedComment: $editedComment,
                onUpdateComment: onUpdateComment,
                onDelete: onDelete,
                deleteRequest: $isDeleteRequested,
                showsIdleButtons: false
            )
            .padding(.top, isEditing ? 4 : 0)
        }
    }

    /// What this finding can do right now, for the layouts built from the action catalog
    private var actionSet: FindingActionSet {
        var set = FindingActionSet(hasInvestigation: investigation != nil)
        if let onInvestigate, !isInvestigating {
            // The strip and the bar leave a second run to the verdict's Again; the Agent menu says Again
            if investigation == nil || actionsLayout == .agentMenu {
                set[.investigate] = { onFocus?(); onInvestigate(false) }
            }
            if canResume {
                set[.resumeReviewer] = { onFocus?(); onInvestigate(true) }
            }
        }
        if let onAsk { set[.ask] = onAsk }
        if canEdit {
            set[.edit] = {
                onFocus?()
                editedComment = recommendation.comment
                isEditing = true
            }
        }
        if canDelete {
            set[.delete] = { onFocus?(); isDeleteRequested = true }
        }
        if canNavigate { set[.openInDiff] = { navigateToFile() } }
        return set
    }

    /// The actions on the title line, as the chosen layout draws them. Kept in the layout and
    /// faded out rather than removed, so the row keeps its height while the pointer moves.
    @ViewBuilder
    private var titleLineActions: some View {
        switch actionsLayout {
        case .classic:
            rowActions
        case .bar:
            EmptyView()
        case .strip:
            FindingActionStrip(set: isEditing ? FindingActionSet() : actionSet)
                .opacity(showsRowActions || isInDeck ? 1 : 0)
        case .agentMenu:
            FindingAgentMenuStrip(set: isEditing ? FindingActionSet() : actionSet)
                .opacity(showsRowActions || isInDeck ? 1 : 0)
        }
    }

    /// Icon actions at the end of the title line. Kept in the layout and faded out rather than
    /// removed, so the row does not change height or shift its title while the pointer moves.
    private var rowActions: some View {
        // Absent while editing: the action row below then owns Save, Cancel and Delete
        HStack(spacing: 2) {
            if !isEditing {
            if onInvestigate != nil, investigation == nil, !isInvestigating {
                Button("Investigate", systemImage: "magnifyingglass") { onInvestigate?(false) }
                    .help("Fresh agent with the saved review context and the checkout. Typically well under a dollar. Right-click for Resume reviewer.")
                    .accessibilityIdentifier("recommendation-investigate-\(recommendation.id.uuidString)")
            }
            if let onAsk {
                Button(FindingAction.ask.title, systemImage: FindingAction.ask.systemImage, action: onAsk)
                    .help("Ask the reviewing agent about this finding. Each question resumes the same session (A).")
                    .accessibilityIdentifier("recommendation-ask-\(recommendation.id.uuidString)")
            }
            if canEdit {
                Button("Edit", systemImage: "pencil") {
                    onFocus?()
                    editedComment = recommendation.comment
                    isEditing = true
                }
                .help("Edit the comment before posting")
                .accessibilityIdentifier("recommendation-edit-\(recommendation.id.uuidString)")
            }
            if canDelete {
                Button(FindingAction.delete.title, systemImage: FindingAction.delete.systemImage) {
                    onFocus?()
                    isDeleteRequested = true
                }
                .foregroundStyle(Color.appError)
                .help("Delete this finding")
                .accessibilityIdentifier("recommendation-delete-\(recommendation.id.uuidString)")
            }
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .controlSize(.small)
        .opacity(showsRowActions ? 1 : 0)
    }

    @ViewBuilder
    private var rowMenu: some View {
        if canNavigate {
            Button(FindingAction.openInDiff.title, systemImage: FindingAction.openInDiff.systemImage) {
                navigateToFile()
            }
        }
        if let onInvestigate, !isInvestigating {
            Button(investigation == nil ? "Investigate" : "Investigate Again",
                   systemImage: FindingAction.investigate.systemImage) {
                onInvestigate(false)
            }
            if canResume {
                Button(FindingAction.resumeReviewer.title, systemImage: FindingAction.resumeReviewer.systemImage) {
                    onInvestigate(true)
                }
            }
        }
        if let onAsk {
            Button("Ask About This Finding…", systemImage: FindingAction.ask.systemImage, action: onAsk)
        }
        if canEdit {
            Button("Edit", systemImage: "pencil") {
                onFocus?()
                editedComment = recommendation.comment
                isEditing = true
            }
        }
        if canDelete {
            Divider()
            Button("Delete…", systemImage: "trash", role: .destructive) {
                onFocus?()
                isDeleteRequested = true
            }
        }
    }

    /// The file without the folders the reader already sees in the diff; the full path is in the help
    private var hasLocation: Bool {
        !recommendation.locationDescription.isEmpty && recommendation.locationDescription != "General"
    }

    private var shortLocation: String {
        guard let file = recommendation.file else { return recommendation.locationDescription }
        let path = PathFormatting.shortenPath(file, depth: FeatureFlags.shared.filePathDisplayDepth)
        return recommendation.line.map { "\(path):\($0)" } ?? path
    }

    private func navigateToFile() {
        FindingFileNavigation.navigate(
            file: recommendation.file,
            line: recommendation.line,
            onFocus: onFocus,
            onNavigateToFile: onNavigateToFile
        )
    }

    private var checkboxImage: String {
        if recommendation.isApplied {
            return "checkmark.circle.fill"
        } else if recommendation.isApproved {
            return "checkmark.square.fill"
        } else {
            return "square"
        }
    }

    private var confidenceTone: AppStatusTone {
        switch recommendation.confidence {
        case .high: .success
        case .medium: .warning
        case .low: .destructive
        case .unknown: .neutral
        }
    }

    private var externalAuthors: String {
        Array(Set(externalDuplicates.map { "@\($0.comment.author)" })).sorted().joined(separator: ", ")
    }

    private func externalCommentDetails(_ comments: [ExternalCommentDuplicate]) -> some View {
        ForEach(comments) { entry in
            let state = entry.threadState == .open ? "" : " · \(entry.threadState.rawValue) on GitHub"
            let bot = entry.comment.authorKind == .bot ? " · bot" : ""
            DisclosureGroup("@\(entry.comment.author)\(bot) · line \(entry.line)\(state)") {
                VStack(alignment: .leading, spacing: 8) {
                    MarkdownText(markdown: entry.comment.body, emptyMessage: "No comment text")
                    if let url = entry.comment.url {
                        Link(destination: url) {
                            Label("View on GitHub", systemImage: "arrow.up.right.square")
                                .font(AppTypography.font(.caption))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.appAction)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
            }
            .font(AppTypography.font(.caption))
        }
    }

    private var checkboxColor: Color {
        if recommendation.isApplied {
            return Color.appSuccess
        } else if recommendation.isApproved {
            return Color.appAction
        } else {
            return .secondary
        }
    }
}

enum FindingFileNavigation {
    static func navigate(
        file: String?,
        line: Int?,
        onFocus: (() -> Void)?,
        onNavigateToFile: ((String, Int?) -> Void)?
    ) {
        guard let file, let onNavigateToFile else { return }
        onFocus?()
        onNavigateToFile(file, line)
    }
}

/// One named accessibility action on a finding, added only when the finding can do it, so a
/// posted finding never advertises an Edit that does nothing.
///
/// Written as a chain of `accessibilityAction(named:)` rather than one `accessibilityActions`
/// builder: the builder publishes the names but the actions arrive without their handlers, so
/// assistive technology and the tour could name an action that did nothing when performed.
private extension View {
    @ViewBuilder
    func findingAction(_ name: String, when condition: Bool, perform: @escaping @MainActor () -> Void) -> some View {
        if condition {
            // Performed on the next turn of the main loop. The accessibility call runs the handler
            // inside its own update, and a write to this row's own state there (opening the editor,
            // asking before a delete) is reported back as a failed action. Deferred, it applies
            // exactly as a click on the button would.
            accessibilityAction(named: name) {
                Task { @MainActor in perform() }
            }
        } else {
            self
        }
    }
}

// MARK: - Investigation Panel

/// Investigate controls, live progress, and the saved verdict under a recommendation.
/// Internal, not private: the inline comments in the diff render the same panel.
struct InvestigationPanel: View {
    var findingTitle: String
    var investigation: FindingInvestigation?
    var progress: InvestigationProgress?
    var canResume: Bool
    var hasSuggestion = false
    /// The investigation text already lives in the finding's comment
    var isAttached = false
    /// The findings list shows the verdict only once its chip is opened
    var showsVerdict = true
    /// The findings list offers Investigate from the row's actions instead
    var showsStartButtons = true
    var onInvestigate: ((Bool) -> Void)?
    var onStop: (() -> Void)?
    var onApplySuggestion: ((DiffSuggestion) -> Void)?
    var onAppendToComment: ((String) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let warning = progress?.warning ?? investigation?.contextWarning,
               !(progress?.isBundled == true && progress?.isRunning == true) {
                AppMessageBanner(message: warning)
            }
            if let progress, progress.isRunning {
                if !progress.isBundled {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text(progress.line)
                        .font(AppTypography.font(.caption2))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let usage = progress.usage {
                        Text(usage.formattedCost)
                            .font(AppTypography.font(.caption2))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Stop", systemImage: "stop.fill") { onStop?() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                }
                }
            } else if let progress, let error = progress.error {
                HStack(spacing: 6) {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(AppTypography.font(.caption2))
                        .foregroundStyle(Color.appWarning)
                        .lineLimit(2)
                    Spacer()
                    Button("Retry") { onInvestigate?(false) }
                        .controlSize(.mini)
                }
            } else if let investigation {
                if showsVerdict {
                    VerdictView(findingTitle: findingTitle, investigation: investigation, hasSuggestion: hasSuggestion, isAttached: isAttached, canResume: canResume, onInvestigate: onInvestigate, onApplySuggestion: onApplySuggestion, onAppendToComment: onAppendToComment)
                }
            } else if showsStartButtons {
                HStack(spacing: 8) {
                    Button("Investigate (cheaper)", systemImage: "magnifyingglass") { onInvestigate?(false) }
                        .controlSize(.mini)
                        .help("Fresh agent with the saved review context and the checkout. Starts from what the reviewers wrote down, so it may re-read a file or two. Typically well under a dollar.")
                    if canResume {
                        Button("Resume reviewer (more expensive)", systemImage: "arrow.uturn.backward") { onInvestigate?(true) }
                            .controlSize(.mini)
                            .help("Continues the original reviewer's session. It remembers every file it read, so it needs fewer steps, but the whole review transcript is re-sent as context first. Best for findings whose reasoning depends on what the reviewer saw.")
                    }
                }
                .padding(.top, 2)
            }
        }
    }
}

/// The investigation's verdict beside a finding's title. Opens the verdict's summary, cost and
/// Details below the finding.
struct VerdictChip: View {
    let verdict: InvestigationVerdict
    @Binding var isExpanded: Bool

    var body: some View {
        Button {
            isExpanded.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: verdict.icon)
                Text(verdict.displayName)
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(AppTypography.font(.caption2))
            }
            .font(.appFinePrint.weight(.semibold))
            .foregroundStyle(verdict.tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(verdict.tint.opacity(0.14), in: .rect(cornerRadius: AppCornerRadius.compact, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(isExpanded ? "Hide the verdict" : "Show the verdict's summary, cost and Details")
        .accessibilityLabel("Verdict: \(verdict.displayName)")
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    }
}

/// One line under the finding: verdict, cost, summary, and a Details button that opens the sheet
private struct VerdictView: View {
    let findingTitle: String
    let investigation: FindingInvestigation
    var hasSuggestion = false
    var isAttached = false
    var canResume = false
    var onInvestigate: ((Bool) -> Void)?
    var onApplySuggestion: ((DiffSuggestion) -> Void)?
    var onAppendToComment: ((String) -> Void)?

    @State private var showSheet = false

    /// The fix as a one-click suggestion, when it is a single small hunk
    private var applicableFix: DiffSuggestion? {
        investigation.fix.flatMap(DiffSuggestion.parse(unifiedDiff:))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Label(investigation.verdict.displayName, systemImage: investigation.verdict.icon)
                    .font(AppTypography.font(.caption2).bold())
                    .foregroundStyle(investigation.verdict.tint)
                if investigation.resumedSession {
                    Text("resumed")
                        .font(AppTypography.font(.caption2))
                        .foregroundStyle(.secondary)
                }
                if let sha = investigation.verifiedAtSha {
                    Text("at \(sha.prefix(7))")
                        .font(AppTypography.font(.caption2).monospaced())
                        .foregroundStyle(.secondary)
                        .help("Verified at commit \(sha.prefix(7)) by an earlier review. "
                            + "The new commits do not touch this finding's lines, so it was not checked again.")
                }
                if let usage = investigation.usage {
                    Text(usage.formattedCost)
                        .font(AppTypography.font(.caption2))
                        .foregroundStyle(.secondary)
                }
                if hasSuggestion {
                    Label("suggestion attached", systemImage: "wand.and.stars")
                        .font(AppTypography.font(.caption2))
                        .foregroundStyle(.teal)
                }
                if isAttached {
                    Label("in comment", systemImage: "text.append")
                        .font(AppTypography.font(.caption2))
                        .foregroundStyle(.secondary)
                        .help("The verdict, summary and evidence are part of the comment above and will post with it")
                }
                Spacer(minLength: 8)
                Button("Details") { showSheet = true }
                    .controlSize(.mini)
                Button("Again") { onInvestigate?(false) }
                    .controlSize(.mini)
                    .help("Check only this finding again with a fresh agent, even if the previous verdict came from a bundle")
            }
            .lineLimit(1)
            // Once attached, the comment above already says it
            if !isAttached {
                Text(investigation.summary)
                    .font(AppTypography.font(.caption))
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
        }
        .padding(6)
        .background(investigation.verdict.tint.opacity(0.08))
        .clipShape(.rect(cornerRadius: AppCornerRadius.card, style: .continuous))
        .sheet(isPresented: $showSheet) {
            InvestigationDetailSheet(
                findingTitle: findingTitle,
                investigation: investigation,
                applicableFix: applicableFix,
                hasSuggestion: hasSuggestion,
                canResume: canResume,
                onInvestigate: onInvestigate,
                onApplySuggestion: onApplySuggestion,
                onAppendToComment: onAppendToComment
            )
        }
    }
}

/// Full investigation: summary, evidence, proposed fix, cost. Reopens from Details at any time.
private struct InvestigationDetailSheet: View {
    let findingTitle: String
    let investigation: FindingInvestigation
    var applicableFix: DiffSuggestion?
    var hasSuggestion: Bool
    var canResume = false
    var onInvestigate: ((Bool) -> Void)?
    var onApplySuggestion: ((DiffSuggestion) -> Void)?
    var onAppendToComment: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var copiedLabel: String?

    private func copy(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedLabel = label
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Investigation")
                        .font(AppTypography.font(.title2).bold())
                    Text(findingTitle)
                        .font(AppTypography.font(.callout))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
                Menu {
                    Button("Copy summary") { copy(investigation.summary, label: "summary") }
                    Button("Copy evidence") { copy(investigation.evidence, label: "evidence") }
                        .disabled(investigation.evidence.isEmpty)
                    Button("Copy proposed fix (diff)") { copy(investigation.fix ?? "", label: "fix") }
                        .disabled(investigation.fix == nil)
                    Divider()
                    Button("Copy everything as Markdown") { copy(investigation.markdown, label: "everything") }
                } label: {
                    Label(copiedLabel.map { "Copied \($0)" } ?? "Copy", systemImage: copiedLabel == nil ? "doc.on.doc" : "checkmark")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding()

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        Label(investigation.verdict.displayName, systemImage: investigation.verdict.icon)
                            .font(AppTypography.font(.headline))
                            .foregroundStyle(investigation.verdict.tint)
                        if investigation.resumedSession {
                            Text("original reviewer resumed")
                                .font(AppTypography.font(.caption))
                                .foregroundStyle(.secondary)
                        }
                        if let sha = investigation.verifiedAtSha {
                            Text("verified at \(sha.prefix(7)) by an earlier review")
                                .font(AppTypography.font(.caption))
                                .foregroundStyle(.secondary)
                        }
                        if let usage = investigation.usage {
                            Text(usage.summary)
                                .font(AppTypography.font(.caption))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text.age(since: investigation.createdAt)
                            .font(AppTypography.font(.caption))
                            .foregroundStyle(.secondary)
                    }

                    Text(investigation.summary)
                        .textSelection(.enabled)

                    if !investigation.evidence.isEmpty {
                        SectionTitle("Evidence")
                        Text(investigation.evidence)
                            .font(AppTypography.font(.callout))
                            .textSelection(.enabled)
                    }

                    if let fix = investigation.fix {
                        SectionTitle("Proposed fix")
                        ScrollView(.horizontal) {
                            Text(fix)
                                .font(AppTypography.font(.callout).monospaced())
                                .textSelection(.enabled)
                                .padding(8)
                        }
                        .background(Color.appEditorBackground)
                        .clipShape(.rect(cornerRadius: AppCornerRadius.card, style: .continuous))
                        if applicableFix == nil {
                            Text("This fix spans more than one hunk or ten lines, so it cannot post as a one-click suggestion. Post it as a comment or copy the diff.")
                                .font(AppTypography.font(.caption))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding()
            }

            Divider()

            // Actions: attach to the finding (so it posts to GitHub), or run again
            HStack {
                if let onAppendToComment {
                    Button("Add to comment", systemImage: "text.append") {
                        // The fix goes in as text only when it is not already a suggestion block
                        onAppendToComment(investigation.commentAddendum(includeFix: !hasSuggestion && applicableFix == nil))
                        dismiss()
                    }
                    .help("Append the verdict, summary and evidence to the finding's comment so they post to GitHub with it")
                }
                if let fix = applicableFix, let onApplySuggestion {
                    Button(hasSuggestion ? "Replace suggestion with this fix" : "Use as suggestion", systemImage: "wand.and.stars") {
                        onApplySuggestion(fix)
                        dismiss()
                    }
                    .help("Post this fix with the comment as a one-click GitHub suggestion: \(fix.path) lines \(fix.startLine)–\(fix.startLine + fix.lineCount - 1)")
                }
                Spacer()
                Button("Investigate again (cheaper)") {
                    onInvestigate?(false)
                    dismiss()
                }
                .help("Fresh agent with the saved context")
                if canResume {
                    Button("Resume reviewer (more expensive)") {
                        onInvestigate?(true)
                        dismiss()
                    }
                    .help("Continue the original reviewer's session, with everything it read still in memory")
                }
            }
            .padding()
        }
        .frame(minWidth: 640, idealWidth: 820, minHeight: 420, idealHeight: 640)
    }
}

/// Small caps-style section label inside the sheet
private struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(AppTypography.font(.caption).bold())
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
    }
}

extension InvestigationVerdict {
    var icon: String {
        switch self {
        case .confirmed: "checkmark.seal.fill"
        case .refuted: "xmark.seal"
        case .needsHuman: "person.fill.questionmark"
        }
    }

    @MainActor
    var tint: Color {
        switch self {
        case .confirmed: Color.appError
        case .refuted: .secondary
        case .needsHuman: Color.appWarning
        }
    }
}

/// The list's way into the triage deck, the counterpart of the deck's Show List
private struct ShowDeckButton: View {
    let action: () -> Void

    var body: some View {
        Button("Triage", systemImage: "rectangle.stack", action: action)
            .controlSize(.small)
            .fixedSize()
            .help("Decide findings one at a time from the keyboard. Settings → Layout sets the default.")
            .accessibilityIdentifier("findings-show-deck")
    }
}

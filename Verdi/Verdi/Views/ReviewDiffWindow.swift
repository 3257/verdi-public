import SwiftUI

/// The diff of one reviewed PR, in its own window so the code has the whole screen.
///
/// One window per review: opening the diff again brings the same window forward. It shares the
/// review's `ReviewWorkspace` with the review screen, so selections and posted marks agree.
struct ReviewDiffWindowScene: Scene {
    var colorScheme: ColorScheme?

    var body: some Scene {
        WindowGroup("Diff", id: ReviewDiffWindow.windowID, for: UUID.self) { $reviewId in
            if let reviewId {
                ReviewDiffWindow(reviewId: reviewId)
                    .font(AppTypography.font(.body))
                    .modifier(AppPaletteSurface())
                    .tint(AppAppearanceSettings.shared.palette.primary)
                    .preferredColorScheme(colorScheme)
            }
        }
        .defaultSize(width: 1280, height: 860)
    }
}

enum DiffInspectorTab: String, CaseIterable, Identifiable {
    case findings = "Findings"
    case discussion = "Discussion"

    var id: String { rawValue }
}

/// The diff window's buttons, drawn by `PRDiffView` at the end of its toolbar
struct DiffWindowControls {
    var showsFileList: Bool
    var showsInspector: Bool
    var toggleFileList: () -> Void
    var toggleInspector: () -> Void
    var showVerificationHistory: () -> Void
}

struct ReviewDiffWindow: View {
    static let windowID = "review-diff"

    let reviewId: UUID
    var store = ReviewedPRStore.shared

    @State private var lastProcessedIntent: UUID?
    @State private var showsInspector = true
    @State private var inspectorTab: DiffInspectorTab = .findings
    @State private var showsVerificationHistory = false
    /// Off by default so the code gets the width; the file picker in the diff toolbar still jumps
    @AppStorage("review.diff.showsFileList") private var showsFileList = false

    var body: some View {
        if let review = store.review(withId: reviewId) {
            content(review, workspace: ReviewWorkspaceRegistry.shared.workspace(for: reviewId))
        } else {
            ContentUnavailableView(
                "Review Not Found",
                systemImage: "doc.questionmark",
                description: Text("This review is no longer saved.")
            )
        }
    }

    private func content(_ review: ReviewedPR, workspace: ReviewWorkspace) -> some View {
        PRDiffView(
            prNumber: review.prNumber,
            repoPath: review.repoPath,
            recommendations: Binding(
                get: { workspace.findingState.recommendations },
                set: { workspace.findingState.recommendations = $0 }
            ),
            initialFile: workspace.diffTarget?.file,
            targetLine: workspace.diffTarget?.line,
            navigationIntent: workspace.diffTarget?.id,
            lastProcessedIntent: $lastProcessedIntent,
            store: store,
            reviewId: review.id,
            commitSha: review.commitSha,
            review: review,
            conversation: workspace.conversation(for: review),
            conversationIsReviewSnapshot: review.conversation != nil,
            reviewContent: workspace.reviewContent,
            preloadedResolvedFindings: workspace.resolvedFindings,
            preloadedInvestigations: workspace.investigations,
            preloadedContextPack: workspace.contextPack,
            preloadedSeverityScheme: workspace.severityScheme,
            liveConversation: workspace.liveConversation,
            showsFileSidebar: showsFileList,
            showsFindingsMenu: false,
            windowControls: DiffWindowControls(
                showsFileList: showsFileList,
                showsInspector: showsInspector,
                toggleFileList: { showsFileList.toggle() },
                toggleInspector: { showsInspector.toggle() },
                showVerificationHistory: { showsVerificationHistory = true }
            ),
            preloadedDiff: workspace.diff,
            onDiffLoaded: workspace.rememberDiff
        )
        .inspector(isPresented: $showsInspector) {
            DiffInspector(review: review, workspace: workspace, store: store, tab: $inspectorTab)
                .inspectorColumnWidth(min: 280, ideal: 340, max: 520)
        }
        .sheet(isPresented: $showsVerificationHistory) {
            VerificationHistorySheet(review: review, store: store)
        }
        .navigationTitle("#\(review.prNumber) \(review.prTitle)")
        .navigationSubtitle(review.repoPath)
        .task(id: reviewId) {
            if !workspace.isLoaded { await workspace.load(review, store: store) }
            await workspace.loadLegacyConversation(for: review)
            await workspace.loadLiveConversation(for: review)
        }
        .onAppear { ReviewWorkspaceRegistry.shared.pin(reviewId) }
        .onDisappear { ReviewWorkspaceRegistry.shared.unpin(reviewId) }
        .accessibilityIdentifier("review-diff-window")
    }
}

/// The diff window's inspector: the review's findings, and the GitHub discussion
struct DiffInspector: View {
    let review: ReviewedPR
    let workspace: ReviewWorkspace
    let store: ReviewedPRStore
    @Binding var tab: DiffInspectorTab

    var body: some View {
        VStack(spacing: 0) {
            Picker("Inspector", selection: $tab) {
                ForEach(DiffInspectorTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(10)
            .accessibilityIdentifier("diff-inspector-tabs")

            Divider()

            switch tab {
            case .findings:
                DiffFindingsInspector(
                    findings: workspace.findingState.recommendations,
                    investigations: workspace.investigations,
                    onSelect: navigate
                )
            case .discussion:
                ReviewConversationView(
                    snapshot: review.conversation,
                    repoPath: review.repoPath,
                    prNumber: review.prNumber,
                    review: review,
                    store: store,
                    savedInvestigations: workspace.investigations,
                    canResumeInvestigations: canResume,
                    onNavigateToFile: navigate,
                    initialLiveSnapshot: workspace.liveConversation,
                    onLiveSnapshot: workspace.updateLiveConversation
                )
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func navigate(file: String, line: Int?) {
        workspace.diffTarget = DiffNavigationTarget(file: file, line: line)
    }

    private var canResume: Bool {
        let provider = PRReviewProviderManager.shared.provider(forRepoPath: review.repoPath)
        return workspace.contextPack?.canResumeReviewer(with: provider.type) == true
    }
}

/// Every finding of the review, open ones first; a click scrolls the diff to it
private struct DiffFindingsInspector: View {
    let findings: [PRRecommendation]
    let investigations: [UUID: FindingInvestigation]
    let onSelect: (String, Int?) -> Void

    @State private var center = InvestigationCenter.shared

    private var ordered: [PRRecommendation] {
        findings.sorted {
            if $0.isApplied != $1.isApplied { return !$0.isApplied }
            return $0.severity.sortOrder < $1.severity.sortOrder
        }
    }

    var body: some View {
        if findings.isEmpty {
            ContentUnavailableView("No Findings", systemImage: "checkmark.circle",
                                   description: Text("This review has no findings."))
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(ordered) { finding in
                        row(finding)
                    }
                }
                .padding(6)
            }
            .accessibilityIdentifier("diff-findings-inspector")
        }
    }

    private func row(_ finding: PRRecommendation) -> some View {
        let verdict = FindingInvestigation.current(for: finding.id, live: center.results,
                                                   saved: investigations)?.verdict
        return Button {
            if let file = finding.file { onSelect(file, finding.line) }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: finding.isApplied ? "checkmark.circle.fill" : finding.severity.icon)
                    .foregroundStyle(finding.isApplied ? Color.appSuccess : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(finding.title)
                        .font(AppTypography.font(.callout))
                        .foregroundStyle(finding.isApplied ? .secondary : .primary)
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        if let file = finding.file {
                            let path = PathFormatting.shortenPath(file, depth: FeatureFlags.shared.filePathDisplayDepth)
                            Text(path + (finding.line.map { ":\($0)" } ?? ""))
                                .font(.appCodeMetadata)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if let verdict {
                            Text(verdict.displayName)
                                .font(.appFinePrint.weight(.semibold))
                                .foregroundStyle(verdict.tint)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(finding.file == nil)
        .help(finding.locationDescription)
    }
}

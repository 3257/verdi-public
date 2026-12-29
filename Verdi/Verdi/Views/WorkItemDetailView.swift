import SwiftUI
import SessionReplayKit

struct WorkItemDetailView: View {
    /// The pull request shown. Stepping through a list is the detail column's job, not this
    /// view's, so every kind of detail steps the same way.
    let item: WorkItem
    var reviewedPRStore: ReviewedPRStore?
    var onReviewStarted: (() -> Void)?
    /// True only when the view is presented as a sheet. Embedded in the detail column it carries
    /// no close button and no minimum size, or it would force the column wider than the window.
    var isSheet: Bool = false
    /// Set when the window can open a review on the right; without it the review opens as a sheet
    var onOpenReview: ((ReviewedPR) -> Void)?

    @State private var detail: WorkItemDetail?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var isReviewRunning = false
    @State private var showReviewSheet = false
    @Environment(\.dismiss) private var dismiss

    private var credentialStore: CredentialStoreProtocol { CredentialStoreProvider.shared }

    init(item: WorkItem, reviewedPRStore: ReviewedPRStore? = nil,
         isSheet: Bool = false, onOpenReview: ((ReviewedPR) -> Void)? = nil, onReviewStarted: (() -> Void)? = nil) {
        self.item = item
        self.reviewedPRStore = reviewedPRStore
        self.isSheet = isSheet
        self.onOpenReview = onOpenReview
        self.onReviewStarted = onReviewStarted
    }

    /// Check if the current PR has been reviewed
    private var reviewedPR: ReviewedPR? {
        guard item.source == .github, let repoPath = item.repoPath else { return nil }
        let prNumber = item.id.replacingOccurrences(of: "#", with: "")
        return reviewedPRStore?.isReviewed(prNumber: prNumber, repoPath: repoPath)
    }

    /// The screen to track based on item source
    private var detailScreen: AppScreen {
        let prNumber = Int(item.id.replacingOccurrences(of: "#", with: "")) ?? 0
        return AppScreen.github(.detail(prNumber: prNumber, repo: item.repoPath ?? ""))
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            headerView

            Divider()

            // Content
            if isLoading {
                ProgressView("Loading details...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = errorMessage {
                ContentUnavailableView(
                    "Error Loading Details",
                    systemImage: "exclamationmark.triangle",
                    description: Text(error)
                )
            } else if let detail = detail {
                detailContentView(detail)
            }
        }
        .frame(minWidth: isSheet ? 700 : nil, minHeight: isSheet ? 500 : nil)
        .task(id: item.selectionIdentity) {
            await loadDetail()
        }
        .sheet(isPresented: $showReviewSheet) {
            if let review = reviewedPR, let store = reviewedPRStore {
                PRReviewView(review: review, store: store, isSheet: true)
                    .frame(minWidth: 600, minHeight: 400)
            }
        }
        .trackScreen(detailScreen)
    }

    private var headerView: some View {
        VStack(spacing: 12) {
            // Top row: Navigation, title info, and close button
            HStack(alignment: .top, spacing: 16) {
                // Item info
                VStack(alignment: .leading, spacing: 6) {
                    FlowLayout(spacing: 6) {
                        PRNumberLabel(item.id)
                        if let status = item.status {
                            StatusBadge(status: status)
                        }
                        if let repoPath = item.repoPath {
                            RepositoryBadge(repoPath: repoPath)
                        }
                    }

                    Text(item.title)
                        .font(AppTypography.font(.title3))
                        .fontWeight(.medium)
                        .lineLimit(2)

                    HStack {
                        Image(systemName: "person.circle")
                        Text(item.author)
                        Text("•")
                        Text(item.createdAt, style: .date)
                    }
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                }

                Spacer()

                if isSheet {
                    ExpandableIconButton("Cancel", systemImage: "xmark") {
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                }
            }

            // Bottom row: Action buttons
            HStack(spacing: 12) {
                // Review button for PRs
                if item.source == .github, item.repoPath != nil {
                    if reviewedPR != nil {
                        ExpandableReviewedButton("Reviewed", systemImage: "checkmark.seal.fill") {
                            // In the detail column the review replaces this view; as a sheet it
                            // has nowhere else to go, so it opens over it.
                            if let onOpenReview, let review = reviewedPR {
                                onOpenReview(review)
                            } else {
                                showReviewSheet = true
                            }
                        }
                        .help("View existing review")
                    } else if isReviewRunning {
                        // Show progress indicator when review is running
                        HStack(spacing: 6) {
                            ProgressView()
                                .scaleEffect(0.7)
                                .frame(width: 16, height: 16)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.secondary.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous))
                    } else {
                        ReviewActionButton(title: "Review", systemImage: ReviewActionSymbols.fullReview,
                                           repoPath: item.repoPath, isPrimary: true) { request in
                            startReview(request)
                        }
                    }
                }

                Spacer()

                // Branch info
                if let branch = item.branch {
                    Text(branch)
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                ExpandableIconButton("Open", systemImage: "safari") {
                    NSWorkspace.shared.open(item.url)
                }
            }
        }
        .padding()
    }

    private func detailContentView(_ detail: WorkItemDetail) -> some View {
        VStack(spacing: 0) {
            // Description section (if available)
            if let description = detail.item.description, !description.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Description")
                        .font(AppTypography.font(.headline))

                    ScrollView {
                        MarkdownText(markdown: description)
                    }
                    .frame(maxHeight: 180)
                }
                .padding()
                .background(Color.secondary.opacity(0.05))

                Divider()
            }

            // History and Comments side by side
            HSplitView {
                // History section
                VStack(alignment: .leading, spacing: 8) {
                    Text("History")
                        .font(AppTypography.font(.headline))
                        .padding(.horizontal)
                        .padding(.top, 8)

                    if detail.history.isEmpty {
                        Text("No history available")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List(detail.history) { entry in
                            HistoryEntryRow(entry: entry)
                        }
                        .listStyle(.plain)
                    }
                }
                // Both fit a 400-point detail column; at 280 each they needed 561 and widened the window
                .frame(minWidth: 180)

                // Comments section
                VStack(alignment: .leading, spacing: 8) {
                    Text("Comments (\(detail.comments.count))")
                        .font(AppTypography.font(.headline))
                        .padding(.horizontal)
                        .padding(.top, 8)

                    if detail.comments.isEmpty {
                        Text("No comments")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 12) {
                                ForEach(detail.comments) { comment in
                                    CommentRow(comment: comment)
                                }
                            }
                            .padding()
                        }
                    }
                }
                .frame(minWidth: 180)
            }
        }
    }

    private func loadDetail() async {
        isLoading = true
        errorMessage = nil

        do {
            // Check serviceType first for git hosting services
            if let serviceType = item.serviceType {
                switch serviceType {
                case .github:
                    let repoPath = item.repoPath ?? "owner/repo"
                    let service = GitHubServiceFactory.make(credentialStore: credentialStore, repoPath: repoPath)
                    detail = try await service.fetchDetail(for: item)
                }
            } else {
                // Fallback to GitHub for backwards compatibility
                let repoPath = item.repoPath ?? "owner/repo"
                let service = GitHubServiceFactory.make(credentialStore: credentialStore, repoPath: repoPath)
                detail = try await service.fetchDetail(for: item)
            }
        } catch {
            errorMessage = error.localizedDescription
        }

        isLoading = false
    }

    private func startReview(_ request: ReviewRequest = .default) {
        guard let repoPath = item.repoPath, let store = reviewedPRStore else { return }
        let prNumber = item.id.replacingOccurrences(of: "#", with: "")

        isReviewRunning = true
        onReviewStarted?()

        HeadlessPRReview.reviewPR(
            prURL: item.url,
            prNumber: prNumber,
            prTitle: item.title,
            author: item.author,
            repoPath: repoPath,
            store: store,
            effortOverride: request.effort,
            presetId: request.presetId
        ) { result in
            isReviewRunning = false
        }
    }
}

struct HistoryEntryRow: View {
    let entry: HistoryEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                AppStatusBadge(label: entry.field, tone: fieldTone)
                Spacer(minLength: 8)
                Text.age(since: entry.date)
                    .font(.appFinePrint)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }

            if let from = entry.fromValue, let to = entry.toValue {
                HStack(spacing: 4) {
                    Text(from)
                        .strikethrough()
                        .foregroundStyle(.secondary)
                    Image(systemName: "arrow.right")
                        .font(AppTypography.font(.caption2))
                    Text(to)
                        .fontWeight(.medium)
                }
                .font(AppTypography.font(.caption))
            } else if let to = entry.toValue {
                Text(to)
                    .font(AppTypography.font(.caption))
                    .lineLimit(2)
            }

            Text("by \(entry.author)")
                .font(AppTypography.font(.caption2))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private var fieldTone: AppStatusTone {
        switch entry.field.lowercased() {
        case "status": .action
        case "review": .progress
        case "commit": .success
        default: .neutral
        }
    }
}

struct CommentRow: View {
    let comment: Comment

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "person.circle.fill")
                    .foregroundStyle(.secondary)
                Text(comment.author)
                    .font(AppTypography.font(.callout).weight(.semibold))
                    .lineLimit(1)
                if let state = comment.reviewState, !state.isEmpty {
                    AppStatusBadge(label: Self.stateLabel(state), tone: Self.stateTone(state))
                }
                Spacer(minLength: 8)
                Text.age(since: comment.date)
                    .font(.appFinePrint)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }

            MarkdownText(markdown: comment.body, emptyMessage: "No text, only a verdict.")
        }
        .padding()
        .background(Color.secondary.opacity(0.05))
        .clipShape(.rect(cornerRadius: AppCornerRadius.card, style: .continuous))
    }

    /// GitHub writes these in upper snake case; the badge says them the way a person would
    static func stateLabel(_ state: String) -> String {
        switch state.uppercased() {
        case "APPROVED": "Approved"
        case "CHANGES_REQUESTED": "Changes requested"
        case "COMMENTED": "Commented"
        case "DISMISSED": "Dismissed"
        case "PENDING": "Pending"
        default: state.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    static func stateTone(_ state: String) -> AppStatusTone {
        switch state.uppercased() {
        case "APPROVED": .success
        case "CHANGES_REQUESTED": .warning
        case "DISMISSED": .neutral
        default: .action
        }
    }
}

// MARK: - Previews

#Preview("Detail View") {
    WorkItemDetailView(
        item: WorkItem(
            id: "#1234",
            title: "[PROJ-456] Add authentication flow for OAuth2",
            source: .github,
            author: "johndoe",
            createdAt: Date().addingTimeInterval(-86400 * 3),
            url: URL(string: "https://github.com/org/repo/pull/1234")!,
            status: "MERGED",
            description: "Implements the OAuth2 authentication flow, token refresh and secure storage.",
            repoPath: "org/repo"
        )
    )
}

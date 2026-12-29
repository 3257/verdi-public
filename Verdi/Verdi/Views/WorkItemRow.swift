import SwiftUI
import AppKit
import SessionReplayKit

// MARK: - Row Review Lookup

/// What each PR row shows about reviews, gathered once per list render. Every row used to search
/// all saved reviews, read the running reviews and decode the GitHub identity from UserDefaults
/// on its own, on every render.
struct WorkItemReviewLookup {
    struct RowStatus {
        var reviewedPR: ReviewedPR?
        var activity: ReviewedPRStore.ReviewActivity?
        var needsMe = false

        var isReviewInProgress: Bool { activity.map { !$0.isComplete } ?? false }
    }

    private var statuses: [String: RowStatus] = [:]

    /// `identity` is asked once per repository, not once per row. `reviewActivity` changes only
    /// when a review starts or ends, so a running review's log lines do not redraw the list.
    init(
        items: [WorkItem],
        reviewedPRs: [ReviewedPR],
        reviewActivity: [String: ReviewedPRStore.ReviewActivity],
        identity: (String?) -> GitHubIdentity?
    ) {
        var latestReviews: [String: ReviewedPR] = [:]
        // Reviews are sorted newest first, so the first one per PR is the latest
        for review in reviewedPRs where latestReviews["\(review.prNumber)-\(review.repoPath)"] == nil {
            latestReviews["\(review.prNumber)-\(review.repoPath)"] = review
        }
        var identities: [String: GitHubIdentity?] = [:]
        for item in items {
            let repoKey = item.repoPath ?? ""
            if identities[repoKey] == nil { identities[repoKey] = .some(identity(item.repoPath)) }
            var status = RowStatus()
            if let resolved = identities[repoKey] ?? nil { status.needsMe = item.needsReview(from: resolved) }
            if item.source == .github, let repoPath = item.repoPath {
                // The same key ReviewedPRStore uses for reviews in progress
                let key = "\(item.id.replacingOccurrences(of: "#", with: ""))-\(repoPath)"
                status.reviewedPR = latestReviews[key]
                status.activity = reviewActivity[key]
            }
            statuses[item.selectionIdentity] = status
        }
    }

    func status(for item: WorkItem) -> RowStatus {
        statuses[item.selectionIdentity] ?? RowStatus()
    }
}

// MARK: - Work Item Row

struct WorkItemRow: View {
    let item: WorkItem
    var status = WorkItemReviewLookup.RowStatus()
    var reviewedPRStore: ReviewedPRStore?
    var onReviewedPRTapped: ((ReviewedPR) -> Void)?
    @State private var showProgressSheet = false

    private var reviewedPR: ReviewedPR? { status.reviewedPR }
    private var isReviewInProgress: Bool { status.isReviewInProgress }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top) {
                // Badges wrap onto a second line instead of squeezing their text
                FlowLayout(spacing: 6) {
                PRNumberLabel(item.id)
                if let repoPath = item.repoPath {
                    RepositoryBadge(repoPath: repoPath)
                }
                if let status = item.status {
                    StatusBadge(status: status)
                }
                if item.isDraft {
                    DraftBadge()
                }
                if !item.overlaps.isEmpty {
                    OverlapBadge(overlaps: item.overlaps)
                }
                if status.needsMe {
                    NeedsMeBadge()
                }
                if isReviewInProgress {
                    Button {
                        showProgressSheet = true
                    } label: {
                        ReviewingBadge()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Reviewing, show progress")
                    .help("Click to see the review's progress")
                } else if let review = reviewedPR {
                    ReviewedBadge {
                        onReviewedPRTapped?(review)
                    }
                }
                }
                // Without the priority the stack offered the badges a third of the row, so
                // they wrapped onto a second line beside free space.
                .layoutPriority(1)
                Spacer(minLength: 8)
                Text(item.createdAt, style: .date)
                    .font(.appFinePrint)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            Text(item.title)
                .font(.appRowTitle)
                .lineLimit(2)
            Text(item.author)
                .font(.appMetadata)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .sheet(isPresented: $showProgressSheet) {
            if let reviewedPRStore, let repoPath = item.repoPath {
                ReviewProgressDetail(prNumber: item.id.replacingOccurrences(of: "#", with: ""),
                                     repoPath: repoPath, store: reviewedPRStore, isSheet: true)
            }
        }
    }
}

// MARK: - Reviewing Badge (In Progress)

struct ReviewingBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            ProgressView()
                .scaleEffect(0.6)
                .frame(width: 12, height: 12)
            Text("Reviewing")
                .font(.appFinePrint)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Color.appWarningFill)
        .foregroundStyle(Color.appProgress)
        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.compact, style: .continuous))
    }
}

// MARK: - Reviewed Badge

struct ReviewedBadge: View {
    var onTap: (() -> Void)?
    @State private var isHovered = false

    var body: some View {
        Button {
            onTap?()
        } label: {
            // The metrics of AppStatusBadge, so the badges of one row share a height
            Label("Reviewed", systemImage: "checkmark.seal.fill")
                .font(.appFinePrint.weight(.medium))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(isHovered ? Color.appSuccess.opacity(0.26) : Color.appSuccessFill)
                .foregroundStyle(Color.appSuccess)
                .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.compact, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovered = hovering
            }
        }
        .accessibilityLabel("Reviewed, open review")
        .help("Click to view review")
    }
}

// MARK: - Status Badge

struct StatusBadge: View {
    let status: String

    var body: some View {
        AppStatusBadge(label: style.label, systemImage: style.icon, tone: style.tone)
    }

    private var style: (label: String, icon: String, tone: AppStatusTone) {
        switch status.lowercased() {
        case "merged":
            return ("Merged", "checkmark.circle", .success)
        case "open":
            return ("Open", "circle.fill", .success)
        case "closed":
            return ("Closed", "xmark.circle", .destructive)
        case "done":
            return ("Done", "checkmark.circle", .success)
        case "in progress":
            return ("In progress", "arrow.triangle.2.circlepath", .progress)
        case "to do":
            return ("To do", "circle", .neutral)
        case "on hold":
            return ("On hold", "pause.circle", .warning)
        default:
            return (status.capitalized, "circle.dashed", .neutral)
        }
    }
}

// MARK: - Overlap Badge

/// "overlaps #123" with the shared files in a tooltip
struct OverlapBadge: View {
    let overlaps: [PROverlap]

    var body: some View {
        Label(overlaps.count == 1 ? "overlaps \(overlaps[0].prId)" : "overlaps \(overlaps.count) PRs", systemImage: "arrow.triangle.merge")
            .font(.appFinePrint.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color.appWarning.opacity(0.15))
            .foregroundStyle(Color.appWarning)
            .clipShape(.rect(cornerRadius: AppCornerRadius.compact, style: .continuous))
            .help(overlaps.map { "\($0.prId) \($0.title)\n  " + $0.files.joined(separator: "\n  ") }.joined(separator: "\n\n"))
    }
}

// MARK: - Needs Me Badge

/// Review requested from the signed-in person or one of their teams
struct NeedsMeBadge: View {
    var body: some View {
        AppStatusBadge(label: "Needs you", systemImage: "person.badge.clock", tone: .action)
            .help("Your review was requested, directly or through one of your teams, or you are assigned")
    }
}

// MARK: - Draft Badge

/// The PR is still a draft: not reviewed automatically and not counted as needing you
struct DraftBadge: View {
    var body: some View {
        AppStatusBadge(label: "Draft", systemImage: "pencil.and.outline", tone: .neutral)
            .help("Draft pull request. The watcher and the Needs me filter leave drafts out until they are marked ready for review.")
    }
}

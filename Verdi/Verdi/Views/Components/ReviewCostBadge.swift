import SwiftUI

/// The review's cost in its header: the review alone, or, once findings were checked or
/// discussed, the total, with the review, the checks and the chats itemized in the popover.
/// Its own view, so a check or chat in progress redraws the badge rather than the review screen.
struct ReviewCostBadge: View {
    let review: ReviewedPR
    let store: ReviewedPRStore
    let workspace: ReviewWorkspace
    var onShowEffort: (() -> Void)?

    @State private var runs: [VerificationRunRecord] = []
    @State private var isShowingDetails = false
    private let investigationCenter = InvestigationCenter.shared
    private let chatCenter = FindingChatCenter.shared

    private var breakdown: ReviewCostBreakdown {
        let ids = workspace.findingState.recommendations.map(\.id)
        let investigations = ids.compactMap { investigationCenter.results[$0] ?? workspace.investigations[$0] }
        return .make(review: review.usage, verificationRuns: runs, investigations: investigations,
                     chats: chatCenter.chats(for: ids))
    }

    /// Changes when a check finishes, so the saved runs are read again
    private var checksRevision: Date? { investigationCenter.results.values.map(\.createdAt).max() }

    var body: some View {
        let breakdown = breakdown
        Group {
            if let total = breakdown.total {
                HStack(spacing: 4) {
                    Text("·").foregroundStyle(.tertiary)
                    Button {
                        isShowingDetails = true
                    } label: {
                        AppStatusBadge(label: Self.badgeLabel(breakdown, total: total),
                                       systemImage: "chevron.down", tone: .success, monospaced: true)
                    }
                    .buttonStyle(.plain)
                    .help(breakdown.hasFollowUpCost
                          ? "The review, finding checks and finding chats together"
                          : "Tokens, models and review effort")
                    .accessibilityLabel(Self.accessibilityLabel(breakdown))
                    .accessibilityIdentifier("review-cost")
                    .popover(isPresented: $isShowingDetails, arrowEdge: .bottom) {
                        details(breakdown)
                    }
                }
            }
        }
        .task(id: CostKey(review: review.id, checks: checksRevision)) {
            let store = store, review = review
            runs = await Task.detached { store.verificationRuns(for: review) }.value
            await chatCenter.load(for: review, store: store)
        }
    }

    private struct CostKey: Equatable {
        let review: UUID
        let checks: Date?
    }

    static func badgeLabel(_ breakdown: ReviewCostBreakdown, total: ReviewUsage) -> String {
        breakdown.hasFollowUpCost ? "\(total.formattedCost) total" : total.formattedCost
    }

    static func accessibilityLabel(_ breakdown: ReviewCostBreakdown) -> String {
        guard breakdown.hasFollowUpCost, let total = breakdown.total else {
            return "Review cost \(breakdown.review?.formattedCost ?? "unavailable")"
        }
        var parts = ["Total cost \(total.formattedCost)"]
        if let review = breakdown.review { parts.append("review \(review.formattedCost)") }
        if let checks = breakdown.checks { parts.append("finding checks \(checks.formattedCost)") }
        if let chats = breakdown.chats { parts.append("finding chats \(chats.formattedCost)") }
        return parts.joined(separator: ", ")
    }

    private func details(_ breakdown: ReviewCostBreakdown) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                row("Review", breakdown.review, detail: nil)
                row("Finding checks", breakdown.checks,
                    detail: breakdown.checkRuns == 0 ? "none yet"
                        : "\(breakdown.checkRuns) run\(breakdown.checkRuns == 1 ? "" : "s")")
                row("Finding chats", breakdown.chats,
                    detail: breakdown.chatAnswers == 0 ? "none yet"
                        : "\(breakdown.chatAnswers) answer\(breakdown.chatAnswers == 1 ? "" : "s")")
                Divider().gridCellUnsizedAxes(.horizontal)
                GridRow {
                    Text("Total").bold()
                    Text(breakdown.total?.formattedCost ?? "—").bold().monospacedDigit()
                        .gridColumnAlignment(.trailing)
                    Text("")
                }
            }
            .font(AppTypography.font(.callout))
            .accessibilityIdentifier("review-cost-breakdown")

            if let usage = review.usage {
                Divider()
                Text("Review: \(usage.shortSummary)")
                    .font(AppTypography.font(.caption).monospaced())
                Text(usage.summary)
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                if !usage.models.isEmpty {
                    Text("Models: \(usage.models.joined(separator: ", "))")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                }
            }
            if review.effort != nil, let onShowEffort {
                Button("Review effort", systemImage: "chart.bar.doc.horizontal") {
                    isShowingDetails = false
                    onShowEffort()
                }
                .help("See the saved review duration, agent work, tool activity and progress log")
                .accessibilityIdentifier("review-effort")
            }
        }
        .padding(14)
        .frame(width: 320, alignment: .leading)
    }

    private func row(_ title: String, _ usage: ReviewUsage?, detail: String?) -> some View {
        GridRow {
            Text(title)
            Text(usage?.formattedCost ?? "—").monospacedDigit()
                .gridColumnAlignment(.trailing)
            Text(detail ?? "").foregroundStyle(.secondary)
        }
    }
}

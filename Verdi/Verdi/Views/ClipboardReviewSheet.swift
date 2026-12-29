import SwiftUI

/// Confirms a batch of pull requests found on the clipboard before any review is paid for.
/// Titles and authors come from GitHub through `ClipboardReviewSession`. Starting hands the
/// ticked PRs to the window's batch queue,
/// which runs them as a batch from a PR list does: each with its repository's configuration,
/// at most the configured number at a time.
struct ClipboardReviewSheet: View {
    /// Owned by the window's sheet value, so recreating this view does not restart or cancel it
    let session: ClipboardReviewSession
    let onStart: ([QueuedReview]) -> Void
    let onCancel: () -> Void

    /// Says outright when a pasted PR has nothing new, instead of leaving Review disabled unexplained
    private var subtitle: String {
        let count = session.candidates.count
        let ignored = session.ignoredLinkCount
        let found = "\(count) pull request\(count == 1 ? "" : "s") found"
            + (ignored == 0 ? "" : " · \(ignored) link\(ignored == 1 ? "" : "s") not on github.com ignored")
        let upToDate = session.candidates.filter {
            if case .upToDate = $0.status { true } else { false }
        }.count
        guard upToDate > 0 else { return found }
        if upToDate == count {
            return count == 1 ? "Nothing new to review: it has no new commits since its last review"
                : "Nothing new to review: none has new commits since its last review"
        }
        return found + " · \(upToDate) with no new commits since the last review"
    }

    var body: some View {
        let selected = session.selected
        VStack(spacing: 0) {
            AppSheetHeader(title: "Review PRs from the clipboard", subtitle: subtitle) {
                if session.isLoading {
                    ProgressView().controlSize(.small).accessibilityLabel("Loading titles")
                }
            }
            Divider()
            AppSheetBody {
                VStack(alignment: .leading, spacing: AppSpacing.control) {
                    ForEach(session.candidates) { candidate in
                        ClipboardReviewRow(candidate: candidate) { session.setIncluded($0, for: candidate.id) }
                        Divider()
                    }
                }
            }
            Divider()
            AppSheetFooter {
                HStack(alignment: .center, spacing: AppSpacing.section) {
                    Text("Reviews run \(BatchReviewSettings.concurrency) at a time, as set in Settings → Review, "
                         + "each with its repository's review configuration. Every ticked PR is reviewed, ready or not; "
                         + "one above the size limit is skipped.")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: AppSpacing.control)
                    Button("Cancel", role: .cancel, action: onCancel)
                        .keyboardShortcut(.cancelAction)
                    Button(selected.count == 1 ? "Review 1 PR" : "Review \(selected.count) PRs") {
                        onStart(selected)
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(session.isLoading || selected.isEmpty)
                    .accessibilityIdentifier("clipboard-review-start")
                }
            }
        }
        .frame(minWidth: 620, idealWidth: 680, minHeight: 360, idealHeight: 460)
        .accessibilityIdentifier("clipboard-review-sheet")
        .onAppear { session.start() }
    }
}

private struct ClipboardReviewRow: View {
    let candidate: ClipboardReviewCandidate
    let onInclude: (Bool) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppSpacing.control) {
            Toggle("Include \(candidate.name)", isOn: Binding(get: { candidate.isIncluded }, set: onInclude))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(!candidate.canInclude)
            VStack(alignment: .leading, spacing: AppSpacing.compact) {
                Text(candidate.name)
                    .font(.appCodeMetadata)
                    .foregroundStyle(.secondary)
                Text(candidate.title ?? "Loading…")
                    .font(AppTypography.font(.body))
                    .foregroundStyle(candidate.title == nil ? .secondary : .primary)
                    .lineLimit(2)
            }
            Spacer(minLength: AppSpacing.control)
            if !candidate.isConfigured {
                AppStatusBadge(label: "Not in your repositories", tone: .neutral)
                    .help("Reviewed with the app's default provider and configuration")
            }
            statusBadge
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("clipboard-review-row-\(candidate.id)")
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch candidate.status {
        case .new:
            EmptyView()
        case .reviewed(let date):
            AppStatusBadge(label: "Reviewed \(date.formatted(date: .abbreviated, time: .omitted))", tone: .neutral)
                .help("Tick it to review it again from the start")
        case .upToDate(let date):
            AppStatusBadge(label: "No new commits since \(date.formatted(date: .abbreviated, time: .omitted))",
                           tone: .warning)
                .help("Already reviewed at its current commit, so there is nothing new to review. "
                      + "Tick it only to review the same code again from the start.")
        case .running:
            AppStatusBadge(label: "Running", tone: .progress)
                .help("A review of this PR is already running")
        case .queued:
            AppStatusBadge(label: "In the queue", tone: .neutral)
                .help("This PR is already waiting in the batch queue")
        case .unavailable(let reason):
            AppStatusBadge(label: "Unavailable", tone: .destructive)
                .help("GitHub did not return this PR: \(reason)")
        }
    }
}

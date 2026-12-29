import AppKit
import SwiftUI

/// View showing progress of batch PR reviews
struct BatchReviewProgressView: View {
    let queue: BatchReviewQueue
    let store: ReviewedPRStore
    var onReviewTapped: ((ReviewedPR) -> Void)?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            headerSection

            Divider()

            // Progress bar
            progressSection

            Divider()

            // Queue list
            queueListSection
        }
        .frame(minWidth: 500, minHeight: 400)
    }

    // MARK: - Header Section

    @ViewBuilder
    private var headerSection: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("Batch Review")
                    .font(AppTypography.font(.headline))
                Text(queue.progressStatusText)
                    .font(AppTypography.font(.subheadline))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("batch-review-status")
            }

            Spacer()

            if queue.isProcessing {
                ExpandableIconButton("Cancel", systemImage: "xmark.circle", role: .destructive) {
                    queue.cancel()
                }
            } else if queue.isFinished {
                ExpandableIconButton("Done", systemImage: "checkmark.circle", isPrimary: true) {
                    queue.clear()
                    dismiss()
                }
            }

            ExpandableIconButton("Close", systemImage: "xmark") {
                dismiss()
            }
        }
        .padding()
        .background(Color.appControlBackground)
    }

    // MARK: - Progress Section

    @ViewBuilder
    private var progressSection: some View {
        VStack(spacing: 8) {
            BatchProgressBar(queue: queue, store: store)

            // Stats
            HStack {
                StatusCounter(count: queue.completedCount, label: "Completed", color: Color.appSuccess)
                Spacer()
                StatusCounter(count: queue.inProgressCount, label: "In Progress", color: Color.appWarning)
                Spacer()
                StatusCounter(count: queue.pendingCount, label: "Pending", color: .secondary)
                Spacer()
                if queue.skippedCount > 0 {
                    StatusCounter(count: queue.skippedCount, label: "Skipped", color: Color.appWarning)
                    Spacer()
                }
                StatusCounter(count: queue.failedCount, label: "Failed", color: Color.appError)
            }
        }
        .padding()
    }

    // MARK: - Queue List Section

    @ViewBuilder
    private var queueListSection: some View {
        List {
            ForEach(queue.queue) { review in
                QueuedReviewRow(
                    review: review,
                    store: store,
                    onReviewTapped: onReviewTapped,
                    onStop: { queue.stop(reviewId: review.id) }
                )
            }
        }
        .listStyle(.plain)
    }
}

// MARK: - Progress Bar

/// The batch's bar. The only part of the sheet that reads the running reviews' progress, so a
/// tool call or log line of any of them redraws the bar rather than the header and every row.
private struct BatchProgressBar: View {
    let queue: BatchReviewQueue
    let store: ReviewedPRStore

    var body: some View {
        let fraction = inProgressFraction
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: AppCornerRadius.compact, style: .continuous)
                    .fill(Color.secondary.opacity(0.2))

                RoundedRectangle(cornerRadius: AppCornerRadius.compact, style: .continuous)
                    .fill(Color.appSuccess)
                    .frame(width: width(geometry.size.width, share: Double(queue.completedCount)))

                // In-progress reviews contribute their own partial progress
                if queue.inProgressCount > 0 {
                    RoundedRectangle(cornerRadius: AppCornerRadius.compact, style: .continuous)
                        .fill(Color.appWarning)
                        .frame(width: width(geometry.size.width, share: fraction))
                        .offset(x: width(geometry.size.width, share: Double(queue.completedCount)))
                        .animation(.easeInOut(duration: 0.3), value: fraction)
                }
            }
        }
        .frame(height: 8)
    }

    private func width(_ total: CGFloat, share: Double) -> CGFloat {
        guard queue.totalCount > 0 else { return 0 }
        return total * CGFloat(share) / CGFloat(queue.totalCount)
    }

    /// Sum of each in-progress review's estimated completion (0...1 each)
    private var inProgressFraction: Double {
        queue.queue
            .filter { $0.status.isInProgress }
            .map { store.getReviewInProgress(prNumber: $0.prNumber, repoPath: $0.repoPath)?.fraction ?? 0 }
            .reduce(0, +)
    }
}

// MARK: - Status Counter

private struct StatusCounter: View {
    let count: Int
    let label: String
    let color: Color

    var body: some View {
        VStack(spacing: 2) {
            Text("\(count)")
                .font(AppTypography.font(.title2))
                .fontWeight(.semibold)
                .foregroundStyle(color)
            Text(label)
                .font(AppTypography.font(.caption2))
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Queued Review Row

private struct QueuedReviewRow: View {
    let review: QueuedReview
    let store: ReviewedPRStore
    var onReviewTapped: ((ReviewedPR) -> Void)?
    var onStop: (() -> Void)?

    @State private var showLog = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                // Status icon
                statusIcon

                // PR info
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("#\(review.prNumber)")
                            .font(AppTypography.font(.caption))
                            .fontWeight(.medium)

                        RepositoryBadge(repoPath: review.repoPath)
                    }

                    Text(review.prTitle)
                        .font(AppTypography.font(.body))
                        .lineLimit(2)

                    Text(review.author)
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                trailingContent
            }

            // Live progress while the review runs, read in a view of its own so the row's
            // other parts are not redrawn on each event
            if review.status.isInProgress {
                LiveInProgressDetail(review: review, store: store, showLog: $showLog)
                    .padding(.leading, 36)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var trailingContent: some View {
        Group {
            // Stop a running review
            if review.status.isInProgress, let onStop {
                Button("Stop", systemImage: "stop.circle", role: .destructive, action: onStop)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Terminate this review's processes")
            }

            // Actions for completed reviews
            if review.status.isCompleted {
                viewReviewButton
            }

            // Why it did not run: red when it broke, orange when the app chose not to
            if let reason = review.status.reason {
                VStack(alignment: .trailing, spacing: 4) {
                    Text(reason)
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(review.status.isSkipped ? Color.appWarning : Color.appError)
                        .lineLimit(3)
                        .help(reason)
                    if !review.readinessIssues.isEmpty {
                        Button("Copy note to the author") {
                            let note = PRReadinessReport.ownerMessage(
                                prNumber: review.prNumber, prTitle: review.prTitle,
                                author: review.author.isEmpty ? nil : review.author,
                                prURL: review.prURL, issues: review.readinessIssues
                            )
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(note, forType: .string)
                        }
                        .font(AppTypography.font(.caption))
                        .buttonStyle(.borderless)
                    }
                }
                .frame(maxWidth: 200, alignment: .trailing)
            }
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        Group {
            switch review.status {
            case .pending:
                Image(systemName: "clock")
                    .foregroundStyle(.secondary)
            case .inProgress:
                ProgressView()
                    .scaleEffect(0.7)
            case .completed:
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color.appSuccess)
            case .failed:
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(Color.appError)
            case .skipped:
                Image(systemName: "minus.circle.fill")
                    .foregroundStyle(Color.appWarning)
            }
        }
        .frame(width: 24, height: 24)
    }

    @ViewBuilder
    private var viewReviewButton: some View {
        if let reviewedPR = store.isReviewed(prNumber: review.prNumber, repoPath: review.repoPath) {
            ExpandableReviewedButton("View", systemImage: "checkmark.seal.fill") {
                onReviewTapped?(reviewedPR)
            }
        }
    }
}

// MARK: - In-Progress Detail

private struct LiveInProgressDetail: View {
    let review: QueuedReview
    let store: ReviewedPRStore
    @Binding var showLog: Bool

    var body: some View {
        if let progress = store.getReviewInProgress(prNumber: review.prNumber, repoPath: review.repoPath) {
            InProgressDetail(progress: progress, showLog: $showLog)
        }
    }
}

/// Phase, agent chips, a thin progress bar, and an optional log tail for one running review
private struct InProgressDetail: View {
    let progress: ReviewInProgress
    @Binding var showLog: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ReviewPhaseLine(progress: progress)
            ReviewActivityLine(progress: progress)
            ReviewUsageLine(usage: progress.totalUsage)

            ProgressView(value: progress.fraction)
                .progressViewStyle(.linear)
                .tint(Color.appWarning)
                .animation(.easeInOut(duration: 0.3), value: progress.fraction)

            ReviewAgentChips(progress: progress)

            DisclosureGroup(isExpanded: $showLog) {
                ReviewLogView(entries: progress.entries.suffix(12), autoScroll: false)
                    .frame(maxHeight: 160)
            } label: {
                Text("Output")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Shared Progress Components

/// One line: phase and agent counts on the left, elapsed time on the right
struct ReviewPhaseLine: View {
    let progress: ReviewInProgress

    var body: some View {
        HStack {
            Text(progress.statusLine)
                .font(AppTypography.font(.caption))
                .foregroundStyle(progress.error == nil ? Color.secondary : Color.appError)
                .lineLimit(1)
            Spacer()
            if progress.isComplete {
                Text("Started \(progress.startedAt, style: .time)")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            } else {
                // Live-updating elapsed timer
                Text(progress.startedAt, style: .timer)
                    .font(AppTypography.font(.caption).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// What the reviewer is doing right now: tool call counts and the latest call
struct ReviewActivityLine: View {
    let progress: ReviewInProgress

    var body: some View {
        if let activity = progress.activityLine {
            HStack(spacing: 4) {
                Image(systemName: "terminal")
                Text(activity)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(AppTypography.font(.caption).monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }
}

/// Cost and token usage reported so far; hidden until the provider reports any
struct ReviewUsageLine: View {
    let usage: ReviewUsage?

    var body: some View {
        if let usage {
            HStack(spacing: 4) {
                Image(systemName: "dollarsign.circle")
                Text(usage.summary)
                    .lineLimit(1)
            }
            .font(AppTypography.font(.caption).monospacedDigit())
            .foregroundStyle(.secondary)
            .help(usage.models.isEmpty ? "Reported by the review provider" : "Models: \(usage.models.joined(separator: ", "))")
        }
    }
}

/// One chip per focus-area agent showing waiting, running, finished (count), or failed
struct ReviewAgentChips: View {
    let progress: ReviewInProgress

    var body: some View {
        if !progress.agentOrder.isEmpty {
            // Wrap chips onto multiple lines if there are many agents
            FlowLayout(spacing: 6) {
                ForEach(progress.agentOrder, id: \.self) { area in
                    ReviewAgentChip(
                        area: area,
                        state: progress.agentStates[area] ?? .waiting,
                        lastActivity: progress.agentLastActivity[area],
                        usage: progress.agentUsage[area]
                    )
                }
            }
        }
    }
}

private struct ReviewAgentChip: View {
    let area: ReviewFocusArea
    let state: ReviewAgentState
    var lastActivity: String?
    var usage: ReviewUsage?

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: area.icon)
            Text(area.displayName)
            switch state {
            case .waiting:
                Image(systemName: "clock")
            case .running:
                ProgressView()
                    .controlSize(.mini)
            case .finished(let count):
                Text("\(count)")
                    .bold()
            case .failed:
                Image(systemName: "xmark")
            }
        }
        .font(AppTypography.font(.caption2))
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(color.opacity(0.15))
        .foregroundStyle(color)
        .clipShape(.rect(cornerRadius: AppCornerRadius.compact, style: .continuous))
        .help(helpText)
    }

    private var color: Color {
        switch state {
        case .waiting: return .gray
        case .running: return Color.appWarning
        case .finished: return Color.appSuccess
        case .failed: return Color.appError
        }
    }

    private var helpText: String {
        switch state {
        case .waiting: return "\(area.displayName): waiting"
        case .running: return "\(area.displayName): " + (lastActivity ?? "running")
        case .finished(let count):
            return "\(area.displayName): \(count) recommendations" + (usage.map { " · \($0.shortSummary)" } ?? "")
        case .failed(let message): return "\(area.displayName) failed: \(message)"
        }
    }
}

/// Coloured review log: one row per entry, with a colour per kind and a hue per agent
struct ReviewLogView<Entries: RandomAccessCollection>: View where Entries.Element == ReviewLogEntry {
    let entries: Entries
    /// Follow the newest entry as it arrives
    var autoScroll = true
    /// The end of the log is on screen. Scrolled up to read, the log stays put; scrolled back
    /// down, it follows again.
    @State private var showsEnd = true

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if entries.isEmpty {
                        Text("Waiting for output...")
                            .font(AppTypography.font(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(entries) { entry in
                        ReviewLogRow(entry: entry)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                        .onAppear { showsEnd = true }
                        .onDisappear { showsEnd = false }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
            .background(Color.secondary.opacity(0.08))
            .clipShape(.rect(cornerRadius: AppCornerRadius.control, style: .continuous))
            // The store caps the log, so its count stops changing once full; the last id does not
            // Without animation: at several events a second, animated scrolls overlapped and jittered
            .onChange(of: entries.last?.id) { _, _ in
                guard autoScroll, showsEnd else { return }
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        }
    }
}

/// One log line: icon and colour by kind, agent tag when the line belongs to an agent
struct ReviewLogRow: View {
    let entry: ReviewLogEntry

    var body: some View {
        switch entry.kind {
        case .phase:
            HStack(spacing: 6) {
                Rectangle().fill(Color.appAction.opacity(0.6)).frame(height: 1)
                Text(entry.text.uppercased())
                    .font(AppTypography.font(.caption2).weight(.semibold))
                    .foregroundStyle(Color.appAction)
                    .fixedSize(horizontal: false, vertical: true)
                Rectangle().fill(Color.appAction.opacity(0.6)).frame(height: 1)
            }
            .padding(.vertical, 4)
        default:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let area = entry.area {
                    Text(area.displayName)
                        .font(AppTypography.font(.caption2).weight(.medium))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(area.tint.opacity(0.18))
                        .foregroundStyle(area.tint)
                        .clipShape(.rect(cornerRadius: AppCornerRadius.compact, style: .continuous))
                        .fixedSize()
                }
                Image(systemName: icon)
                    .font(AppTypography.font(.caption2))
                    .foregroundStyle(color)
                    .frame(width: 12)
                Text(entry.text)
                    .font(AppTypography.font(.caption, design: .monospaced))
                    .foregroundStyle(textColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var icon: String {
        switch entry.kind {
        case .toolCall(let tool): return ReviewToolStyle.icon(for: tool)
        case .agentStarted: return "play.circle"
        case .agentFinished: return "checkmark.circle.fill"
        case .failure: return "xmark.octagon.fill"
        case .status: return "info.circle"
        case .narration: return "text.bubble"
        case .phase: return "flag"
        }
    }

    private var color: Color {
        switch entry.kind {
        case .toolCall(let tool): return ReviewToolStyle.color(for: tool)
        case .agentStarted: return Color.appWarning
        case .agentFinished: return Color.appSuccess
        case .failure: return Color.appError
        case .status: return .secondary
        case .narration: return .secondary
        case .phase: return Color.appAction
        }
    }

    /// Tool lines take their tool's colour; narration stays neutral so it reads as prose
    private var textColor: Color {
        switch entry.kind {
        case .toolCall, .agentFinished, .failure, .agentStarted: return color
        case .narration: return .primary
        case .status, .phase: return .secondary
        }
    }
}

/// Icon and colour per reviewer tool
enum ReviewToolStyle {
    static func icon(for tool: String) -> String {
        switch tool {
        case "Bash": return "terminal"
        case "Read": return "doc.text"
        case "Grep": return "magnifyingglass"
        case "Glob": return "folder.badge.questionmark"
        case "WebFetch": return "globe"
        case "Task": return "person.2"
        default: return tool.hasPrefix("mcp__") ? "puzzlepiece.extension" : "wrench"
        }
    }

    @MainActor
    static func color(for tool: String) -> Color {
        switch tool {
        case "Bash": return Color.appWarning
        case "Read": return Color.appAction
        case "Grep", "Glob": return Color.appRepository
        case "WebFetch": return .teal
        case "Task": return .indigo
        default: return tool.hasPrefix("mcp__") ? .mint : .gray
        }
    }
}

extension ReviewFocusArea {
    /// Stable hue per focus area so its lines and chips match
    @MainActor
    var tint: Color {
        switch self {
        case .bugs: return Color.appError
        case .security: return Color.appRepository
        case .performance: return Color.appWarning
        case .style: return Color.appAccent
        case .testing: return Color.appSuccess
        case .errorHandling: return Color.appWarning
        case .documentation: return Color.appAction
        case .simplification: return .teal
        }
    }
}

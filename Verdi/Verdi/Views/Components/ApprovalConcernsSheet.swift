import SwiftUI

/// The items behind the approve bar's "Not ready to approve" notice, so each count can be read
struct ApprovalConcerns: Equatable, Sendable {
    /// An unresolved inline thread with the agents' verdict; nil when no agent judged it
    struct Thread: Identifiable, Equatable, Sendable {
        var thread: ReviewConversationThread
        var status: FindingStatus?
        var note: String?

        var id: String { thread.id }
        /// Fixed or gone, by an agent's word: listed as a reminder, not as a blocker
        var looksFixed: Bool { status == .addressed || status == .obsolete }
    }

    /// A finding not offered for posting, with the GitHub comments that already say it
    struct Repeated: Identifiable, Equatable, Sendable {
        var finding: PRRecommendation
        var comments: [ExternalCommentDuplicate]

        var id: UUID { finding.id }
    }

    var threads: [Thread] = []
    var repeated: [Repeated] = []
    var posted: [PRRecommendation] = []

    var isEmpty: Bool { threads.isEmpty && repeated.isEmpty && posted.isEmpty }
    var standingThreads: [Thread] { threads.filter { !$0.looksFixed } }
    var fixedThreads: [Thread] { threads.filter(\.looksFixed) }

    /// Threads come from the review's saved snapshot, in the order the bar counts them: those
    /// that still apply, those not checked, then those an agent found fixed
    static func build(review: ReviewedPR, repeated: [Repeated] = [],
                      posted: [PRRecommendation] = []) -> ApprovalConcerns {
        let statuses = Dictionary((review.threadStatuses ?? []).map { ($0.id, $0) },
                                  uniquingKeysWith: { first, _ in first })
        let threads = (review.conversation?.unresolvedInlineThreads ?? []).map { thread in
            Thread(thread: thread, status: statuses[thread.id]?.status, note: statuses[thread.id]?.note)
        }
        func rank(_ thread: Thread) -> Int {
            switch thread.status {
            case .open: 0
            case nil: 1
            case .addressed, .obsolete: 2
            }
        }
        // Stable within a rank, so threads keep GitHub's order
        let ordered = threads.enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
        return ApprovalConcerns(threads: ordered, repeated: repeated, posted: posted)
    }
}

/// Lists what stands against approving a review: unresolved threads with the agents' verdict,
/// findings that repeat a comment, and posted findings. Read-only: a thread is answered or
/// resolved in the diff window's Discussion, which every thread here links to.
struct ApprovalConcernsSheet: View {
    let review: ReviewedPR
    let concerns: ApprovalConcerns
    var onShowInDiff: ((String, Int?) -> Void)?
    var onShowFinding: ((UUID) -> Void)?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            AppSheetHeader(title: "Open Concerns on PR #\(review.prNumber)", subtitle: review.prTitle) {
                EmptyView()
            }
            Divider()
            AppSheetBody {
                section("Unresolved threads", count: concerns.standingThreads.count,
                        subtitle: "As GitHub showed them when the review started. "
                            + "Reply or resolve in the diff's Discussion.") {
                    ForEach(concerns.standingThreads) { threadCard($0) }
                }
                section("Findings that repeat a comment", count: concerns.repeated.count,
                        subtitle: "Not offered for posting; the problem still stands.") {
                    ForEach(concerns.repeated) { repeatedCard($0) }
                }
                section("Posted findings", count: concerns.posted.count,
                        subtitle: "Already on GitHub, and this review still reports them.") {
                    ForEach(concerns.posted) { finding in
                        card { findingLink(finding) }
                    }
                }
                section("Threads that look fixed", count: concerns.fixedThreads.count,
                        subtitle: "Not blocking. Resolve them on GitHub.") {
                    ForEach(concerns.fixedThreads) { threadCard($0) }
                }
            }
            Divider()
            AppSheetFooter {
                HStack {
                    Spacer()
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("approval-concerns-done")
                }
            }
        }
        .frame(minWidth: 520, idealWidth: 640, minHeight: 360, idealHeight: 560)
        .accessibilityIdentifier("approval-concerns-sheet")
    }

    @ViewBuilder
    private func section(_ title: String, count: Int, subtitle: String,
                         @ViewBuilder rows: () -> some View) -> some View {
        if count > 0 {
            VStack(alignment: .leading, spacing: AppSpacing.control) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title).font(.appSectionTitle)
                    AppStatusBadge(label: "\(count)")
                    Text(subtitle).font(.appMetadata).foregroundStyle(.secondary)
                }
                rows()
            }
        }
    }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.control, content: content)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.appControlBackground, in: .rect(cornerRadius: AppCornerRadius.card, style: .continuous))
    }

    private func threadCard(_ item: ApprovalConcerns.Thread) -> some View {
        card {
            HStack(spacing: 6) {
                locationLink(file: item.thread.filePath, line: item.thread.line)
                    .accessibilityIdentifier("approval-concern-thread-\(item.id)")
                Spacer(minLength: AppSpacing.control)
                if item.thread.isOutdated {
                    AppStatusBadge(label: "Outdated", systemImage: "clock.arrow.circlepath")
                }
                verdictBadge(item.status)
            }
            if let note = item.note, !note.isEmpty {
                // The agent's reason, marked so it is not read as a GitHub comment
                (Text("Checked against the code: ").foregroundStyle(.secondary) + Text(note))
                    .font(.appMetadata)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("approval-concern-note-\(item.id)")
            }
            ForEach(item.thread.comments) { comment in
                commentView(comment)
            }
        }
    }

    private func repeatedCard(_ item: ApprovalConcerns.Repeated) -> some View {
        card {
            findingLink(item.finding)
            ForEach(item.comments) { duplicate in
                commentView(duplicate.comment)
            }
        }
    }

    private func verdictBadge(_ status: FindingStatus?) -> some View {
        switch status {
        case .open: AppStatusBadge(label: "Still applies", systemImage: "exclamationmark.triangle", tone: .warning)
        case .addressed: AppStatusBadge(label: "Looks fixed", systemImage: "checkmark", tone: .success)
        case .obsolete: AppStatusBadge(label: "No longer applies", systemImage: "checkmark", tone: .success)
        case nil: AppStatusBadge(label: "Not checked", systemImage: "questionmark")
        }
    }

    @ViewBuilder
    private func locationLink(file: String?, line: Int?) -> some View {
        if let file {
            let label = Label(file + (line.map { ":\($0)" } ?? ""), systemImage: "arrow.turn.down.right")
                .font(.appCodeMetadata.weight(.medium))
            if let onShowInDiff {
                Button {
                    dismiss()
                    onShowInDiff(file, line)
                } label: { label }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.appAction)
                    .help("Open this place in the diff")
            } else {
                label.foregroundStyle(.secondary)
            }
        }
    }

    private func findingLink(_ finding: PRRecommendation) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let onShowFinding {
                Button(finding.title) {
                    dismiss()
                    onShowFinding(finding.id)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.appAction)
                .help("Show this finding in the list")
                .accessibilityIdentifier("approval-concern-finding-\(finding.id.uuidString)")
            } else {
                Text(finding.title)
            }
            Spacer(minLength: AppSpacing.control)
            locationLink(file: finding.file, line: finding.line)
        }
        .font(.appMetadata.weight(.medium))
    }

    private func commentView(_ comment: ReviewConversationComment) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.compact) {
            HStack(spacing: 6) {
                Image(systemName: comment.authorKind == .bot ? "cpu" : "person.crop.circle")
                    .foregroundStyle(.secondary)
                Text(comment.author).font(.appMetadata.weight(.semibold))
                Text(comment.createdAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.appFinePrint)
                    .foregroundStyle(.secondary)
                if let url = comment.url {
                    Spacer(minLength: AppSpacing.control)
                    Link("Open on GitHub", destination: url).font(.appFinePrint)
                }
            }
            Text(comment.body)
                .font(.appMetadata)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

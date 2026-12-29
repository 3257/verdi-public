import SwiftUI

/// A follow-up conversation about one finding with the agent that reviewed the PR. Each question
/// resumes the same session; the cost of every answer and of the whole chat is shown.
struct FindingChatSheet: View {
    let finding: PRRecommendation
    let review: ReviewedPR
    let store: ReviewedPRStore

    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @FocusState private var isInputFocused: Bool
    private let center = FindingChatCenter.shared

    var body: some View {
        let chat = center.chats[finding.id]
        let isRunning = center.isRunning(finding.id)
        VStack(spacing: 0) {
            AppSheetHeader(title: "Ask about this finding", subtitle: finding.title) {
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Divider()
            transcript(chat, isRunning: isRunning)
            Divider()
            AppSheetFooter {
                VStack(alignment: .leading, spacing: 8) {
                    input(isRunning: isRunning)
                    FindingChatCostLine(chat: chat, liveUsage: center.liveUsage[finding.id])
                }
            }
        }
        .frame(minWidth: 560, idealWidth: 720, minHeight: 420, idealHeight: 640)
        .task {
            await center.load(for: review, store: store)
            isInputFocused = true
        }
    }

    private func transcript(_ chat: FindingChat?, isRunning: Bool) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if chat?.turns.isEmpty ?? true {
                        Text("Ask the agent that reviewed this PR about the finding: why it matters, whether "
                             + "a fix is right, or what else it touches. It reads the reviewed code and edits nothing.")
                            .font(AppTypography.font(.callout))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(chat?.turns ?? []) { turn in
                        FindingChatTurnView(turn: turn,
                                            status: turn.isPending && isRunning ? center.status[finding.id] : nil,
                                            liveUsage: turn.isPending ? center.liveUsage[finding.id] : nil)
                            .id(turn.id)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: chat?.turns.last?.id) { _, last in
                guard let last else { return }
                withAnimation { proxy.scrollTo(last, anchor: .bottom) }
            }
            .onChange(of: chat?.turns.last?.answer) { _, _ in
                guard let last = chat?.turns.last?.id else { return }
                withAnimation { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
    }

    private func input(isRunning: Bool) -> some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Ask a question about this finding…", text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .textFieldStyle(.roundedBorder)
                .focused($isInputFocused)
                .onSubmit(send)
                .accessibilityIdentifier("finding-chat-input")
            if isRunning {
                Button("Stop", systemImage: "stop.fill") { center.stop(findingId: finding.id, review: review) }
                    .accessibilityIdentifier("finding-chat-stop")
            } else {
                Button("Send", systemImage: "paperplane.fill", action: send)
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Send (⌘↩)")
                    .accessibilityIdentifier("finding-chat-send")
            }
        }
    }

    private func send() {
        let question = draft
        guard !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !center.isRunning(finding.id) else { return }
        draft = ""
        center.ask(question, about: finding, review: review, store: store)
    }
}

/// One question and its answer
private struct FindingChatTurnView: View {
    let turn: FindingChatTurn
    /// What the agent is doing, while this question is being answered
    let status: String?
    let liveUsage: ReviewUsage?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Spacer(minLength: 60)
                // Inline Markdown only, so `code` reads as code and the question's line breaks stay
                Text((try? AttributedString(markdown: turn.question,
                                            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                     ?? AttributedString(turn.question))
                    .textSelection(.enabled)
                    .padding(10)
                    .background(Color.appAction.opacity(0.12), in: .rect(cornerRadius: AppCornerRadius.card))
            }
            if let answer = turn.answer {
                MarkdownText(markdown: answer, emptyMessage: "The agent returned no text")
                    .textSelection(.enabled)
                answerFooter
            } else if let error = turn.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.appError)
                    .lineLimit(6)
                answerFooter
            } else if turn.wasStopped {
                Label("Stopped", systemImage: "stop.circle")
                    .foregroundStyle(.secondary)
                answerFooter
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(status ?? "Waiting…").foregroundStyle(.secondary)
                    if let liveUsage, liveUsage.costUSD > 0 {
                        Text(liveUsage.formattedCost).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .font(AppTypography.font(.caption))
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var answerFooter: some View {
        HStack(spacing: 6) {
            if let usage = turn.usage, usage.costUSD > 0 {
                Text(usage.formattedCost).monospacedDigit()
            }
            if let answeredAt = turn.answeredAt {
                Text(answeredAt, format: .dateTime.hour().minute())
            }
        }
        .font(AppTypography.font(.caption))
        .foregroundStyle(.secondary)
    }
}

/// What the chat cost so far, and which session it continues
struct FindingChatCostLine: View {
    let chat: FindingChat?
    let liveUsage: ReviewUsage?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "dollarsign.circle")
            Text(costText).monospacedDigit()
            if let chat, chat.sessionId != nil {
                Text("·")
                Text(chat.startedFromReviewer ? "Continues the reviewer's session" : "Its own session")
            }
        }
        .font(AppTypography.font(.caption))
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("finding-chat-cost")
    }

    private var costText: String {
        let answered = chat?.answeredCount ?? 0
        // The answers so far, plus the question being answered
        let parts = [chat?.usage, liveUsage].compactMap { $0 }
        let total = parts.first.map { parts.dropFirst().reduce($0, +) }
        let questions = "\(answered) answer\(answered == 1 ? "" : "s")"
        guard let total, total.costUSD > 0 else { return "This chat: no cost yet · \(questions)" }
        return "This chat: \(total.formattedCost) · \(questions)"
    }
}

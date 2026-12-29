import Foundation
import os

/// Runs the follow-up chats about single findings. A question runs read-only in the reviewed
/// commit's worktree with the review's provider, and its answer, session and cost are saved
/// beside the review.
///
/// Which session a question resumes:
/// - a chat already under way resumes its own session, from the directory it ran in;
/// - a first question copies the reviewer's session (`.fork`), so the review's own session is
///   unchanged; Codex cannot copy one and continues it instead;
/// - with neither available, a fresh session gets the finding and the earlier questions and
///   answers in its prompt.
/// A session idle longer than `warmSessionWindow` is not continued, because its whole context
/// would be written to the provider's cache again.
@MainActor @Observable
final class FindingChatCenter {
    static let shared = FindingChatCenter()

    /// Chats loaded or started this session, by finding
    private(set) var chats: [UUID: FindingChat] = [:]
    /// What the agent is doing for the question being answered, by finding
    private(set) var status: [UUID: String] = [:]
    /// Cost so far of the question being answered, by finding
    private(set) var liveUsage: [UUID: ReviewUsage] = [:]
    private var loadedReviews: Set<UUID> = []

    func isRunning(_ findingId: UUID) -> Bool { status[findingId] != nil }

    /// Reads the review's saved chats once per session, off the main actor
    func load(for review: ReviewedPR, store: ReviewedPRStore) async {
        guard loadedReviews.insert(review.id).inserted else { return }
        let saved = await Task.detached { store.findingChats(for: review) }.value
        for (id, chat) in saved where chats[id] == nil { chats[id] = chat }
    }

    /// Every chat of a review that this session knows about
    func chats(for findingIds: some Sequence<UUID>) -> [FindingChat] {
        findingIds.compactMap { chats[$0] }
    }

    nonisolated static func processNumber(prNumber: String, recommendationId: UUID) -> String {
        "\(prNumber)#chat-\(recommendationId.uuidString.prefix(8))"
    }

    func stop(findingId: UUID, review: ReviewedPR) {
        ReviewProcessRegistry.shared.cancel(
            prNumber: Self.processNumber(prNumber: review.prNumber, recommendationId: findingId),
            repoPath: review.repoPath
        )
    }

    func ask(_ rawQuestion: String, about finding: PRRecommendation, review: ReviewedPR, store: ReviewedPRStore) {
        let text = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isRunning(finding.id), let question = start(text, about: finding, review: review,
                                                                           store: store) else { return }
        ReviewSessionTasks.shared.start(key: question.reviewKey) {
            await Self.answer(question)
        }
    }

    /// Everything one question needs once it leaves the main actor
    private struct Question {
        let text: String
        let finding: PRRecommendation
        let earlierTurns: [FindingChatTurn]
        let turnId: UUID
        let review: ReviewedPR
        let store: ReviewedPRStore
        let provider: any PRReviewProvider
        let executablePath: URL?
        let pack: ReviewContextPack?
        let reviewedSha: String
        let reviewedBase: String
        let plan: SessionPlan
        let settings: FindingVerificationSettings
        var agentContext: ReviewAgentContextConfiguration
        /// The repository whose local clone gives a worktree; nil when worktrees are off
        let cloneRepository: ConfiguredRepository?
        let reviewKey: String
        /// The last usage the provider reported, read once the run ends, so no update is lost
        let usage = OSAllocatedUnfairLock<ReviewUsage?>(initialState: nil)
    }

    /// Adds the question to the chat and resolves what it runs with; nil, with the reason on the
    /// question, when it cannot run
    private func start(_ text: String, about finding: PRRecommendation, review: ReviewedPR,
                       store: ReviewedPRStore) -> Question? {
        var chat = chats[finding.id] ?? FindingChat(recommendationId: finding.id)
        let earlierTurns = chat.turns.filter { $0.answer != nil }
        let turn = FindingChatTurn(question: text)
        chat.turns.append(turn)
        chat.updatedAt = Date()
        chats[finding.id] = chat
        status[finding.id] = "Preparing the reviewed commit…"
        liveUsage[finding.id] = nil

        let provider = PRReviewProviderManager.shared.provider(forRepoPath: review.repoPath)
        guard provider.transport == .api || provider.cliExecutablePath != nil else {
            finish(finding.id, turn: turn.id, review: review, store: store) {
                $0.error = "\(provider.name) not found. Install it or add it to PATH."
            }
            return nil
        }
        let pack = store.contextPack(for: review)
        guard let reviewedSha = review.commitSha ?? pack?.headSha, let reviewedBase = pack?.mergeBaseSha,
              !reviewedSha.isEmpty, !reviewedBase.isEmpty else {
            finish(finding.id, turn: turn.id, review: review, store: store) {
                $0.error = "This review has no saved commit comparison. Run a new review before asking about it."
            }
            return nil
        }
        let plan = Self.sessionPlan(chat: chat, pack: pack, finding: finding, providerType: provider.type)
        let repository = ConfigurationStore.shared.repository(forPath: review.repoPath)
        var settings = FindingVerificationSettings.load(for: provider.type, repository: repository)
        // A resumed or copied session does not keep its model, so it is passed again
        if let model = plan.model, !model.isEmpty { settings.model = model }
        return Question(
            text: text, finding: finding, earlierTurns: earlierTurns, turnId: turn.id, review: review, store: store,
            provider: provider, executablePath: provider.cliExecutablePath, pack: pack,
            reviewedSha: reviewedSha, reviewedBase: reviewedBase, plan: plan, settings: settings,
            agentContext: provider.resolvedAgentContext(
                ReviewAgentContextSettings.configuration(for: repository?.reviewGuidance)
            ).configuration,
            cloneRepository: ReviewWorktreeSettings.useWorktrees ? repository : nil,
            reviewKey: ReviewProcessRegistry.key(
                prNumber: Self.processNumber(prNumber: review.prNumber, recommendationId: finding.id),
                repoPath: review.repoPath
            )
        )
    }

    /// Checks out the reviewed commit, runs the question and records the answer
    private nonisolated static func answer(_ question: Question) async {
        var question = question
        let review = question.review
        let localClone = question.cloneRepository.flatMap { LocalCloneLocator.resolve(for: $0) }
        let head = HeadlessPRReview.PRHead(
            headRefOid: question.reviewedSha, headRefName: "reviewed-\(question.reviewedSha.prefix(7))",
            baseRefName: question.pack?.baseBranch ?? "", title: review.prTitle, url: review.prURL.absoluteString,
            additions: nil, deletions: nil)
        let prepared = await ReviewContextPreparation.prepare(
            prNumber: review.prNumber, repoPath: review.repoPath, prURL: review.prURL, prTitle: review.prTitle,
            head: head, localClone: localClone, pinnedMergeBase: question.reviewedBase,
            preferredPath: question.plan.directory, onEvent: { _ in }
        )
        question.agentContext = await ReviewContextPreparation.guardingInstructions(
            question.agentContext, context: prepared.context, provider: question.provider
        ).configuration
        let workingDirectory = prepared.context?.workingDirectory
        // A session is found only from its own directory; elsewhere the chat starts afresh
        let inPlace = HeadlessPRReview.resumesInPlace(savedDirectory: question.plan.directory,
                                                      workingDirectory: workingDirectory)
        let operation = inPlace ? question.plan.operation : .review
        let findingId = question.finding.id
        await MainActor.run { FindingChatCenter.shared.status[findingId] = "Thinking…" }

        let outcome: Result<ProviderExecutionOutput, Error>
        if prepared.context == nil {
            outcome = .failure(FindingChatError.noCheckout)
        } else if ReviewProcessRegistry.shared.isCancelled(question.reviewKey) {
            outcome = .failure(OrchestratorError.cancelled)
        } else {
            outcome = await run(question, operation: operation, workingDirectory: workingDirectory)
        }
        let wasStopped = ReviewProcessRegistry.shared.isCancelled(question.reviewKey)
        ReviewProcessRegistry.shared.finish(question.reviewKey)
        if let lease = prepared.lease, let localClone {
            await ReviewWorktreePool.shared.release(lease, clonePath: localClone.path.path)
        }
        if let tempDirectory = prepared.tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        // A temporary directory goes away with the run; only a worktree can be resumed in
        let resumeDirectory = prepared.tempDirectory == nil ? workingDirectory : nil
        await FindingChatCenter.shared.record(question, outcome: outcome, wasStopped: wasStopped,
                                              operation: operation, resumeDirectory: resumeDirectory)
    }

    private nonisolated static func run(_ question: Question, operation: ReviewProviderOperation,
                                        workingDirectory: URL?) async -> Result<ProviderExecutionOutput, Error> {
        let mode: PromptMode = switch operation {
        case .resume: .followUp
        case .fork: .fromReviewer
        case .review, .deduplicate: .fresh
        }
        let prompt = Self.prompt(question: question.text, finding: question.finding, prURL: question.review.prURL,
                                 mode: mode, earlierTurns: question.earlierTurns)
        let request = FindingVerificationPolicy.request(operation: operation, prURL: question.review.prURL,
                                                        prompt: prompt, settings: question.settings,
                                                        agentContext: question.agentContext)
        let findingId = question.finding.id
        return await ReviewProviderFunctionality.run(
            provider: question.provider, request: request, executablePath: question.executablePath,
            workingDirectory: workingDirectory, repoPath: question.review.repoPath, reviewKey: question.reviewKey,
            onOutput: { _ in },
            onToolCall: { _ in
                Task { @MainActor in FindingChatCenter.shared.noteToolCall(findingId) }
            },
            onUsage: { usage in
                question.usage.withLock { $0 = usage }
                Task { @MainActor in FindingChatCenter.shared.showLiveUsage(usage, for: findingId) }
            }
        )
    }

    private func record(_ question: Question, outcome: Result<ProviderExecutionOutput, Error>, wasStopped: Bool,
                        operation: ReviewProviderOperation, resumeDirectory: URL?) {
        let usage = question.usage.withLock { $0 }
        finish(question.finding.id, turn: question.turnId, review: question.review, store: question.store) { turn in
            turn.usage = usage
            if wasStopped {
                turn.wasStopped = true
                return
            }
            switch outcome {
            case .success(let output): turn.answer = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
            case .failure(let error): turn.error = error.localizedDescription
            }
        } updateChat: { chat in
            guard case .success(let output) = outcome, !wasStopped else { return }
            chat.sessionId = resumeDirectory == nil ? nil : (output.sessionId ?? chat.sessionId)
            chat.workingDirectory = resumeDirectory?.path
            chat.providerType = question.provider.type
            chat.model = output.model ?? question.settings.model
            if case .fork = operation { chat.startedFromReviewer = true }
        }
    }

    private var toolCalls: [UUID: Int] = [:]

    private func showLiveUsage(_ usage: ReviewUsage, for findingId: UUID) {
        guard status[findingId] != nil else { return }
        liveUsage[findingId] = usage
    }

    private func noteToolCall(_ findingId: UUID) {
        guard status[findingId] != nil else { return }
        let count = (toolCalls[findingId] ?? 0) + 1
        toolCalls[findingId] = count
        status[findingId] = "Reading the code… \(count) tool call\(count == 1 ? "" : "s")"
    }

    /// Records the turn's outcome, clears the running state and saves the chat
    private func finish(_ findingId: UUID, turn turnId: UUID, review: ReviewedPR, store: ReviewedPRStore,
                        updateTurn: (inout FindingChatTurn) -> Void,
                        updateChat: (inout FindingChat) -> Void = { _ in }) {
        status[findingId] = nil
        liveUsage[findingId] = nil
        toolCalls[findingId] = nil
        guard var chat = chats[findingId], let index = chat.turns.firstIndex(where: { $0.id == turnId }) else { return }
        updateTurn(&chat.turns[index])
        chat.turns[index].answeredAt = Date()
        updateChat(&chat)
        chat.updatedAt = Date()
        chats[findingId] = chat
        let saved = chat
        Task {
            do { try await store.saveFindingChat(saved, for: review) } catch {
                Logger.error("FindingChat", "Could not save a finding chat", error: error)
            }
        }
    }
}

// MARK: - Session and prompt

extension FindingChatCenter {
    struct SessionPlan: Equatable {
        let operation: ReviewProviderOperation
        /// The directory the session ran in, which the worktree lease should reuse
        let directory: URL?
        let model: String?
    }

    /// How long after its last request a session is still worth continuing. The provider caches a
    /// session's context for about five minutes; a later resume or copy writes all of it to the
    /// cache again, and a reviewer's session holds the whole diff and every inlined file. One
    /// minute is left for checking out the worktree before the question runs.
    nonisolated static let warmSessionWindow: TimeInterval = 4 * 60

    /// Which session the next question resumes; pure, for tests. A session idle past
    /// `warmSessionWindow` is not continued: a fresh session on the verification model gets the
    /// finding and the conversation so far, which costs less than the cold context.
    nonisolated static func sessionPlan(chat: FindingChat, pack: ReviewContextPack?, finding: PRRecommendation,
                                        providerType: PRReviewProviderType, now: Date = Date(),
                                        directoryExists: (String) -> Bool = {
                                            FileManager.default.fileExists(atPath: $0)
                                        })
        -> SessionPlan {
        let isWarm = { (lastUsed: Date) in now.timeIntervalSince(lastUsed) < warmSessionWindow }
        if let sessionId = chat.sessionId, chat.providerType == providerType, isWarm(chat.updatedAt),
           let directory = chat.workingDirectory, directoryExists(directory) {
            return SessionPlan(operation: .resume(sessionId: sessionId), directory: URL(fileURLWithPath: directory),
                               model: chat.model)
        }
        if let pack, isWarm(pack.createdAt), pack.canResumeReviewer(with: providerType),
           let directory = pack.workingDirectory, directoryExists(directory),
           let agent = InvestigationCenter.resumableAgent(for: finding, in: pack), let sessionId = agent.sessionId {
            return SessionPlan(operation: .fork(sessionId: sessionId), directory: URL(fileURLWithPath: directory),
                               model: agent.model)
        }
        return SessionPlan(operation: .review, directory: pack?.workingDirectory.map { URL(fileURLWithPath: $0) },
                           model: nil)
    }

    enum PromptMode: Equatable {
        /// The chat's own session, which already holds the finding and the conversation
        case followUp
        /// A copy of the reviewer's session, which knows the review but not this conversation
        case fromReviewer
        /// A new session, which needs the finding and the conversation so far
        case fresh
    }

    /// The question, with the finding when the session has not seen it, and the earlier
    /// questions and answers when it starts afresh
    nonisolated static func prompt(question: String, finding: PRRecommendation, prURL: URL,
                                   mode: PromptMode, earlierTurns: [FindingChatTurn]) -> String {
        let rules = "Answer in concise Markdown. Read the code in this directory as you need to, but do not "
            + "edit files, run builds or post anything to GitHub."
        if mode == .followUp {
            return "Follow-up question about the same finding: \(question)\n\n\(rules)"
        }
        var lines = [
            mode == .fromReviewer
                ? "The reviewer wants to discuss one of the findings from your review."
                : "You are helping the reviewer of \(prURL.absoluteString) discuss one finding from a code "
                    + "review. The pull request is checked out in this directory at the reviewed commit.",
            "",
            "Finding: \(finding.title) (\(finding.severity.rawValue), \(finding.type.rawValue))"
        ]
        if let file = finding.file { lines.append("Location: \(file)\(finding.line.map { ":\($0)" } ?? "")") }
        lines += ["", finding.comment]
        if let suggestion = finding.suggestion, !suggestion.isEmpty {
            lines += ["", "Suggested replacement:", "```", suggestion, "```"]
        }
        if mode == .fresh, !earlierTurns.isEmpty {
            lines += ["", "Earlier in this conversation:"]
            for turn in earlierTurns {
                lines += ["", "Q: \(turn.question)", "A: \(turn.answer ?? "")"]
            }
        }
        lines += ["", "Question: \(question)", "", rules]
        return lines.joined(separator: "\n")
    }
}

enum FindingChatError: LocalizedError {
    case noCheckout

    var errorDescription: String? {
        "Could not check out the reviewed commit. Try again after checking repository access."
    }
}

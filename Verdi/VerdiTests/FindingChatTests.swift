import Foundation
import Testing
@testable import Verdi

@Suite("Finding chat")
struct FindingChatTests {
    private let finding = PRRecommendation(file: "A.swift", line: 12, type: .bug, severity: .warning,
                                           title: "Force unwrap", comment: "The cache may be nil.")
    private let prURL = URL(string: "https://github.com/o/r/pull/7")!

    private func pack(provider: PRReviewProviderType = .claudeCode,
                      directory: String? = "/work/slot-1") -> ReviewContextPack {
        ReviewContextPack(
            prNumber: "7", repoPath: "o/r", prURL: prURL, prTitle: "T", providerType: provider,
            headSha: "abc", baseBranch: "main", mergeBaseSha: "base", changedFiles: ["A.swift"],
            tier: nil, planSummary: nil,
            agents: [ReviewAgentContext(label: "Bugs & Logic", leadArea: .bugs, model: "opus",
                                        sessionId: "reviewer-session", summary: "")],
            createdAt: reviewedAt, workingDirectory: directory
        )
    }

    private let reviewedAt = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("A first question copies the reviewer's session from its directory, with the reviewer's model")
    func firstQuestionForksReviewer() {
        let plan = FindingChatCenter.sessionPlan(chat: FindingChat(recommendationId: finding.id), pack: pack(),
                                                 finding: finding, providerType: .claudeCode,
                                                 now: reviewedAt.addingTimeInterval(60),
                                                 directoryExists: { _ in true })
        #expect(plan.operation == .fork(sessionId: "reviewer-session"))
        #expect(plan.directory?.path == "/work/slot-1")
        #expect(plan.model == "opus")
    }

    @Test("A chat under way resumes its own session, not the reviewer's")
    func laterQuestionResumesChat() {
        var chat = FindingChat(recommendationId: finding.id)
        chat.sessionId = "chat-session"
        chat.providerType = .claudeCode
        chat.workingDirectory = "/work/slot-2"
        chat.model = "sonnet"
        chat.updatedAt = reviewedAt.addingTimeInterval(600)
        let plan = FindingChatCenter.sessionPlan(chat: chat, pack: pack(), finding: finding,
                                                 providerType: .claudeCode, now: reviewedAt.addingTimeInterval(660),
                                                 directoryExists: { _ in true })
        #expect(plan.operation == .resume(sessionId: "chat-session"))
        #expect(plan.directory?.path == "/work/slot-2")
    }

    @Test("A session idle past the cache window is not continued; a fresh one uses the verification model")
    func idleSessionsStartAfresh() {
        let window = FindingChatCenter.warmSessionWindow
        let coldReviewer = FindingChatCenter.sessionPlan(chat: FindingChat(recommendationId: finding.id),
                                                         pack: pack(), finding: finding, providerType: .claudeCode,
                                                         now: reviewedAt.addingTimeInterval(window + 1),
                                                         directoryExists: { _ in true })
        #expect(coldReviewer.operation == .review)
        #expect(coldReviewer.model == nil)
        #expect(coldReviewer.directory?.path == "/work/slot-1")

        var chat = FindingChat(recommendationId: finding.id)
        chat.sessionId = "chat-session"
        chat.providerType = .claudeCode
        chat.workingDirectory = "/work/slot-2"
        chat.model = "opus"
        chat.updatedAt = reviewedAt
        let coldChat = FindingChatCenter.sessionPlan(chat: chat, pack: pack(), finding: finding,
                                                     providerType: .claudeCode,
                                                     now: reviewedAt.addingTimeInterval(3 * 60 * 60),
                                                     directoryExists: { _ in true })
        #expect(coldChat.operation == .review)
        #expect(coldChat.model == nil)
    }

    @Test("Without a session or its directory, or with another provider, the question starts afresh")
    func freshWhenNothingToResume() {
        let gone = FindingChatCenter.sessionPlan(chat: FindingChat(recommendationId: finding.id), pack: pack(),
                                                 finding: finding, providerType: .claudeCode,
                                                 directoryExists: { _ in false })
        #expect(gone.operation == .review)
        let otherProvider = FindingChatCenter.sessionPlan(chat: FindingChat(recommendationId: finding.id),
                                                          pack: pack(provider: .codex), finding: finding,
                                                          providerType: .claudeCode, directoryExists: { _ in true })
        #expect(otherProvider.operation == .review)
        let noPack = FindingChatCenter.sessionPlan(chat: FindingChat(recommendationId: finding.id), pack: nil,
                                                   finding: finding, providerType: .claudeCode)
        #expect(noPack.operation == .review)
    }

    @Test("Prompts carry what the session has not seen: nothing for a follow-up, everything when fresh")
    func prompts() {
        var earlier = FindingChatTurn(question: "Is it reachable?")
        earlier.answer = "Yes, on cold start."

        let followUp = FindingChatCenter.prompt(question: "What fix?", finding: finding, prURL: prURL,
                                                mode: .followUp, earlierTurns: [earlier])
        #expect(followUp.hasPrefix("Follow-up question about the same finding: What fix?"))
        #expect(!followUp.contains("Force unwrap"))

        let fromReviewer = FindingChatCenter.prompt(question: "What fix?", finding: finding, prURL: prURL,
                                                    mode: .fromReviewer, earlierTurns: [])
        #expect(fromReviewer.contains("one of the findings from your review"))
        #expect(fromReviewer.contains("Finding: Force unwrap") && fromReviewer.contains("Location: A.swift:12"))

        let fresh = FindingChatCenter.prompt(question: "What fix?", finding: finding, prURL: prURL,
                                             mode: .fresh, earlierTurns: [earlier])
        #expect(fresh.contains(prURL.absoluteString))
        #expect(fresh.contains("Q: Is it reachable?") && fresh.contains("A: Yes, on cold start."))
        #expect(fresh.hasSuffix("do not edit files, run builds or post anything to GitHub."))
    }

    @Test("Claude copies the session for a fork; Codex, which cannot, resumes it")
    func forkArguments() {
        let context = ReviewAgentContextSettings.configuration()
        let claude = ClaudeCodeProvider().buildForkArguments(sessionId: "s1", prompt: "q", model: nil, effort: nil,
                                                             agentContext: context)
        #expect(claude.suffix(3) == ["--resume", "s1", "--fork-session"])
        let codex = CodexProvider()
        #expect(codex.buildForkArguments(sessionId: "s1", prompt: "q", model: nil, effort: nil, agentContext: context)
                == codex.buildResumeArguments(sessionId: "s1", prompt: "q", model: nil, effort: nil,
                                              agentContext: context))
    }

    @Test("A chat's cost is the sum of its answers")
    func chatUsage() {
        var chat = FindingChat(recommendationId: finding.id)
        for cost in [0.10, 0.05] {
            var turn = FindingChatTurn(question: "q")
            turn.answer = "a"
            turn.usage = ReviewUsage(costUSD: cost, turns: 1)
            chat.turns.append(turn)
        }
        chat.turns.append(FindingChatTurn(question: "pending"))
        #expect(abs((chat.usage?.costUSD ?? 0) - 0.15) < 0.0001)
        #expect(chat.answeredCount == 2)
    }

    @Test("Saved chats merge by finding, the newer copy wins, and they load back")
    @MainActor
    func archiveRoundTrip() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "finding-chats-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = FindingChat.url(forReviewFile: directory.appending(path: "pr-7.md"))
        #expect(url.lastPathComponent == "pr-7.chats.json")

        var first = FindingChat(recommendationId: UUID(), updatedAt: Date(timeIntervalSince1970: 100))
        first.turns = [FindingChatTurn(question: "one")]
        let other = FindingChat(recommendationId: UUID(), updatedAt: Date(timeIntervalSince1970: 100))
        try await FindingChatArchive.shared.save(first, to: url)
        try await FindingChatArchive.shared.save(other, to: url)
        var stale = first
        stale.turns = []
        stale.updatedAt = Date(timeIntervalSince1970: 50)
        try await FindingChatArchive.shared.save(stale, to: url)

        let saved = try FindingChat.loadList(from: Data(contentsOf: url))
        #expect(Set(saved.map(\.recommendationId)) == [first.recommendationId, other.recommendationId])
        let kept = saved.first { $0.recommendationId == first.recommendationId }
        #expect(kept?.turns.count == 1, "an older copy never replaces a newer one")
    }
}

@Suite("Review cost breakdown")
struct ReviewCostBreakdownTests {
    private func run(_ findings: [UUID], cost: Double) -> VerificationRunRecord {
        VerificationRunRecord(
            id: UUID(), reviewID: UUID(), repoPath: "o/r", prNumber: "7", reviewedSHA: nil, mergeBaseSHA: nil,
            providerType: .claudeCode, findingIDs: findings, findingTitles: [], isBundled: findings.count > 1,
            resumedSession: false, modelLabel: "", sessionID: nil, startedAt: Date(), finishedAt: Date(),
            updatedAt: Date(), outcome: .completed, toolCalls: nil, requestedToolBudget: nil,
            usage: ReviewUsage(costUSD: cost), activity: [], results: []
        )
    }

    @Test("Checks and chats are added on top of the review, re-runs and older investigations included")
    func breakdown() {
        let checked = UUID(), older = UUID()
        let unrecorded = FindingInvestigation(recommendationId: older, verdict: .confirmed, summary: "", evidence: "",
                                              fix: nil, usage: ReviewUsage(costUSD: 0.20), sessionId: nil, model: "",
                                              resumedSession: false, createdAt: Date())
        let recorded = FindingInvestigation(recommendationId: checked, verdict: .refuted, summary: "", evidence: "",
                                            fix: nil, usage: ReviewUsage(costUSD: 0.30), sessionId: nil, model: "",
                                            resumedSession: false, createdAt: Date())
        var chat = FindingChat(recommendationId: checked)
        var turn = FindingChatTurn(question: "q")
        turn.answer = "a"
        turn.usage = ReviewUsage(costUSD: 0.05)
        chat.turns = [turn]

        let breakdown = ReviewCostBreakdown.make(
            review: ReviewUsage(costUSD: 1.10),
            verificationRuns: [run([checked], cost: 0.30), run([checked], cost: 0.12)],
            investigations: [recorded, unrecorded], chats: [chat]
        )
        #expect(abs((breakdown.checks?.costUSD ?? 0) - 0.62) < 0.0001, "two runs, plus the investigation with no run")
        #expect(breakdown.checkRuns == 3)
        #expect(abs((breakdown.chats?.costUSD ?? 0) - 0.05) < 0.0001)
        #expect(breakdown.chatAnswers == 1)
        #expect(abs((breakdown.total?.costUSD ?? 0) - 1.77) < 0.0001)
        #expect(breakdown.hasFollowUpCost)
    }

    @Test("A review with nothing after it shows its own cost alone")
    func reviewOnly() {
        let breakdown = ReviewCostBreakdown.make(review: ReviewUsage(costUSD: 1.10), verificationRuns: [],
                                                 investigations: [], chats: [])
        #expect(!breakdown.hasFollowUpCost)
        #expect(breakdown.total?.costUSD == 1.10)
        #expect(ReviewCostBadge.accessibilityLabel(breakdown).hasPrefix("Review cost"))
    }
}

import Foundation

// MARK: - Options

/// One way to continue a saved review in a terminal
struct ReviewTerminalOption: Identifiable, Hashable, Sendable {
    let providerType: PRReviewProviderType
    /// Saved review session to fork; nil starts a new session from the review results
    let sessionId: String?
    /// Agent that owns the session, such as "Bugs & Logic" or "Single agent"
    let agentLabel: String?

    var id: String { "\(providerType.rawValue)|\(sessionId ?? "new")" }

    var title: String {
        if let agentLabel, sessionId != nil {
            return "Continue \(agentLabel) in \(providerType.displayName)"
        }
        return "New \(providerType.displayName) session from the review"
    }
}

// MARK: - Pure hand-off rules

/// Decides what a terminal session gets: a fork of the review's own session in the directory
/// it ran in, or a new session that starts from the saved review results.
enum ReviewTerminalHandoff {
    /// Saved agents from an earlier review that the context pack carries for reference only
    static let previousAgentPrefix = "Previous · "
    /// Upper bound for the review text inside the opening prompt
    static let maxReviewCharacters = 100_000

    /// Menu order: the review provider's saved sessions first, then a new session per CLI.
    /// The first option is the default for a plain click.
    static func options(pack: ReviewContextPack?, available: [PRReviewProviderType]) -> [ReviewTerminalOption] {
        var options: [ReviewTerminalOption] = []
        if let pack, let reviewProvider = pack.providerType, available.contains(reviewProvider), pack.workingDirectory != nil {
            for agent in pack.agents where !agent.label.hasPrefix(previousAgentPrefix) {
                guard let sessionId = agent.sessionId else { continue }
                options.append(ReviewTerminalOption(providerType: reviewProvider, sessionId: sessionId, agentLabel: agent.label))
            }
        }
        // The review's own provider first, so its new session sits next to its forks
        let ordered = available.filter { $0 == pack?.providerType } + available.filter { $0 != pack?.providerType }
        options += ordered.map { ReviewTerminalOption(providerType: $0, sessionId: nil, agentLabel: nil) }
        return options
    }

    /// A saved session can be forked only by the CLI that wrote it, from the directory it ran in
    static func canFork(_ option: ReviewTerminalOption, pack: ReviewContextPack?, checkout: URL) -> Bool {
        guard option.sessionId != nil, let pack, pack.providerType == option.providerType,
              let directory = pack.workingDirectory else { return false }
        return ReviewWorktreePool.samePath(directory, checkout)
    }

    /// Effort levels the CLI's `--effort` takes
    static let cliEffortLevels: Set<String> = ["low", "medium", "high", "xhigh", "max"]

    /// The model and effort a terminal session continues with: the forked agent's model from the
    /// context pack, matched by session, and the review's effort when it is a level the CLI takes.
    /// A new session from the review results keeps the CLI's defaults.
    static func continuation(for option: ReviewTerminalOption, forks: Bool, pack: ReviewContextPack?,
                             recordedEffort: String?) -> (model: String?, effort: String?) {
        guard forks, let sessionId = option.sessionId else { return (nil, nil) }
        let model = pack?.agents.first { $0.sessionId == sessionId }?.model
        let effort = recordedEffort.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .flatMap { cliEffortLevels.contains($0) ? $0 : nil }
        return ((model?.isEmpty ?? true) ? nil : model, effort)
    }

    /// Why a requested fork became a new session, shown next to the review
    static func fallbackNotice(for option: ReviewTerminalOption) -> String {
        "The review's original worktree was busy, so \(option.providerType.displayName) starts a new session from the review results instead of continuing \(option.agentLabel ?? "the reviewer")."
    }

    /// Opening prompt for a new session: where it is, what was reviewed and what was found
    static func seedPrompt(
        review: ReviewedPR,
        reviewedSha: String,
        mergeBase: String?,
        baseBranch: String?,
        stagedContextFolder: Bool,
        agentSummary: String,
        reviewText: String,
        reviewFile: URL
    ) -> String {
        var sections = [
            "I used Verdi to review GitHub pull request #\(review.prNumber) in \(review.repoPath): \(review.prTitle)\n\(review.prURL.absoluteString)"
        ]
        var checkout = "This folder is a git worktree with the reviewed commit \(reviewedSha) checked out (detached HEAD)."
        if let mergeBase, !mergeBase.isEmpty {
            checkout += " The merge base with \(baseBranch.map { "origin/\($0)" } ?? "the base branch") is \(mergeBase)."
        }
        sections.append(checkout)
        if stagedContextFolder {
            sections.append("Verdi saved the PR context in \(ReviewWorktreePool.contextFolderName)/: pr.json (metadata), pr.diff (the reviewed diff) and changed-files.txt.")
        }
        if !agentSummary.isEmpty {
            sections.append("What the reviewing agents learned:\n\(agentSummary)")
        }
        let cleaned = ContextSummaryParser.strip(from: reviewText)
        if cleaned.count > maxReviewCharacters {
            sections.append("The review (shortened; the full text is in \(reviewFile.path)):\n\(cleaned.prefix(maxReviewCharacters))")
        } else if !cleaned.isEmpty {
            sections.append("The review:\n\(cleaned)")
        } else {
            sections.append("The review is saved in \(reviewFile.path).")
        }
        sections.append("Read the review, then wait for my questions. Do not change files, commit, push or post to GitHub until I ask.")
        return sections.joined(separator: "\n\n")
    }

    /// Shell lines that move the slot's lock to the terminal script and release it when the
    /// script exits. See `ReviewWorktreePool.handOff`.
    static func lockLines(git: URL, clonePath: String, slotPath: URL, prNumber: String) -> (setup: [String], cleanup: [String]) {
        let git = TerminalScript.quote(git.path)
        let clone = TerminalScript.quote(clonePath)
        let slot = TerminalScript.quote(slotPath.path)
        let warning = TerminalScript.quote("Verdi: could not lock the worktree, so a new review may reuse this folder.")
        return (
            setup: [
                "\(git) -C \(clone) worktree unlock \(slot) >/dev/null 2>&1",
                "\(git) -C \(clone) worktree lock --reason \(WorktreeLockReason.shellExpression(prNumber: prNumber)) \(slot) >/dev/null 2>&1 || print -r -- \(warning)"
            ],
            cleanup: ["\(git) -C \(clone) worktree unlock \(slot) >/dev/null 2>&1"]
        )
    }
}

// MARK: - Changed instruction files

/// What the person is asked before a session opens in a checkout whose instruction files the
/// PR changes. A terminal session has none of a review's limits, so the PR's own instructions
/// would direct an agent that can write files and run commands.
struct ReviewTerminalInstructionPrompt: Equatable, Sendable {
    enum Choice: Equatable, Sendable {
        case openWithoutInstructions, openAnyway, cancel

        var title: String {
            switch self {
            case .openWithoutInstructions: "Open Without Repository Instructions"
            case .openAnyway: "Open Anyway"
            case .cancel: "Cancel"
            }
        }
    }

    static let maxListedFiles = 5

    var title: String
    var message: String
    /// In button order
    var choices: [Choice]
    /// The choice that Return takes; nil when every way forward loads the changed files
    var defaultChoice: Choice?

    /// Nil when the PR leaves the instruction files alone. `changedFiles` is nil when that could
    /// not be told, which asks as well.
    static func make(changedFiles: [String]?, providerName: String, canSkipInstructions: Bool) -> Self? {
        if changedFiles?.isEmpty == true { return nil }
        var paragraphs: [String] = []
        let title: String
        if let changedFiles {
            title = "This pull request changes instruction files"
            var lines = changedFiles.prefix(maxListedFiles).map { "• \($0)" }
            if changedFiles.count > maxListedFiles { lines.append("and \(changedFiles.count - maxListedFiles) more") }
            paragraphs.append("This pull request changes files that instruct the agent:\n" + lines.joined(separator: "\n"))
        } else {
            title = "Verdi could not check the instruction files"
            paragraphs.append("Verdi could not compare the checkout with the merge base. This pull request may "
                + "change files that instruct the agent: CLAUDE.md, AGENTS.md, files under .claude and files that they import.")
        }
        let risk = "The author of the pull request can use them to direct the session, which runs with your own permissions."
        if canSkipInstructions {
            paragraphs.append("\(risk) \(providerName) can open without the instruction files of the repository.")
            return Self(title: title, message: paragraphs.joined(separator: "\n\n"),
                        choices: [.openWithoutInstructions, .openAnyway, .cancel], defaultChoice: .openWithoutInstructions)
        }
        paragraphs.append("\(providerName) always reads instruction files from the checkout, so it will read "
            + "\(changedFiles == nil ? "them" : "the changed files"). \(risk)")
        return Self(title: title, message: paragraphs.joined(separator: "\n\n"),
                    choices: [.openAnyway, .cancel], defaultChoice: nil)
    }

    /// What to do with an answer: nil cancels, otherwise whether the session loads the
    /// checkout's instruction files. An answer that was not offered cancels.
    func loadsRepositoryInstructions(after choice: Choice) -> Bool? {
        guard choices.contains(choice) else { return nil }
        switch choice {
        case .openWithoutInstructions: return false
        case .openAnyway: return true
        case .cancel: return nil
        }
    }
}

// MARK: - Center

/// Opens terminal sessions for saved reviews. App-owned, so preparing the checkout finishes
/// even when the review view closes.
@MainActor
@Observable
final class ReviewTerminalCenter {
    static let shared = ReviewTerminalCenter()

    struct Message: Equatable, Sendable {
        var text: String
        var isError: Bool
    }

    /// Everything that touches the system, injectable for tests
    struct Dependencies {
        /// CLI path for a provider that supports interactive sessions; nil when unavailable
        var executable: @MainActor (PRReviewProviderType) -> URL?
        /// Nil with `loadsRepositoryInstructions` false when the CLI cannot leave them out
        var interactiveArguments: @MainActor (PRReviewProviderType, _ sessionId: String?, _ model: String?, _ effort: String?,
                                              _ loadsRepositoryInstructions: Bool) -> [String]?
        /// Non-secret provider configuration for the repository, such as `CLAUDE_CONFIG_DIR`
        var environment: @MainActor (PRReviewProviderType, _ repoPath: String) -> [String: String]
        var useWorktrees: @MainActor () -> Bool
        var localClone: @Sendable (_ repoPath: String) async -> ResolvedClone?
        var git: @Sendable () -> URL?
        var acquire: @Sendable (_ clonePath: String, _ repoPath: String, PRCheckoutTarget, _ preferredPath: URL?) async throws -> ReviewWorktreeLease?
        var handOff: @Sendable (ReviewWorktreeLease) async -> Void
        var release: @Sendable (ReviewWorktreeLease, _ clonePath: String) async -> Void
        var opener: any TerminalOpening
        var newPromptFile: @Sendable () -> URL
        /// Instruction files the checkout's commit changes since the merge base; nil when unknown
        var changedInstructionFiles: @Sendable (_ checkout: URL, _ mergeBase: String?) async -> [String]?
        var confirmInstructions: @MainActor (ReviewTerminalInstructionPrompt) async -> ReviewTerminalInstructionPrompt.Choice
    }

    private(set) var preparing: Set<UUID> = []
    var messages: [UUID: Message] = [:]
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private let dependencies: Dependencies

    init(dependencies: Dependencies = .live) {
        self.dependencies = dependencies
    }

    /// CLIs that can open an interactive session, as of the last `refreshAvailableProviders()`
    private(set) var availableProviders: [PRReviewProviderType] = []
    private var checkedProviders = false

    /// Look for the CLIs again. Views call it when they appear, so rendering never searches the disk.
    func refreshAvailableProviders() {
        checkedProviders = true
        let found = PRReviewProviderType.allCases.filter { dependencies.executable($0) != nil }
        if found != availableProviders { availableProviders = found }
    }

    func options(for pack: ReviewContextPack?) -> [ReviewTerminalOption] {
        ReviewTerminalHandoff.options(pack: pack, available: availableProviders)
    }

    /// Why the action cannot run for this review, nil when it can
    func unavailableReason(for review: ReviewedPR, pack: ReviewContextPack?) -> String? {
        if checkedProviders, availableProviders.isEmpty { return "Install Claude Code or Codex to continue a review in Terminal." }
        if !dependencies.useWorktrees() { return "Turn on local worktrees in Review settings to continue a review in Terminal." }
        if (review.commitSha ?? pack?.headSha)?.isEmpty ?? true {
            return "This review has no saved commit. Run a new review first."
        }
        return nil
    }

    func isPreparing(_ review: ReviewedPR) -> Bool { preparing.contains(review.id) }

    /// Check out the reviewed commit and open the CLI in a terminal. A second request for the
    /// same review while one is preparing is ignored.
    func start(_ option: ReviewTerminalOption, review: ReviewedPR, store: ReviewedPRStore) {
        guard !preparing.contains(review.id) else { return }
        preparing.insert(review.id)
        messages[review.id] = nil
        tasks[review.id] = Task { [weak self] in
            await self?.run(option, review: review, store: store)
        }
    }

    /// The task that prepares a review's terminal session, for tests that wait for it
    func task(for review: ReviewedPR) -> Task<Void, Never>? { tasks[review.id] }

    private func run(_ option: ReviewTerminalOption, review: ReviewedPR, store: ReviewedPRStore) async {
        defer {
            preparing.remove(review.id)
            tasks[review.id] = nil
        }
        do {
            messages[review.id] = try await open(option, review: review, store: store).map { Message(text: $0, isError: false) }
        } catch {
            messages[review.id] = Message(text: error.localizedDescription, isError: true)
        }
    }

    /// Returns a notice to show when the session is not what the user picked
    private func open(_ option: ReviewTerminalOption, review: ReviewedPR, store: ReviewedPRStore) async throws -> String? {
        guard let executable = dependencies.executable(option.providerType) else {
            throw ReviewTerminalError.cliNotFound(option.providerType.displayName)
        }
        guard dependencies.useWorktrees() else { throw ReviewTerminalError.worktreesOff }
        guard let git = dependencies.git() else { throw ReviewTerminalError.gitNotFound }
        let pack = store.contextPack(for: review)
        guard let reviewedSha = review.commitSha ?? pack?.headSha, !reviewedSha.isEmpty else {
            throw ReviewTerminalError.noSavedCommit
        }
        guard let clone = await dependencies.localClone(review.repoPath) else {
            throw ReviewTerminalError.noLocalClone(review.repoPath)
        }
        let clonePath = clone.path.path
        let target = PRCheckoutTarget(prNumber: review.prNumber, headSha: reviewedSha,
                                      headBranch: "reviewed-\(reviewedSha.prefix(7))", baseBranch: pack?.baseBranch ?? "")
        let preferred = pack?.workingDirectory.map { URL(fileURLWithPath: $0) }
        guard let lease = try await dependencies.acquire(clonePath, review.repoPath, target, preferred) else {
            throw ReviewTerminalError.allSlotsBusy
        }

        do {
            var loadsInstructions = true
            let changed = await dependencies.changedInstructionFiles(lease.path, pack?.mergeBaseSha ?? lease.mergeBaseSha)
            let canSkip = dependencies.interactiveArguments(option.providerType, nil, nil, nil, false) != nil
            if let prompt = ReviewTerminalInstructionPrompt.make(
                changedFiles: changed, providerName: option.providerType.displayName, canSkipInstructions: canSkip) {
                guard let loads = prompt.loadsRepositoryInstructions(after: await dependencies.confirmInstructions(prompt)) else {
                    await dependencies.release(lease, clonePath)
                    return nil
                }
                loadsInstructions = loads
            }
            let forks = ReviewTerminalHandoff.canFork(option, pack: pack, checkout: lease.path)
            let staged = await Self.stageContext(in: lease, review: review, pack: pack, clonePath: clonePath)
            var prompt: String?
            if !forks {
                let reviewFile = store.reviewFilePath(for: review)
                let reviewText = await Self.readText(reviewFile)
                prompt = ReviewTerminalHandoff.seedPrompt(
                    review: review, reviewedSha: reviewedSha, mergeBase: pack?.mergeBaseSha ?? lease.mergeBaseSha,
                    baseBranch: pack?.baseBranch, stagedContextFolder: staged,
                    agentSummary: pack?.combinedSummary ?? "", reviewText: reviewText, reviewFile: reviewFile
                )
            }
            let continuation = ReviewTerminalHandoff.continuation(for: option, forks: forks, pack: pack,
                                                                  recordedEffort: review.effort?.configuredEffort)
            guard let arguments = dependencies.interactiveArguments(option.providerType, forks ? option.sessionId : nil,
                                                                    continuation.model, continuation.effort,
                                                                    loadsInstructions) else {
                throw ReviewTerminalError.cliNotFound(option.providerType.displayName)
            }
            let lock = ReviewTerminalHandoff.lockLines(git: git, clonePath: clonePath, slotPath: lease.path, prNumber: review.prNumber)
            let script = TerminalScript(
                directory: lease.path.path,
                executable: executable.path,
                arguments: arguments,
                environment: dependencies.environment(option.providerType, review.repoPath),
                promptFile: prompt == nil ? nil : dependencies.newPromptFile(),
                setup: lock.setup,
                cleanup: lock.cleanup
            )
            // Hand off first: once the terminal starts, its script may unlock the slot at any time.
            await dependencies.handOff(lease)
            try dependencies.opener.open(script, prompt: prompt)
            return option.sessionId != nil && !forks ? ReviewTerminalHandoff.fallbackNotice(for: option) : nil
        } catch {
            await dependencies.release(lease, clonePath)
            throw error
        }
    }

    /// Rewrite `.verdi/` for the reviewed commit; the slot may have held another PR since.
    /// Returns false when the context could not be written; the session still opens.
    private nonisolated static func stageContext(in lease: ReviewWorktreeLease, review: ReviewedPR,
                                                 pack: ReviewContextPack?, clonePath: String) async -> Bool {
        guard let mergeBase = pack?.mergeBaseSha ?? lease.mergeBaseSha, !mergeBase.isEmpty,
              let diff = try? await ReviewWorktreePool.gitAsync(["diff", "\(mergeBase)...\(lease.headSha)"],
                                                                in: URL(fileURLWithPath: clonePath)) else {
            return false
        }
        let changedFiles = DeltaDiff.changedFiles(in: diff)
        let metadata: [String: Any] = [
            "number": review.prNumber, "title": review.prTitle, "url": review.prURL.absoluteString, "repo": review.repoPath,
            "headSha": lease.headSha, "baseBranch": pack?.baseBranch ?? "", "mergeBase": mergeBase
        ]
        guard let metadataJSON = try? JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys]) else {
            return false
        }
        return (try? ReviewWorktreePool.writeContextFiles(to: lease.contextDirectory, metadataJSON: metadataJSON,
                                                         diff: diff, changedFiles: changedFiles)) != nil
    }

    private nonisolated static func readText(_ url: URL) async -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }
}

extension ReviewTerminalCenter.Dependencies {
    @MainActor static var live: Self {
        Self(
            executable: { type in
                let provider = PRReviewProviderRegistry.make(type: type)
                guard provider.capabilities.contains(.interactiveTerminal) else { return nil }
                return provider.cliExecutablePath
            },
            interactiveArguments: { type, sessionId, model, effort, loadsRepositoryInstructions in
                let provider = PRReviewProviderRegistry.make(type: type) as? any CLIReviewProvider
                let model = ReviewModelIDMap.resolved(model, provider: type)
                return loadsRepositoryInstructions
                    ? provider?.buildInteractiveArguments(forkingSessionId: sessionId, model: model, effort: effort)
                    : provider?.buildInteractiveArgumentsWithoutRepositoryInstructions(
                        forkingSessionId: sessionId, model: model, effort: effort)
            },
            environment: { type, repoPath in
                // Only configuration folders, so the CLI finds the review's saved sessions.
                // Credentials and GitHub tokens never go into the script.
                var environment: [String: String] = [:]
                switch type {
                case .claudeCode: ClaudeConfigSettings.apply(forRepoPath: repoPath, to: &environment)
                case .codex: CodexConfigSettings.apply(forRepoPath: repoPath, to: &environment)
                case .custom: break
                }
                return environment.filter { ["CLAUDE_CONFIG_DIR", "CODEX_HOME"].contains($0.key) }
            },
            useWorktrees: { ReviewWorktreeSettings.useWorktrees },
            localClone: { repoPath in
                guard let repository = await ConfigurationStore.shared.repository(forPath: repoPath) else { return nil }
                return LocalCloneLocator.resolve(for: repository)
            },
            git: { ExecutableFinder.find("git") },
            acquire: { clonePath, repoPath, target, preferredPath in
                try await ReviewWorktreePool.shared.acquire(clonePath: clonePath, repoPath: repoPath, target: target,
                                                            preferredPath: preferredPath)
            },
            handOff: { lease in await ReviewWorktreePool.shared.handOff(lease) },
            release: { lease, clonePath in await ReviewWorktreePool.shared.release(lease, clonePath: clonePath) },
            opener: SystemTerminalOpener(),
            newPromptFile: { SystemTerminalOpener.newPromptFile() },
            changedInstructionFiles: { checkout, mergeBase in
                await ReviewContextPreparation.changedInstructionFiles(inCheckout: checkout, mergeBase: mergeBase)
            },
            confirmInstructions: { await ReviewTerminalInstructionAlert.present($0) }
        )
    }
}

enum ReviewTerminalError: LocalizedError, Equatable {
    case cliNotFound(String)
    case worktreesOff
    case gitNotFound
    case noSavedCommit
    case noLocalClone(String)
    case allSlotsBusy

    var errorDescription: String? {
        switch self {
        case .cliNotFound(let name): "\(name) was not found. Install it or add it to PATH."
        case .worktreesOff: "Turn on local worktrees in Review settings to continue a review in Terminal."
        case .gitNotFound: "git was not found."
        case .noSavedCommit: "This review has no saved commit. Run a new review first."
        case .noLocalClone(let repoPath): "Verdi found no local clone of \(repoPath). Add one in Settings → Repositories."
        case .allSlotsBusy: "All \(ReviewWorktreePool.maxSlotsPerRepository) worktree slots are busy. Try again when a review or terminal session ends."
        }
    }
}

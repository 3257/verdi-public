import AppKit

/// `results`, `wait`, `stop`, `open`, `repos remove|set` and `watcher`: reads of the app's
/// stores and the same controls its windows offer. None of them writes to GitHub.
extension CLICommandHandler {
    func control(_ request: CLIRequest) async -> CLIResponse {
        switch request.command {
        case .results: await results(request)
        case .wait: reviewStates(request)
        case .stop: stop(request)
        case .open: open(request)
        case .doctor: CLIResponse(succeeded: true, doctor: await dependencies.doctor())
        case .reposRemove: removeRepository(request)
        case .reposSet: setRepository(request)
        case .watcher: await watcher(request)
        case .version, .review, .prs, .reposList, .reposAdd, .status, .post, .approve, .comment, .skip:
            .failure("Not a control command")
        }
    }

    // MARK: - Pull request names

    /// A pull request named by URL or `owner/repo#123`, with the configured spelling of its
    /// repository when it is configured
    func pullRequestLink(_ text: String) -> PullRequestLink? {
        guard let link = PullRequestLink(text) else { return nil }
        guard let known = dependencies.repositories().first(where: {
            $0.repoPath.caseInsensitiveCompare(link.repoPath) == .orderedSame
        }), known.repoPath != link.repoPath else { return link }
        return PullRequestLink("\(known.repoPath)#\(link.number)") ?? link
    }

    func links(_ request: CLIRequest) -> Result<[PullRequestLink], CLIResponseError> {
        let names = request.pullRequests ?? []
        guard !names.isEmpty else { return .failure(.init("Name a pull request: a URL or owner/repo#123")) }
        var links: [PullRequestLink] = []
        for name in names {
            guard let link = pullRequestLink(name) else {
                return .failure(.init("'\(name)' is not a pull request URL or owner/repo#123"))
            }
            links.append(link)
        }
        return .success(links)
    }

    /// Newest first, as the store keeps them
    func reviews(of link: PullRequestLink) -> [ReviewedPR] {
        dependencies.reviews().filter {
            $0.prNumber == link.number && $0.repoPath.caseInsensitiveCompare(link.repoPath) == .orderedSame
        }
    }

    static func name(_ link: PullRequestLink) -> String { "\(link.repoPath)#\(link.number)" }
    private static func queueId(_ link: PullRequestLink) -> String { "\(link.number)-\(link.repoPath)" }

    // MARK: - results

    func results(_ request: CLIRequest) async -> CLIResponse {
        let links: [PullRequestLink]
        switch self.links(request) {
        case .success(let value): links = value
        case .failure(let error): return .failure(error.message)
        }
        guard links.count == 1, let link = links.first else { return .failure("results takes one pull request") }
        let reviews = reviews(of: link)
        guard let latest = reviews.first else { return .failure("\(Self.name(link)) has no review in Verdi") }

        let posted = Set(latest.postedRecommendationIds)
        let dismissed = Set(latest.rejectedRecommendationIds ?? [])
        let findings = await dependencies.findings(latest).map { finding in
            let id = finding.id.uuidString
            let state: CLIFinding.State = if finding.isApplied || posted.contains(id) {
                .posted
            } else if dismissed.contains(id) {
                .dismissed
            } else if finding.isApproved {
                .selected
            } else {
                .open
            }
            return CLIFinding(id: Self.shortId(finding.id), severity: finding.severity.rawValue, file: finding.file,
                              line: finding.line, title: finding.title, body: finding.comment, state: state)
        }
        let shown = request.all == true ? reviews : [latest]
        let records = shown.map { review in
            CLIReviewRecord(id: review.id.uuidString, reviewedAt: review.reviewedAt, commitSha: review.commitSha,
                            title: review.prTitle, postedVerdict: review.postedVerdict)
        }
        return CLIResponse(succeeded: true, results: CLIResults(
            pullRequest: Self.name(link), reviews: records, findings: findings,
            warning: dependencies.contextPack(latest)?.instructionWarningNotice))
    }

    /// The first 8 hexadecimal characters of a finding id, lowercased
    static func shortId(_ id: UUID) -> String {
        String(id.uuidString.lowercased().prefix(8))
    }

    // MARK: - wait

    func reviewStates(_ request: CLIRequest) -> CLIResponse {
        switch links(request) {
        case .success(let links): return CLIResponse(succeeded: true, reviewStates: links.map(reviewState))
        case .failure(let error): return .failure(error.message)
        }
    }

    /// Running beats queued beats the last progress record, so a review queued again after a
    /// failure is not reported as failed
    private func reviewState(_ link: PullRequestLink) -> CLIReviewState {
        let name = Self.name(link)
        let entry = dependencies.queue().first { $0.id.caseInsensitiveCompare(Self.queueId(link)) == .orderedSame }
        if dependencies.isRunning(link.number, link.repoPath) || entry?.status == .inProgress {
            return CLIReviewState(pullRequest: name, state: .running)
        }
        if entry?.status == .pending { return CLIReviewState(pullRequest: name, state: .waiting) }
        let progress = dependencies.reviewsInProgress().first {
            $0.prNumber == link.number && $0.repoPath.caseInsensitiveCompare(link.repoPath) == .orderedSame
        }
        if let progress {
            if progress.wasStopped { return CLIReviewState(pullRequest: name, state: .stopped) }
            if let error = progress.error { return CLIReviewState(pullRequest: name, state: .failed, detail: error) }
            if progress.isComplete { return CLIReviewState(pullRequest: name, state: .completed) }
            return CLIReviewState(pullRequest: name, state: .running)
        }
        if let status = entry?.status, let finished = Self.finishedState(status, name: name) { return finished }
        // Progress records go when the app restarts; a saved review still answers
        if let latest = reviews(of: link).first {
            let date = latest.reviewedAt.formatted(date: .abbreviated, time: .shortened)
            return CLIReviewState(pullRequest: name, state: .completed, detail: "reviewed \(date)")
        }
        return CLIReviewState(pullRequest: name, state: .none, detail: "no review running, queued or saved")
    }

    private static func finishedState(_ status: BatchReviewStatus, name: String) -> CLIReviewState? {
        switch status {
        case .completed: CLIReviewState(pullRequest: name, state: .completed)
        case .failed(let reason): CLIReviewState(pullRequest: name, state: .failed, detail: reason)
        case .skipped(let reason): CLIReviewState(pullRequest: name, state: .skipped, detail: reason)
        case .pending, .inProgress: nil
        }
    }

    // MARK: - stop

    func stop(_ request: CLIRequest) -> CLIResponse {
        if request.queue == true {
            let active = dependencies.queue().filter { !$0.status.isFinished }.count
            dependencies.cancelQueue()
            return CLIResponse(succeeded: true, message: active == 0 ? "The batch queue is empty."
                               : "Stopped the batch queue: \(active) review(s) stopped or removed.")
        }
        let links: [PullRequestLink]
        switch self.links(request) {
        case .success(let value): links = value
        case .failure(let error): return .failure(error.message)
        }
        var lines: [String] = []
        var missing: [String] = []
        for link in links {
            let entry = dependencies.queue().first { $0.id.caseInsensitiveCompare(Self.queueId(link)) == .orderedSame }
            if entry?.status == .pending, let entry {
                dependencies.removeWaiting(entry.id)
                lines.append("Removed \(Self.name(link)) from the queue.")
            } else if entry?.status == .inProgress, let entry {
                dependencies.stopQueued(entry.id)
                lines.append("Stopped the review of \(Self.name(link)).")
            } else if dependencies.isRunning(link.number, link.repoPath) {
                dependencies.stopReview(link.number, link.repoPath)
                lines.append("Stopped the review of \(Self.name(link)).")
            } else {
                missing.append(Self.name(link))
            }
        }
        guard missing.isEmpty else {
            let done = lines.isEmpty ? "" : lines.joined(separator: " ") + " "
            return .failure(done + "No review of \(missing.joined(separator: ", ")) is running or waiting.")
        }
        return CLIResponse(succeeded: true, message: lines.joined(separator: "\n"))
    }

    // MARK: - open

    func open(_ request: CLIRequest) -> CLIResponse {
        switch links(request) {
        case .success(let links):
            guard links.count == 1, let link = links.first else { return .failure("open takes one pull request") }
            let latest = reviews(of: link).first
            dependencies.openPullRequest(link, latest)
            return CLIResponse(succeeded: true, message: latest == nil
                               ? "\(Self.name(link)) has no review; opened it on GitHub."
                               : "Showing the review of \(Self.name(link)) in Verdi.")
        case .failure(let error):
            return .failure(error.message)
        }
    }

    // MARK: - repos remove, repos set

    private func configured(_ request: CLIRequest) -> Result<ConfiguredRepository, CLIResponseError> {
        let wanted = request.repo?.trimmingCharacters(in: .whitespaces) ?? ""
        guard let repoPath = Self.repositoryPath(wanted) else {
            return .failure(.init("'\(wanted)' is not owner/repo or a GitHub repository URL"))
        }
        guard let repository = ConfigurationStore.duplicate(of: repoPath, excluding: nil,
                                                            in: dependencies.repositories()) else {
            return .failure(.init("\(repoPath) is not configured. Add it with `verdi repos add \(repoPath)`."))
        }
        return .success(repository)
    }

    func removeRepository(_ request: CLIRequest) -> CLIResponse {
        switch configured(request) {
        case .success(let repository):
            guard request.confirm == true else {
                return .failure("This removes \(repository.repoPath) and its settings from Verdi; "
                                + "its reviews stay. Add --confirm to remove it.")
            }
            dependencies.deleteRepository(repository.id)
            return CLIResponse(succeeded: true, message: "Removed \(repository.repoPath).")
        case .failure(let error):
            return .failure(error.message)
        }
    }

    func setRepository(_ request: CLIRequest) -> CLIResponse {
        var repository: ConfiguredRepository
        switch configured(request) {
        case .success(let value): repository = value
        case .failure(let error): return .failure(error.message)
        }
        let wasWatched = repository.isWatched
        if let enabled = request.enabled { repository.isEnabled = enabled }
        if let watch = request.watch { repository.isWatched = watch }
        if let path = request.localPath, let problem = applyClone(path, to: &repository) { return .failure(problem) }
        if let name = request.preset, let problem = applyPreset(name, to: &repository) { return .failure(problem) }
        if let names = request.previousNames, let problem = applyPreviousNames(names, to: &repository) { return .failure(problem) }
        dependencies.updateRepository(repository)
        // As the Settings switch does: reviews the watcher queued for it should not start
        if wasWatched, !repository.isWatched { dependencies.skipWatcherReviews(repository.repoPath) }
        return CLIResponse(succeeded: true, repositories: [cliRepository(repository)])
    }

    /// Nil when the clone was set, else why it was refused
    private func applyClone(_ path: String, to repository: inout ConfiguredRepository) -> String? {
        let expanded = (path as NSString).expandingTildeInPath
        switch dependencies.validateClone(expanded, repository.repoPath) {
        case .valid, .validDifferentOwner:
            repository.localPath = expanded
            return nil
        case .missing: return "No folder at \(expanded)"
        case .notARepository: return "\(expanded) is not a git checkout"
        case .noOriginRemote: return "\(expanded) has no origin remote"
        case .wrongRepository(let origin): return "\(expanded) is a clone of \(origin), not \(repository.repoPath)"
        }
    }

    /// Each name is added in order; `none` empties the list first. Nil when the list was set, else why not.
    private func applyPreviousNames(_ names: [String], to repository: inout ConfiguredRepository) -> String? {
        var kept = repository.previousRepoPaths
        for name in names {
            if name.caseInsensitiveCompare("none") == .orderedSame {
                kept = []
            } else if let path = ConfiguredRepository.repoPathShape(name) {
                kept.append(path)
            } else {
                return "'\(name)' is not an owner/repo name. Use --previous-name OLD/REPO, or none to clear."
            }
        }
        repository.previousRepoPaths = ConfiguredRepository.parsePreviousRepoPaths(kept.joined(separator: "\n"), excluding: repository.repoPath).paths
        return nil
    }

    /// `default` clears the repository's preset. Nil when the preset was set, else why not.
    private func applyPreset(_ name: String, to repository: inout ConfiguredRepository) -> String? {
        if name.caseInsensitiveCompare("default") == .orderedSame {
            repository.defaultPresetId = nil
            return nil
        }
        guard let preset = Self.preset(named: name, in: dependencies.presets()) else {
            let names = dependencies.presets().map(\.name).joined(separator: ", ")
            return "No preset named '\(name)'. Presets: \(names), or default"
        }
        repository.defaultPresetId = preset.id
        return nil
    }

    // MARK: - watcher

    func watcher(_ request: CLIRequest) async -> CLIResponse {
        let action = request.watcherAction ?? .status
        if action != .status { await dependencies.watcherAction(action) }
        return CLIResponse(succeeded: true, watcher: dependencies.watcher())
    }
}

/// A failure message carried through `Result`, which needs an `Error`
struct CLIResponseError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

extension CLICommandHandler.Dependencies {
    /// The app's controls for the commands of `CLICommandHandler+Control`
    @MainActor
    mutating func addLiveControls(reviewedStore: ReviewedPRStore, queue: BatchReviewQueue) {
        findings = { review in
            // An open window's copy has the selections and edits not posted yet
            if let workspace = ReviewWorkspaceRegistry.shared.loadedWorkspace(for: review.id) {
                return workspace.findingState.recommendations
            }
            guard let content = reviewedStore.readReviewContent(review) else { return [] }
            return RecommendationParser.parse(from: content,
                                              scheme: SeveritySchemeSettings.scheme(forRepoPath: review.repoPath))
        }
        contextPack = { reviewedStore.contextPack(for: $0) }
        stopReview = { ReviewProcessRegistry.shared.cancel(prNumber: $0, repoPath: $1) }
        stopQueued = { queue.stop(reviewId: $0) }
        removeWaiting = { queue.removeWaiting(reviewId: $0) }
        cancelQueue = { queue.cancel() }
        openPullRequest = { link, review in
            guard let review else {
                NSWorkspace.shared.open(link.url)
                return
            }
            CLIOpenRoute.show(review)
        }
        doctor = { await CLIDoctor.run() }
        updateRepository = { ConfigurationStore.shared.updateRepository($0) }
        deleteRepository = { ConfigurationStore.shared.deleteRepository(id: $0) }
        skipWatcherReviews = { repoPath in
            let watcher = PRWatcher.shared
            for item in watcher.queued where item.repoPath.caseInsensitiveCompare(repoPath) == .orderedSame {
                watcher.skip(item)
            }
        }
        validateClone = { LocalCloneLocator.validate(clonePath: $0, repoPath: $1) }
        watcher = {
            let watcher = PRWatcher.shared
            return CLIWatcher(isRunning: watcher.isRunning, isPaused: watcher.isPaused,
                              isChecking: watcher.isChecking, lastCheck: watcher.lastCheck,
                              nextCheck: watcher.nextCheck,
                              queued: watcher.queued.map { "\($0.repoPath)#\($0.prNumber)" },
                              problems: watcher.lastCheckProblems)
        }
        watcherAction = { action in
            let watcher = PRWatcher.shared
            switch action {
            case .status: break
            case .pause: watcher.pause()
            case .resume: watcher.resume()
            case .check: await watcher.check()
            }
        }
    }
}

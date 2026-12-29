import Foundation

/// Answers `verdi` requests with the app's own services, the same ones its windows use: pasted
/// links go through the clipboard review plan and the batch queue, repositories through
/// `ConfigurationStore`, pull request lists through the GitHub service the PR browser uses.
@MainActor
final class CLICommandHandler {
    /// What the handler reads and changes. `live` uses the app's shared stores; tests pass doubles.
    struct Dependencies {
        var appInfo: () -> CLIAppInfo
        var repositories: () -> [ConfiguredRepository]
        /// Newest first, as `ReviewedPRStore` keeps them
        var reviews: () -> [ReviewedPR]
        var isRunning: (_ prNumber: String, _ repoPath: String) -> Bool
        var queue: () -> [QueuedReview]
        var reviewsInProgress: () -> [ReviewInProgress]
        var presets: () -> [ReviewPreset]
        var fetchSummary: ClipboardReviewSession.Fetch
        var enqueue: ([QueuedReview]) -> Void
        var listPullRequests: @Sendable (_ repoPath: String, _ query: ParsedQuery) async throws -> [WorkItem]
        var verifyRepository: @Sendable (_ repoPath: String) async throws -> GitHubRepositoryAccess
        var addRepository: (ConfiguredRepository) -> Void
        var isDirectory: (String) -> Bool
        var now: () -> Date
        /// A review's findings, as the app shows them now
        var findings: (ReviewedPR) async -> [PRRecommendation] = { _ in [] }
        var contextPack: (ReviewedPR) -> ReviewContextPack? = { _ in nil }
        /// The Stop button of a running review
        var stopReview: (_ prNumber: String, _ repoPath: String) -> Void = { _, _ in }
        /// Batch queue: stop an entry that runs, drop one that waits, or cancel every entry
        var stopQueued: (_ reviewId: String) -> Void = { _ in }
        var removeWaiting: (_ reviewId: String) -> Void = { _ in }
        var cancelQueue: () -> Void = {}
        /// Shows the pull request in the app: its review when one exists, else its GitHub page
        var openPullRequest: (_ link: PullRequestLink, _ review: ReviewedPR?) -> Void = { _, _ in }
        var doctor: @Sendable () async -> [CLIDoctorCheck] = { [] }
        var updateRepository: (ConfiguredRepository) -> Void = { _ in }
        var deleteRepository: (UUID) -> Void = { _ in }
        /// Drops the watcher's queued reviews of a repository that is no longer watched
        var skipWatcherReviews: (_ repoPath: String) -> Void = { _ in }
        var validateClone: (_ path: String, _ repoPath: String) -> LocalCloneStatus = { _, _ in .missing }
        var watcher: () -> CLIWatcher = { CLIWatcher(isRunning: false, isPaused: false, isChecking: false,
                                                     queued: [], problems: []) }
        var watcherAction: (CLIRequest.WatcherAction) async -> Void = { _ in }
        var posting = Posting()
    }

    /// Reviews being posted now, so a second `verdi post` cannot send one twice
    var postingReviewIds: Set<UUID> = []

    /// Repositories listed at a time by `verdi prs`; each listing is one `gh` call
    nonisolated static let listingWidth = 4

    let dependencies: Dependencies

    init(dependencies: Dependencies) {
        self.dependencies = dependencies
    }

    func handle(_ request: CLIRequest) async -> CLIResponse {
        switch request.command {
        case .version:
            return CLIResponse(succeeded: true, app: dependencies.appInfo())
        case .review:
            return await review(request)
        case .prs:
            return await pullRequests(request)
        case .reposList:
            return CLIResponse(succeeded: true, repositories: dependencies.repositories().map(cliRepository))
        case .reposAdd:
            return await addRepository(request)
        case .status:
            return CLIResponse(succeeded: true, status: status())
        case .results, .wait, .stop, .open, .doctor, .reposRemove, .reposSet, .watcher:
            return await control(request)
        case .post, .approve, .comment:
            return await write(request)
        case .skip: return await skip(request)
        }
    }

    // MARK: - review

    private func review(_ request: CLIRequest) async -> CLIResponse {
        let text = request.text ?? ""
        let links = PullRequestLinkExtractor.links(plainTexts: [text])
        let ignored = PullRequestLinkExtractor.otherHostLinkCount(plainTexts: [text])
        guard !links.isEmpty else {
            return .failure(ignored > 0
                ? "The pull request links are not on github.com, and Verdi reviews github.com only."
                : "No GitHub pull request links found. Use URLs or owner/repo#123.")
        }
        var presetId: UUID?
        if let name = request.preset {
            guard let preset = Self.preset(named: name, in: dependencies.presets()) else {
                let names = dependencies.presets().map(\.name).joined(separator: ", ")
                return .failure("No preset named '\(name)'. Presets: \(names)")
            }
            presetId = preset.id
        }

        let queuedIds = Set(dependencies.queue().filter { !$0.status.isFinished }.map(\.id))
        let candidates = ClipboardReviewPlan.candidates(
            links: links, configured: dependencies.repositories().map(\.repoPath),
            reviews: dependencies.reviews(), isRunning: dependencies.isRunning, queuedIds: queuedIds
        )
        let session = ClipboardReviewSession(candidates: candidates, fetch: dependencies.fetchSummary)
        await session.waitUntilLoaded()
        let again = request.again == true
        if again {
            for candidate in session.candidates {
                switch candidate.status {
                case .reviewed, .upToDate: session.setIncluded(true, for: candidate.id)
                case .new, .running, .queued, .unavailable: break
                }
            }
        }
        let selected = session.selected.map { review in
            var review = review
            review.presetId = presetId
            return review
        }
        if !selected.isEmpty { dependencies.enqueue(selected) }

        let queued = Set(selected.map(\.id))
        let items = session.candidates.map { candidate in
            Self.reviewItem(candidate, queued: queued.contains("\(candidate.link.number)-\(candidate.repoPath)"))
        }
        return CLIResponse(succeeded: true, review: CLIReviewResult(items: items, ignoredLinkCount: ignored))
    }

    // MARK: - prs

    private func pullRequests(_ request: CLIRequest) async -> CLIResponse {
        let configured = dependencies.repositories()
        let repoPaths: [String]
        if let wanted = request.repo?.trimmingCharacters(in: .whitespaces) {
            guard let path = Self.repositoryPath(wanted) else {
                return .failure("'\(wanted)' is not owner/repo")
            }
            // A repository that is not configured can still be listed
            let known = configured.first { $0.repoPath.caseInsensitiveCompare(path) == .orderedSame }
            repoPaths = [known?.repoPath ?? path]
        } else {
            repoPaths = configured.filter(\.isEnabled).map(\.repoPath)
        }

        let now = dependencies.now()
        let allOpen = request.allOpen == true
        // The watcher's query: open pull requests that need the signed-in person
        let query = ParsedQuery(
            source: .github, ticketPrefix: nil,
            dateRange: DateInterval(start: now.addingTimeInterval(-365 * 86_400), end: now),
            state: .open, purpose: "cli", rawQuery: allOpen ? "open" : "needs me",
            involvement: allOpen ? .any : .needsMe
        )
        let listings = await Self.list(repoPaths, query: query, using: dependencies.listPullRequests)

        let reviews = dependencies.reviews()
        let waiting = Set(dependencies.queue().filter { !$0.status.isFinished }.map(\.id))
        let result = repoPaths.map { repoPath in
            switch listings[repoPath] {
            case .success(let items):
                let pullRequests = items.map { item in
                    cliPullRequest(item, repoPath: repoPath, reviews: reviews, waiting: waiting)
                }
                return CLIRepositoryPullRequests(repo: repoPath, error: nil, pullRequests: pullRequests)
            case .failure(let error):
                return CLIRepositoryPullRequests(repo: repoPath, error: error.localizedDescription, pullRequests: [])
            case nil:
                return CLIRepositoryPullRequests(repo: repoPath, error: "not listed", pullRequests: [])
            }
        }
        return CLIResponse(succeeded: true, pullRequests: result)
    }

    private func cliPullRequest(_ item: WorkItem, repoPath: String, reviews: [ReviewedPR],
                                waiting: Set<String>) -> CLIPullRequest {
        let number = item.id.replacing("#", with: "")
        let latest = reviews.first {
            $0.prNumber == number && $0.repoPath.caseInsensitiveCompare(repoPath) == .orderedSame
        }
        let state: CLIPullRequest.ReviewState
        if dependencies.isRunning(number, repoPath) {
            state = .running
        } else if waiting.contains("\(number)-\(repoPath)") {
            state = .waiting
        } else if let latest {
            let moved = item.headSha.map { $0.caseInsensitiveCompare(latest.commitSha ?? "") != .orderedSame } ?? false
            state = moved ? .newCommits : .reviewed
        } else {
            state = .none
        }
        return CLIPullRequest(
            pullRequest: "\(repoPath)#\(number)", number: Int(number) ?? 0, title: item.title, author: item.author,
            url: item.url.absoluteString, isDraft: item.isDraft, updatedAt: item.updatedAt, review: state,
            reviewedAt: latest?.reviewedAt
        )
    }

    // MARK: - repos

    func cliRepository(_ repository: ConfiguredRepository) -> CLIRepository {
        let preset = repository.defaultPresetId.flatMap { id in dependencies.presets().first { $0.id == id } }
        return CLIRepository(
            repo: repository.repoPath, displayName: repository.displayName, isEnabled: repository.isEnabled,
            isWatched: repository.isWatched, localPath: repository.localPath,
            previousNames: repository.previousRepoPaths.isEmpty ? nil : repository.previousRepoPaths,
            defaultPreset: preset?.name,
            provider: repository.reviewProvider?.rawValue
        )
    }

    private func addRepository(_ request: CLIRequest) async -> CLIResponse {
        let wanted = request.repo?.trimmingCharacters(in: .whitespaces) ?? ""
        guard let repoPath = Self.repositoryPath(wanted) else {
            return .failure("'\(wanted)' is not owner/repo or a GitHub repository URL")
        }
        if let existing = ConfigurationStore.duplicate(of: repoPath, excluding: nil, in: dependencies.repositories()) {
            return .failure("\(existing.repoPath) is already configured")
        }
        var localPath: String?
        if let path = request.localPath {
            let expanded = (path as NSString).expandingTildeInPath
            guard dependencies.isDirectory(expanded) else { return .failure("No folder at \(expanded)") }
            localPath = expanded
        }

        let access: GitHubRepositoryAccess
        do {
            access = try await dependencies.verifyRepository(repoPath)
        } catch {
            return .failure("GitHub did not confirm access to \(repoPath): \(error.localizedDescription)")
        }
        // GitHub's own spelling, so later lookups by path match. Checked again: the verification
        // awaited, and the app may have added the repository meanwhile.
        let canonical = Self.repositoryPath(access.nameWithOwner) ?? repoPath
        if let existing = ConfigurationStore.duplicate(of: canonical, excluding: nil, in: dependencies.repositories()) {
            return .failure("\(existing.repoPath) is already configured")
        }
        let parts = canonical.split(separator: "/").map(String.init)
        let repository = ConfiguredRepository(
            displayName: parts[1], owner: parts[0], repoName: parts[1],
            isWatched: request.watch == true, localPath: localPath
        )
        dependencies.addRepository(repository)
        return CLIResponse(succeeded: true, repositories: [cliRepository(repository)])
    }

    // MARK: - status

    private func status() -> CLIStatus {
        let running = dependencies.reviewsInProgress()
            .filter { !$0.isComplete && $0.error == nil }
            .sorted { $0.startedAt < $1.startedAt }
            .map { progress in
                CLIRunningReview(pullRequest: "\(progress.repoPath)#\(progress.prNumber)", title: progress.prTitle,
                                 phase: progress.phase.label, startedAt: progress.startedAt,
                                 toolCalls: progress.toolCallCount)
            }
        let queue = dependencies.queue().map { review in
            let state: CLIQueuedReview.State = switch review.status {
            case .pending: .waiting
            case .inProgress: .running
            case .completed: .completed
            case .failed: .failed
            case .skipped: .skipped
            }
            return CLIQueuedReview(pullRequest: "\(review.repoPath)#\(review.prNumber)", title: review.prTitle,
                                   state: state,
                                   detail: review.status.reason)
        }
        return CLIStatus(running: running, queue: queue)
    }
}

/// Pure helpers of the handler, kept out of its body
extension CLICommandHandler {
    /// A preset by name, ignoring case, or by its id
    static func preset(named name: String, in presets: [ReviewPreset]) -> ReviewPreset? {
        let wanted = name.trimmingCharacters(in: .whitespaces)
        return presets.first { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }
            ?? presets.first { $0.id.uuidString.caseInsensitiveCompare(wanted) == .orderedSame }
    }

    /// `owner/repo`, from that form or from a github.com repository or pull request URL
    static func repositoryPath(_ text: String) -> String? {
        var path = text.trimmingCharacters(in: .whitespaces)
        for prefix in ["https://", "http://", "www.", "github.com/"] where path.lowercased().hasPrefix(prefix) {
            path.removeFirst(prefix.count)
        }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).prefix(2).map(String.init)
        guard parts.count == 2 else { return nil }
        let owner = parts[0]
        var name = parts[1]
        if name.lowercased().hasSuffix(".git") { name.removeLast(4) }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        guard !owner.isEmpty, !name.isEmpty,
              owner.unicodeScalars.allSatisfy(allowed.contains), name.unicodeScalars.allSatisfy(allowed.contains)
        else { return nil }
        return "\(owner)/\(name)"
    }

    private static func reviewItem(_ candidate: ClipboardReviewCandidate, queued: Bool) -> CLIReviewItem {
        let outcome: CLIReviewItem.Outcome
        var detail: String?
        if queued {
            outcome = .queued
        } else {
            switch candidate.status {
            case .running: outcome = .running
            case .queued: outcome = .waiting
            case .reviewed(let date):
                outcome = .skippedReviewed
                detail = "reviewed \(date.formatted(date: .abbreviated, time: .omitted))"
            case .upToDate(let date):
                outcome = .skippedUpToDate
                detail = "reviewed \(date.formatted(date: .abbreviated, time: .omitted)), no new commits"
            case .unavailable(let message):
                outcome = .unavailable
                detail = message
            case .new:
                // Only a PR whose title never arrived stays unqueued
                outcome = .unavailable
                detail = "GitHub did not return its title"
            }
        }
        return CLIReviewItem(pullRequest: candidate.name, url: candidate.link.url.absoluteString,
                             title: candidate.title, outcome: outcome, detail: detail)
    }

    /// Lists a few repositories at a time; one failing listing does not stop the others
    private nonisolated static func list(
        _ repoPaths: [String], query: ParsedQuery,
        using listPullRequests: @escaping @Sendable (String, ParsedQuery) async throws -> [WorkItem]
    ) async -> [String: Result<[WorkItem], Error>] {
        await withTaskGroup(of: (String, Result<[WorkItem], Error>).self) { group in
            var pending = repoPaths[...]
            func addNext() {
                guard let repoPath = pending.popFirst() else { return }
                group.addTask {
                    do { return (repoPath, .success(try await listPullRequests(repoPath, query))) } catch {
                        return (repoPath, .failure(error))
                    }
                }
            }
            for _ in 0..<listingWidth { addNext() }
            var results: [String: Result<[WorkItem], Error>] = [:]
            while let (repoPath, result) = await group.next() {
                results[repoPath] = result
                addNext()
            }
            return results
        }
    }
}

extension CLICommandHandler.Dependencies {
    /// The app's shared stores and services. In the fixture app the GitHub calls are served
    /// from the fixture seed, as everywhere else in that app.
    @MainActor static var live: Self {
        let reviewedStore = ReviewedPRStore.shared
        let queue = BatchReviewQueue.shared
        var live = Self(
            appInfo: {
                #if FIXTURE_RUNTIME
                let isFixture = true
                #else
                let isFixture = false
                #endif
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                return CLIAppInfo(name: "Verdi", version: version ?? "0", protocolVersion: CLIProtocol.version,
                                  isFixture: isFixture)
            },
            repositories: { ConfigurationStore.shared.repositories },
            reviews: { reviewedStore.reviewedPRs },
            isRunning: { ReviewProcessRegistry.shared.isRunning(prNumber: $0, repoPath: $1) },
            queue: { queue.queue },
            reviewsInProgress: { Array(reviewedStore.reviewsInProgress.values) },
            presets: { ReviewPresetStore.shared.sortedPresets },
            fetchSummary: { try await GitHubService.fetchPRSummary(prNumber: $0, repoPath: $1) },
            enqueue: { queue.enqueue(reviews: $0, store: reviewedStore) },
            listPullRequests: { repoPath, query in
                let service = await GitHubServiceFactory.make(credentialStore: CredentialStoreProvider.shared,
                                                              repoPath: repoPath)
                return try await service.listPRs(query: query)
            },
            verifyRepository: { repoPath in
                let service = await GitHubServiceFactory.make(credentialStore: CredentialStoreProvider.shared,
                                                              repoPath: repoPath)
                return try await service.verifyRepository(repoPath)
            },
            addRepository: { ConfigurationStore.shared.addRepository($0) },
            isDirectory: { path in
                var isDirectory: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
            },
            now: { Date() }
        )
        live.addLiveControls(reviewedStore: reviewedStore, queue: queue)
        live.posting = .live(store: reviewedStore)
        return live
    }
}

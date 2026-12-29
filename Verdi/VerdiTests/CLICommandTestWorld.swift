import Foundation
@testable import Verdi

extension CLICommandHandlerTests {
    /// One post the handler sent to the fake GitHub
    struct SentPost {
        var findings: [PRRecommendation]
        var verdict: GitHubService.ReviewVerdict
        var summary: String?
    }

    /// Records what the handler changed, and serves fixed data in place of the app's stores
    @MainActor
    final class World {
        var repositories: [ConfiguredRepository] = [
            ConfiguredRepository(displayName: "web", owner: "acme", repoName: "web"),
            ConfiguredRepository(displayName: "old", owner: "acme", repoName: "old", isEnabled: false)
        ]
        var reviews: [ReviewedPR] = []
        var running: Set<String> = []
        var queue: [QueuedReview] = []
        var enqueued: [QueuedReview] = []
        var added: [ConfiguredRepository] = []
        var summaries: [String: GitHubService.PRSummary] = [:]
        var listings: [String: Result<[WorkItem], Error>] = [:]
        var listedQueries: [ParsedQuery] = []
        var verified: Result<GitHubRepositoryAccess, Error> =
            .success(.init(nameWithOwner: "Acme/API", isPrivate: false))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        // Used by the control commands
        var inProgress: [ReviewInProgress] = []
        var findings: [PRRecommendation] = []
        var actions: [String] = []
        var updated: [ConfiguredRepository] = []
        var cloneStatus: LocalCloneStatus = .valid(origin: "git@github.com:acme/web.git")
        // Used by the posting commands
        var allowsPosting = true
        var head = "a1"
        /// Holds the head lookup open, so two posts can overlap
        var headDelay: Duration?
        var posterLogin: String? = "reviewer"
        var inlineIds: Set<UUID>?
        /// Findings sent to GitHub, with the verdict and summary of each post
        var sent: [SentPost] = []
        var postingError: String?
        var approvals: [String?] = []
        var comments: [String] = []
        /// Findings `skip` recorded, with the reason, in order
        var skips: [(finding: PRRecommendation, reason: String)] = []
        /// What the context pack of every review carries as `instructionWarning`
        var instructionWarning: String?

        func handler() -> CLICommandHandler {
            let summaries = summaries, listings = listings, verified = verified
            var dependencies = CLICommandHandler.Dependencies(
                appInfo: {
                    CLIAppInfo(name: "Verdi", version: "1.0.0", protocolVersion: CLIProtocol.version, isFixture: true)
                },
                repositories: { self.repositories },
                reviews: { self.reviews },
                isRunning: { self.running.contains("\($0)-\($1)") },
                queue: { self.queue },
                reviewsInProgress: { [] },
                presets: { BuiltInPresets.all },
                fetchSummary: { number, repoPath in
                    guard let summary = summaries["\(repoPath)#\(number)"] else {
                        throw GitHubService.GitHubError.cliError("Could not read \(repoPath)#\(number)")
                    }
                    return summary
                },
                enqueue: { self.enqueued += $0 },
                listPullRequests: { repoPath, query in
                    await MainActor.run { self.listedQueries.append(query) }
                    return try (listings[repoPath] ?? .success([])).get()
                },
                verifyRepository: { _ in try verified.get() },
                addRepository: { self.added.append($0) },
                isDirectory: { $0 == "/code/api" },
                now: { self.now }
            )
            dependencies.reviewsInProgress = { self.inProgress }
            dependencies.findings = { _ in self.findings }
            dependencies.contextPack = { review in
                var pack = ReviewContextPack(prNumber: review.prNumber, repoPath: review.repoPath, prURL: review.prURL,
                                             prTitle: review.prTitle, changedFiles: [], agents: [], createdAt: self.now)
                pack.instructionWarning = self.instructionWarning
                return pack
            }
            dependencies.stopReview = { self.actions.append("stop \($1)#\($0)") }
            dependencies.stopQueued = { self.actions.append("stop queued \($0)") }
            dependencies.removeWaiting = { self.actions.append("remove waiting \($0)") }
            dependencies.cancelQueue = { self.actions.append("cancel queue") }
            dependencies.openPullRequest = { link, review in
                self.actions.append("open \(link.repoPath)#\(link.number) \(review == nil ? "on GitHub" : "review")")
            }
            dependencies.updateRepository = { self.updated.append($0) }
            dependencies.deleteRepository = { id in self.actions.append("delete \(id)") }
            dependencies.skipWatcherReviews = { self.actions.append("skip watcher \($0)") }
            dependencies.validateClone = { _, _ in self.cloneStatus }
            dependencies.watcherAction = { self.actions.append("watcher \($0.rawValue)") }
            dependencies.posting = postingDoubles()
            return CLICommandHandler(dependencies: dependencies)
        }

        private func postingDoubles() -> CLICommandHandler.Dependencies.Posting {
            let head = head, login = posterLogin, delay = headDelay
            return .init(
                allowsPosting: { self.allowsPosting },
                posterLogin: { _ in login },
                headCommit: { _, _ in
                    if let delay { try await Task.sleep(for: delay) }
                    return head
                },
                inlineIds: { _, _ in self.inlineIds },
                postFindings: { _, findings, verdict, summary in
                    self.sent.append(SentPost(findings: findings, verdict: verdict, summary: summary))
                    if let error = self.postingError { return .init(postingError: error) }
                    return .init(postedIds: findings.map(\.id), successMessage: "Posted.", postedVerdict: verdict)
                },
                approve: { _, comment in self.approvals.append(comment) },
                postComment: { _, _, body in self.comments.append(body) },
                skipFinding: { _, finding, reason in self.skips.append((finding, reason)) }
            )
        }

        func review(_ text: String, again: Bool = false, preset: String? = nil) async -> CLIResponse {
            var request = CLIRequest(command: .review)
            request.text = text
            request.again = again
            request.preset = preset
            return await handler().handle(request)
        }

        func reviewed(_ number: String, repoPath: String = "acme/web", sha: String) -> ReviewedPR {
            ReviewedPR(prNumber: number, prTitle: "Earlier",
                       prURL: URL(string: "https://github.com/\(repoPath)/pull/\(number)")!,
                       repoPath: repoPath, author: "sam", reviewedAt: now.addingTimeInterval(-86_400),
                       reviewFilePath: "pr-\(number).md", commitSha: sha)
        }

        func workItem(_ number: Int, headSha: String? = nil) -> WorkItem {
            var item = WorkItem(id: "#\(number)", title: "PR \(number)", source: .github, author: "kim", createdAt: now,
                                url: URL(string: "https://github.com/acme/web/pull/\(number)")!, status: "open",
                                description: nil, repoPath: "acme/web")
            item.headSha = headSha
            return item
        }
    }
}

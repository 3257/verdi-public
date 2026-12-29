import AppKit

/// `verdi open`: shows a review the way a tapped "review completed" notification does, so the
/// main window's own routing selects it.
@MainActor
enum CLIOpenRoute {
    /// How long a reopened window gets to appear and subscribe before the route is posted
    static let windowWait: Duration = .seconds(3)

    static func show(_ review: ReviewedPR) {
        let hasWindow = NSApp.windows.contains { $0.isVisible && $0.canBecomeMain }
        if hasWindow {
            NSApp.activate()
        } else {
            VerdiAppDelegate.reopenMainWindow()
        }
        let userInfo: [String: String] = [
            "identifier": "pr-review-completed-cli",
            "prNumber": review.prNumber,
            "repoPath": review.repoPath,
            "prURL": review.prURL.absoluteString
        ]
        Task { @MainActor in
            if !hasWindow {
                let clock = ContinuousClock()
                let deadline = clock.now.advanced(by: windowWait)
                while clock.now < deadline, !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                // The window's view subscribes when it appears, a moment after the window shows
                try? await Task.sleep(for: .milliseconds(300))
            }
            NotificationCenter.default.post(name: .notificationTapped, object: nil, userInfo: userInfo)
        }
    }
}

/// `verdi doctor`: the readiness checks of first-run setup. They look at executables, the `gh`
/// session's account name and whether a token is stored; never at a token or other secret.
enum CLIDoctor {
    static func run() async -> [CLIDoctorCheck] {
        let readiness = FirstRunSetupReadiness.live
        var checks: [CLIDoctorCheck] = []
        let ghInstalled = readiness.ghInstalled()
        checks.append(CLIDoctorCheck(name: "GitHub CLI", state: ghInstalled ? .passed : .failed,
                                     detail: ghInstalled ? "gh is installed" : "Install gh with `brew install gh`."))
        if ghInstalled {
            checks.append(await gitHubAccount(readiness))
        }
        let (selected, repositories) = await MainActor.run {
            (PRReviewProviderManager.shared.selectedProviderType, ConfigurationStore.shared.repositories)
        }
        for type in PRReviewProviderType.allCases {
            let status = readiness.providerSetupStatus(type)
            let isSelected = type == selected
            let state: CLIDoctorCheck.State = switch status {
            case .ready: .passed
            // Only the provider reviews use can stop them
            case .needsConfiguration, .unavailable: isSelected ? .failed : .warning
            }
            let name = type.displayName + (isSelected ? " (selected)" : "")
            checks.append(CLIDoctorCheck(name: name, state: state, detail: status.detail))
        }
        let enabled = repositories.filter(\.isEnabled).count
        checks.append(CLIDoctorCheck(
            name: "Repositories", state: enabled > 0 ? .passed : .warning,
            detail: enabled > 0 ? "\(enabled) enabled of \(repositories.count)"
                : "None enabled. Add one with `verdi repos add OWNER/REPO`."
        ))
        return checks
    }

    private static func gitHubAccount(_ readiness: FirstRunSetupReadiness) async -> CLIDoctorCheck {
        switch GitHubAuthMode.current() {
        case .ghCLI:
            if let account = await readiness.loggedInAccount() {
                return CLIDoctorCheck(name: "GitHub account", state: .passed, detail: "Signed in to gh as \(account)")
            }
            return CLIDoctorCheck(name: "GitHub account", state: .failed, detail: "Sign in with `gh auth login`.")
        case .ghCLIWithToken, .restAPI:
            let stored = readiness.hasGitHubToken()
            return CLIDoctorCheck(name: "GitHub account", state: stored ? .passed : .failed,
                                  detail: stored ? "A personal access token is stored"
                                      : "Add a GitHub token in Settings → General → Integrations.")
        }
    }
}

extension CLICommandServer {
    /// Starts serving with the app's live services. Failing to start costs only the command line
    /// tool, so it is logged, not shown.
    @MainActor
    func startForApp(socketPath: String = CLIProtocol.defaultSocketPath) {
        let handler = CLICommandHandler(dependencies: .live)
        do {
            try start(socketPath: socketPath) { request in await handler.handle(request) }
            Logger.info("CLI", "Serving the verdi command line tool")
        } catch {
            Logger.warning("CLI", "The verdi command line tool is not served: \(error.localizedDescription)")
        }
    }
}

extension CLICommandHandler.Dependencies.Posting {
    /// The review screen's posting calls. The fixture app posts to its fake GitHub instead, which
    /// records evidence and never runs `gh`.
    @MainActor
    static func live(store: ReviewedPRStore) -> Self {
        #if FIXTURE_RUNTIME
        if FixtureContext.shared?.isActive == true { return fixture(store: store) }
        #endif
        return Self(
            allowsPosting: { CLIPostingSettings.allowsPosting() },
            posterLogin: { repoPath in
                // Off the main actor: the router's first call per process shells out to gh
                await Task.detached(priority: .utility) {
                    GitHubAccountRouter.account(forRepoPath: repoPath) ?? GitHubIdentityStore.current()?.login
                }.value
            },
            headCommit: { try await GitHubService.fetchPRHeadCommit(prNumber: $0, repoPath: $1) },
            inlineIds: { review, findings in
                guard let diff = try? await DiffFetcher.fetchCachedParsedDiff(
                    prNumber: review.prNumber, repoPath: review.repoPath, commitSha: review.commitSha)
                else { return nil }
                return Set(GitHubService.partitionForReview(findings: findings, diff: diff).inline.map(\.id))
            },
            postFindings: { review, findings, verdict, summary in
                let outcome = await ReviewPostingCoordinator.live(for: review)
                    .postAndRecord(findings, verdict: verdict, summary: summary, review: review, store: store)
                markPostedInOpenWindow(review, outcome: outcome)
                return outcome
            },
            approve: { review, comment in
                try await ReviewApproval.approve(
                    reviewedCommit: review.commitSha, comment: comment,
                    transport: .live(prNumber: review.prNumber, repoPath: review.repoPath))
                store.markRecommendationsPosted(reviewId: review.id, recommendationIds: [],
                                                verdict: GitHubService.ReviewVerdict.approve.rawValue)
            },
            postComment: { try await GitHubService.postPRComment(prNumber: $0, body: $2, repoPath: $1) },
            skipFinding: { CLISkip.record($1, reason: $2, review: $0, store: store) }
        )
    }

    /// An open review screen shows the posted findings as posted, as after its own Post button
    @MainActor
    private static func markPostedInOpenWindow(_ review: ReviewedPR, outcome: ReviewPostingCoordinator.Outcome) {
        guard let workspace = ReviewWorkspaceRegistry.shared.loadedWorkspace(for: review.id) else { return }
        workspace.findingState.recommendations = ReviewPostingSelection.applying(
            postedIds: outcome.postedIds, to: workspace.findingState.recommendations)
    }

    #if FIXTURE_RUNTIME
    /// Fixture binary only: the seed answers the reads and the fake GitHub records the writes
    @MainActor
    private static func fixture(store: ReviewedPRStore) -> Self {
        Self(
            allowsPosting: { CLIPostingSettings.allowsPosting() },
            posterLogin: { _ in "fixture-account" },
            headCommit: { prNumber, repoPath in
                let summary = FixtureReviewEngine.fakePRSummary(repoPath: repoPath, prNumber: prNumber)
                guard let head = summary?.headSha else {
                    throw CLIResponseError("The fixture seed has no head commit for \(repoPath)#\(prNumber)")
                }
                return head
            },
            postFindings: { review, findings, verdict, summary in
                let coordinator = ReviewPostingCoordinator(
                    transport: fakeTransport(review), severityScheme: SeveritySchemeSettings.appDefault,
                    knownCommitSha: review.commitSha, prNumber: review.prNumber, repoPath: review.repoPath)
                let outcome = await coordinator.postAndRecord(findings, verdict: verdict, summary: summary,
                                                              review: review, store: store)
                markPostedInOpenWindow(review, outcome: outcome)
                return outcome
            },
            approve: { review, comment in
                try await FakeGitHubService.postReview(prNumber: review.prNumber, repoPath: review.repoPath,
                                                       commitSha: review.commitSha ?? "", body: comment ?? "",
                                                       event: .approve, comments: [])
                store.markRecommendationsPosted(reviewId: review.id, recommendationIds: [],
                                                verdict: GitHubService.ReviewVerdict.approve.rawValue)
            },
            postComment: { try await FakeGitHubService.postPRComment(prNumber: $0, body: $2, repoPath: $1) },
            skipFinding: { CLISkip.record($1, reason: $2, review: $0, store: store) }
        )
    }

    private static func fakeTransport(_ review: ReviewedPR) -> ReviewPostingCoordinator.Transport {
        let number = review.prNumber, repoPath = review.repoPath, reviewed = review.commitSha ?? ""
        return ReviewPostingCoordinator.Transport(
            postReview: { commitSha, body, event, comments in
                try await FakeGitHubService.postReview(prNumber: number, repoPath: repoPath, commitSha: commitSha,
                                                       body: body, event: event, comments: comments)
                return nil
            },
            postInlineComment: { _, body, file, line, endLine in
                try await FakeGitHubService.postInlineComment(prNumber: number, body: body, file: file, line: line,
                                                              endLine: endLine, repoPath: repoPath)
                return nil
            },
            postPRComment: { body in
                try await FakeGitHubService.postPRComment(prNumber: number, body: body, repoPath: repoPath)
            },
            // No seeded diff: the coordinator then posts finding by finding, all through the fake
            fetchDiff: { throw CLIResponseError("No diff in the fixture seed") },
            fetchHeadCommit: { reviewed }
        )
    }
    #endif
}

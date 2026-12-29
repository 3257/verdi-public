import Foundation
import Testing
@testable import Verdi

/// `verdi results | wait | stop | open | doctor | repos remove|set | watcher`: arguments, and
/// the app's answers with in-memory stores. None of these commands writes to GitHub.
@Suite("verdi control command arguments")
struct CLIControlArgumentsTests {
    private func parse(_ words: [String]) -> CLIArguments.Parsed {
        CLIArguments.parse(words, standardInputIsTerminal: true, standardInput: { "" })
    }

    private func request(_ command: CLIRequest.Command, _ change: (inout CLIRequest) -> Void) -> CLIRequest {
        var request = CLIRequest(command: command)
        change(&request)
        return request
    }

    @Test("Pull request commands take names and their own options")
    func pullRequestCommands() {
        #expect(parse(["results", "acme/web#1", "--all"])
                == .request(request(.results) { $0.pullRequests = ["acme/web#1"]; $0.all = true }, json: false))
        #expect(parse(["wait", "acme/web#1", "acme/web#2", "--timeout", "90", "--json"])
                == .request(request(.wait) {
                    $0.pullRequests = ["acme/web#1", "acme/web#2"]; $0.timeoutSeconds = 90
                }, json: true))
        #expect(parse(["stop", "--queue"]) == .request(request(.stop) { $0.queue = true }, json: false))
        #expect(parse(["open", "https://github.com/acme/web/pull/1"])
                == .request(request(.open) { $0.pullRequests = ["https://github.com/acme/web/pull/1"] }, json: false))
        #expect(parse(["doctor"]) == .request(CLIRequest(command: .doctor), json: false))
    }

    @Test("Repository changes and watcher actions map to one request each")
    func repositoryAndWatcherCommands() {
        #expect(parse(["repos", "remove", "acme/web", "--confirm"])
                == .request(request(.reposRemove) { $0.repo = "acme/web"; $0.confirm = true }, json: false))
        #expect(parse(["repos", "unwatch", "acme/web"])
                == .request(request(.reposSet) { $0.repo = "acme/web"; $0.watch = false }, json: false))
        #expect(parse(["repos", "disable", "acme/web"])
                == .request(request(.reposSet) { $0.repo = "acme/web"; $0.enabled = false }, json: false))
        #expect(parse(["repos", "set", "acme/web", "--preset", "Deep", "--local-path", "~/web"])
                == .request(request(.reposSet) {
                    $0.repo = "acme/web"; $0.preset = "Deep"; $0.localPath = "~/web"
                }, json: false))
        #expect(parse(["repos", "set", "acme/web", "--previous-name", "old/web", "--previous-name", "older/web"])
                == .request(request(.reposSet) {
                    $0.repo = "acme/web"; $0.previousNames = ["old/web", "older/web"]
                }, json: false))
        #expect(parse(["repos", "set", "acme/web", "--previous-name", "none"])
                == .request(request(.reposSet) { $0.repo = "acme/web"; $0.previousNames = ["none"] }, json: false))
        #expect(parse(["watcher"]) == .request(CLIRequest(command: .watcher), json: false))
        #expect(parse(["watcher", "pause"]) == .request(request(.watcher) { $0.watcherAction = .pause }, json: false))
    }

    @Test("Missing names, extra names and unknown options are usage errors")
    func usageErrors() {
        for words in [["results"], ["results", "acme/web#1", "acme/web#2"], ["open", "a/b#1", "a/b#2"],
                      ["wait", "a/b#1", "--timeout", "soon"], ["stop", "--queue", "a/b#1"], ["stop", "--all"],
                      ["repos", "set", "acme/web"], ["repos", "set", "acme/web", "--previous-name"], ["repos", "watch"], ["repos", "enable", "a/b", "--confirm"],
                      ["watcher", "nap"], ["doctor", "now"]] {
            guard case .usageError = parse(words) else {
                Issue.record("Expected a usage error for \(words)")
                continue
            }
        }
    }
}

@Suite("verdi control commands answered by the app")
@MainActor
struct CLIControlCommandTests {
    typealias World = CLICommandHandlerTests.World

    private func send(_ world: World, _ command: CLIRequest.Command,
                      _ change: (inout CLIRequest) -> Void = { _ in }) async -> CLIResponse {
        var request = CLIRequest(command: command)
        change(&request)
        return await world.handler().handle(request)
    }

    private func progress(_ number: String, _ world: World) -> ReviewInProgress {
        ReviewInProgress(id: "\(number)-acme/web", prNumber: number, prTitle: "PR \(number)",
                         prURL: URL(string: "https://github.com/acme/web/pull/\(number)")!, repoPath: "acme/web",
                         author: "kim", startedAt: world.now, configuredEffort: "Medium")
    }

    private func queued(_ number: String, _ status: BatchReviewStatus) -> QueuedReview {
        var review = QueuedReview(prNumber: number, prTitle: "PR \(number)",
                                  prURL: URL(string: "https://github.com/acme/web/pull/\(number)")!,
                                  repoPath: "acme/web", author: "kim")
        review.status = status
        return review
    }

    @Test("results lists the latest review's findings with short ids and their posting state")
    func resultsListsFindings() async throws {
        let world = World()
        var older = world.reviewed("1", sha: "old")
        older.reviewedAt = world.now.addingTimeInterval(-200_000)
        var latest = world.reviewed("1", sha: "a1")
        let posted = PRRecommendation(file: "a.swift", line: 3, severity: .warning, title: "Posted", comment: "p")
        let dismissed = PRRecommendation(title: "Dismissed", comment: "d")
        latest.postedRecommendationIds = [posted.id.uuidString]
        latest.rejectedRecommendationIds = [dismissed.id.uuidString]
        world.reviews = [latest, older]
        world.findings = [posted, dismissed,
                          PRRecommendation(file: "b.swift", title: "Edited", comment: "new text", isApproved: true),
                          PRRecommendation(title: "Untouched", comment: "u")]

        let response = await send(world, .results) { $0.pullRequests = ["ACME/WEB#1"] }
        let results = try #require(response.results)
        #expect(results.pullRequest == "acme/web#1")
        #expect(results.reviews.map(\.commitSha) == ["a1"])
        #expect(results.findings.map(\.state) == [.posted, .dismissed, .selected, .open])
        #expect(results.findings[2].body == "new text")
        #expect(results.findings[0].id == String(posted.id.uuidString.lowercased().prefix(8)))

        let all = await send(world, .results) { $0.pullRequests = ["acme/web#1"]; $0.all = true }
        #expect(all.results?.reviews.map(\.commitSha) == ["a1", "old"])
        let none = await send(world, .results) { $0.pullRequests = ["acme/web#9"] }
        #expect(none.succeeded == false)
    }

    @Test("results carries the warning of a review whose agent loaded instruction files that the PR changes")
    func resultsStateInstructionWarning() async throws {
        let world = World()
        world.reviews = [world.reviewed("1", sha: "a1")]
        world.findings = [PRRecommendation(title: "Untouched", comment: "u")]
        let clean = await send(world, .results) { $0.pullRequests = ["acme/web#1"] }
        #expect(clean.results?.warning == nil)
        #expect(!CLIOutput.text(clean).contains("Warning:"))

        world.instructionWarning = "Warning: Codex loads instruction files from the checkout itself, "
            + "and this PR changes AGENTS.md. Read its findings with that in mind."
        let response = await send(world, .results) { $0.pullRequests = ["acme/web#1"] }
        let warning = try #require(response.results?.warning)
        #expect(warning.hasSuffix("Check the findings before you post."))
        let lines = CLIOutput.text(response).split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines.dropFirst().first == "Warning: \(warning)", "under the review line, above the findings")
    }

    @Test("wait reports running before queued before the last progress, and a saved review as completed")
    func waitStates() async {
        let world = World()
        world.running = ["1-acme/web"]
        world.queue = [queued("2", .pending), queued("6", .skipped("Too large"))]
        var failed = progress("3", world)
        failed.error = "provider exited"
        var stopped = progress("4", world)
        stopped.wasStopped = true
        var done = progress("5", world)
        done.isComplete = true
        world.inProgress = [failed, stopped, done]
        world.reviews = [world.reviewed("7", sha: "a7")]

        let names = (1...8).map { "acme/web#\($0)" }
        let response = await send(world, .wait) { $0.pullRequests = names }
        let states = response.reviewStates?.map(\.state)
        let expected: [CLIReviewState.State] = [.running, .waiting, .failed, .stopped, .completed, .skipped,
                                                .completed, .none]
        #expect(states == expected)
        #expect(response.reviewStates?.prefix(2).allSatisfy { !$0.isFinished } == true)
        #expect(response.reviewStates?.dropFirst(2).allSatisfy(\.isFinished) == true)
    }

    @Test("stop removes a waiting entry, stops a running one, and fails for a pull request with nothing running")
    func stopReviews() async {
        let world = World()
        world.queue = [queued("1", .pending), queued("2", .inProgress)]
        world.running = ["3-acme/web"]
        let stopped = await send(world, .stop) { $0.pullRequests = ["acme/web#1", "acme/web#2", "acme/web#3"] }
        #expect(stopped.succeeded)
        #expect(world.actions == ["remove waiting 1-acme/web", "stop queued 2-acme/web", "stop acme/web#3"])

        let missing = await send(world, .stop) { $0.pullRequests = ["acme/web#9"] }
        #expect(missing.succeeded == false)
        _ = await send(world, .stop) { $0.queue = true }
        #expect(world.actions.last == "cancel queue")
    }

    @Test("open shows the review when one exists, else the GitHub page")
    func openPullRequests() async {
        let world = World()
        world.reviews = [world.reviewed("1", sha: "a1")]
        _ = await send(world, .open) { $0.pullRequests = ["acme/web#1"] }
        _ = await send(world, .open) { $0.pullRequests = ["acme/web#2"] }
        #expect(world.actions == ["open acme/web#1 review", "open acme/web#2 on GitHub"])
    }

    @Test("repos remove needs --confirm; an unknown repository is refused")
    func removeRepository() async {
        let world = World()
        let unconfirmed = await send(world, .reposRemove) { $0.repo = "acme/web" }
        #expect(unconfirmed.succeeded == false)
        #expect(world.actions.isEmpty)
        let removed = await send(world, .reposRemove) { $0.repo = "ACME/web"; $0.confirm = true }
        #expect(removed.succeeded)
        #expect(world.actions == ["delete \(world.repositories[0].id)"])
        let unknown = await send(world, .reposRemove) { $0.repo = "acme/none"; $0.confirm = true }
        #expect(unknown.succeeded == false)
    }

    @Test("repos set changes flags, clone and preset; unwatching drops the watcher's queued reviews")
    func setRepository() async throws {
        let world = World()
        world.repositories[0].isWatched = true
        let deep = try #require(BuiltInPresets.all.first)
        let response = await send(world, .reposSet) {
            $0.repo = "acme/web"; $0.watch = false; $0.enabled = false
            $0.localPath = "/code/web"; $0.preset = deep.name
        }
        #expect(response.succeeded)
        let saved = try #require(world.updated.first)
        #expect(!saved.isWatched && !saved.isEnabled)
        #expect(saved.localPath == "/code/web")
        #expect(saved.defaultPresetId == deep.id)
        #expect(world.actions == ["skip watcher acme/web"])

        world.cloneStatus = .wrongRepository(origin: "git@github.com:acme/api.git")
        let wrongClone = await send(world, .reposSet) { $0.repo = "acme/web"; $0.localPath = "/code/api" }
        #expect(wrongClone.succeeded == false)
        let wrongPreset = await send(world, .reposSet) { $0.repo = "acme/web"; $0.preset = "Nope" }
        #expect(wrongPreset.succeeded == false)
        #expect(world.updated.count == 1)
    }

    @Test("repos set --previous-name adds names, clears with none and refuses a bad shape")
    func setPreviousNames() async throws {
        let world = World()
        let added = await send(world, .reposSet) { $0.repo = "acme/web"; $0.previousNames = ["Old/web", "older/web", "old/WEB", "acme/web"] }
        #expect(added.succeeded)
        #expect(try #require(world.updated.last).previousRepoPaths == ["Old/web", "older/web"])
        #expect(added.repositories?.first?.previousNames == ["Old/web", "older/web"])
        #expect(CLIOutput.text(added).contains("previously: Old/web, older/web"))

        world.repositories[0].previousRepoPaths = ["old/web"]
        let more = await send(world, .reposSet) { $0.repo = "acme/web"; $0.previousNames = ["older/web"] }
        #expect(more.succeeded)
        #expect(try #require(world.updated.last).previousRepoPaths == ["old/web", "older/web"])

        let replaced = await send(world, .reposSet) { $0.repo = "acme/web"; $0.previousNames = ["none", "fresh/web"] }
        #expect(replaced.succeeded)
        #expect(try #require(world.updated.last).previousRepoPaths == ["fresh/web"])

        let cleared = await send(world, .reposSet) { $0.repo = "acme/web"; $0.previousNames = ["none"] }
        #expect(cleared.succeeded)
        #expect(try #require(world.updated.last).previousRepoPaths.isEmpty)
        #expect(cleared.repositories?.first?.previousNames == nil)

        let updates = world.updated.count
        for bad in ["web", "a/b/c", "old/", "https://example.com/x y"] {
            let refused = await send(world, .reposSet) { $0.repo = "acme/web"; $0.previousNames = [bad] }
            #expect(refused.succeeded == false, "\(bad) is not an owner/repo name")
        }
        #expect(world.updated.count == updates)
    }

    @Test("watcher actions run before the state is answered; status changes nothing")
    func watcherActions() async {
        let world = World()
        let status = await send(world, .watcher)
        #expect(status.watcher != nil)
        #expect(world.actions.isEmpty)
        _ = await send(world, .watcher) { $0.watcherAction = .pause }
        #expect(world.actions == ["watcher pause"])
    }

    @Test("Control answers print as readable text")
    func controlText() {
        let states = [CLIReviewState(pullRequest: "acme/web#1", state: .failed, detail: "provider exited")]
        #expect(CLIOutput.text(CLIResponse(succeeded: true, reviewStates: states))
                == "failed     acme/web#1  (provider exited)")
        let checks = [CLIDoctorCheck(name: "GitHub CLI", state: .failed, detail: "Install gh")]
        #expect(CLIOutput.text(CLIResponse(succeeded: true, doctor: checks)) == "FAIL  GitHub CLI: Install gh")
        #expect(CLIOutput.text(CLIResponse(succeeded: true, message: "Removed acme/web.")) == "Removed acme/web.")
    }
}

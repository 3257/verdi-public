import Foundation
import Testing
@testable import Verdi

/// The `verdi` command line tool: how its arguments become requests, how the app answers them
/// with its own stores, and that a request crosses the socket and back.
@Suite("verdi command line arguments")
struct CLIArgumentsTests {
    private func parse(_ words: [String], terminal: Bool = true, input: String = "") -> CLIArguments.Parsed {
        CLIArguments.parse(words, standardInputIsTerminal: terminal, standardInput: { input })
    }

    @Test("review takes links as arguments, with --again, --preset and --json")
    func reviewArguments() {
        var expected = CLIRequest(command: .review)
        expected.text = "acme/web#1\nhttps://github.com/acme/api/pull/2"
        expected.again = true
        expected.preset = "Deep"
        #expect(parse(["review", "--again", "acme/web#1", "--preset", "Deep", "https://github.com/acme/api/pull/2",
                       "--json"]) == .request(expected, json: true))
    }

    @Test("review reads piped standard input without a dash, and with one from a terminal")
    func reviewStandardInput() {
        var expected = CLIRequest(command: .review)
        expected.text = "copied acme/web#1"
        #expect(parse(["review"], terminal: false, input: "copied acme/web#1") == .request(expected, json: false))
        #expect(parse(["review", "-"], terminal: true, input: "copied acme/web#1") == .request(expected, json: false))
    }

    @Test("review with nothing to read is a usage error, not an empty request")
    func reviewNeedsText() {
        guard case .usageError = parse(["review"], terminal: true) else {
            Issue.record("Expected a usage error")
            return
        }
        guard case .usageError = parse(["review", "--preset"]) else {
            Issue.record("Expected a usage error for a preset without a name")
            return
        }
    }

    @Test("prs, repos and status map to their commands")
    func otherCommands() {
        var prs = CLIRequest(command: .prs)
        prs.repo = "acme/web"
        prs.allOpen = true
        #expect(parse(["prs", "--repo", "acme/web", "--all-open"]) == .request(prs, json: false))
        #expect(parse(["repos"]) == .request(CLIRequest(command: .reposList), json: false))
        #expect(parse(["repos", "list", "--json"]) == .request(CLIRequest(command: .reposList), json: true))
        var add = CLIRequest(command: .reposAdd)
        add.repo = "acme/web"
        add.localPath = "~/code/web"
        add.watch = true
        let words = ["repos", "add", "acme/web", "--local-path", "~/code/web", "--watch"]
        #expect(parse(words) == .request(add, json: false))
        #expect(parse(["status"]) == .request(CLIRequest(command: .status), json: false))
    }

    @Test("Unknown commands and options are usage errors; no command shows help")
    func usageErrors() {
        for words in [["bogus"], ["prs", "--mine"], ["repos", "remove"], ["repos", "add"],
                      ["repos", "add", "acme/web", "acme/api"], ["status", "now"]] {
            guard case .usageError = parse(words) else {
                Issue.record("Expected a usage error for \(words)")
                continue
            }
        }
        #expect(parse([]) == .help(CLIArguments.usage))
        #expect(parse(["--help"]) == .help(CLIArguments.usage))
    }
}

@Suite("verdi requests answered by the app")
@MainActor
struct CLICommandHandlerTests {
    @Test("Pasted links are queued like the clipboard sheet does, with the configured spelling and preset")
    func reviewQueuesNewLinks() async throws {
        let world = World()
        world.summaries = ["acme/web#1": .init(title: "Fix login", author: "kim", headSha: "a1"),
                           "acme/api#2": .init(title: "Add cache", author: "lee", headSha: "b2")]
        let response = await world.review("Please: https://github.com/ACME/Web/pull/1 and acme/api#2", preset: "deep")
        #expect(response.succeeded)
        #expect(response.review?.items.map(\.outcome) == [.queued, .queued])
        #expect(response.review?.items.map(\.pullRequest) == ["acme/web#1", "acme/api#2"])
        #expect(world.enqueued.map(\.id) == ["1-acme/web", "2-acme/api"])
        #expect(world.enqueued.allSatisfy { $0.presetId == BuiltInPresets.deepID })
        // Named one by one, as in the clipboard sheet: reviewed whatever their readiness
        #expect(world.enqueued.allSatisfy { $0.readinessPolicy == .allow })
    }

    @Test("Reviewed, running, waiting and unreadable PRs are reported and not queued; --again queues reviewed ones")
    func reviewReportsEachLink() async throws {
        let world = World()
        world.reviews = [world.reviewed("1", sha: "a1"), world.reviewed("2", sha: "old")]
        world.running = ["3-acme/web"]
        world.queue = [QueuedReview(prNumber: "4", prTitle: "Waiting",
                                    prURL: URL(string: "https://github.com/acme/web/pull/4")!,
                                    repoPath: "acme/web", author: "kim")]
        world.summaries = ["acme/web#1": .init(title: "Same head", author: "kim", headSha: "a1"),
                           "acme/web#2": .init(title: "Moved", author: "kim", headSha: "b2")]
        let text = "acme/web#1 acme/web#2 acme/web#3 acme/web#4 acme/web#5 https://gitlab.com/acme/web/pull/6"

        let first = await world.review(text)
        let outcomes: [CLIReviewItem.Outcome] = [.skippedUpToDate, .skippedReviewed, .running, .waiting, .unavailable]
        #expect(first.review?.items.map(\.outcome) == outcomes)
        #expect(first.review?.ignoredLinkCount == 1)
        #expect(world.enqueued.isEmpty)

        let again = await world.review(text, again: true)
        #expect(again.review?.items.map(\.outcome) == [.queued, .queued, .running, .waiting, .unavailable])
        #expect(world.enqueued.map(\.id) == ["1-acme/web", "2-acme/web"])
    }

    @Test("Text without GitHub PR links and an unknown preset fail without queuing")
    func reviewFailures() async {
        let world = World()
        #expect(await world.review("nothing here").succeeded == false)
        let unknown = await world.review("acme/web#1", preset: "Thorough")
        #expect(unknown.succeeded == false)
        #expect(unknown.error?.contains("Deep") == true, "The error lists the presets there are")
        #expect(world.enqueued.isEmpty)
    }

    @Test("prs lists enabled repositories with the watcher's query and marks each PR's review state")
    func pullRequestsPerRepository() async throws {
        let world = World()
        world.reviews = [world.reviewed("1", sha: "a1"), world.reviewed("2", sha: "old")]
        world.running = ["3-acme/web"]
        world.listings = ["acme/web": .success([world.workItem(1, headSha: "a1"), world.workItem(2, headSha: "b2"),
                                                world.workItem(3), world.workItem(4)])]
        let response = await world.handler().handle(CLIRequest(command: .prs))
        let listing = try #require(response.pullRequests)
        #expect(listing.map(\.repo) == ["acme/web"], "The disabled repository is not listed")
        #expect(listing[0].pullRequests.map(\.review) == [.reviewed, .newCommits, .running, .none])
        #expect(listing[0].pullRequests.map(\.number) == [1, 2, 3, 4])
        #expect(world.listedQueries.first?.involvement == .needsMe)
        #expect(world.listedQueries.first?.state == .open)
    }

    @Test("A repository that cannot be listed is reported beside the others")
    func pullRequestListingFailure() async throws {
        let world = World()
        world.repositories.append(ConfiguredRepository(displayName: "api", owner: "acme", repoName: "api"))
        world.listings = ["acme/web": .failure(GitHubService.GitHubError.cliError("gh: not logged in")),
                          "acme/api": .success([])]
        let response = await world.handler().handle(CLIRequest(command: .prs))
        #expect(response.succeeded)
        #expect(response.pullRequests?.map(\.repo) == ["acme/web", "acme/api"])
        #expect(response.pullRequests?.first?.error?.contains("not logged in") == true)
        #expect(response.pullRequests?.last?.error == nil)
    }

    @Test("repos add verifies access, keeps GitHub's spelling and refuses a duplicate in any case")
    func addRepository() async throws {
        let world = World()
        var request = CLIRequest(command: .reposAdd)
        request.repo = "https://github.com/acme/api.git"
        request.localPath = "/code/api"
        request.watch = true
        let response = await world.handler().handle(request)
        #expect(response.succeeded)
        let added = try #require(world.added.first)
        #expect(added.repoPath == "Acme/API")
        #expect(added.isWatched)
        #expect(added.localPath == "/code/api")

        request.repo = "ACME/WEB"
        request.localPath = nil
        let duplicate = await world.handler().handle(request)
        #expect(duplicate.succeeded == false)
        #expect(world.added.count == 1)
    }

    @Test("repos add refuses a missing folder and a repository GitHub does not confirm")
    func addRepositoryFailures() async {
        let world = World()
        var request = CLIRequest(command: .reposAdd)
        request.repo = "acme/api"
        request.localPath = "/nowhere"
        #expect(await world.handler().handle(request).succeeded == false)
        request.localPath = nil
        world.verified = .failure(GitHubRepositoryVerificationError.inaccessible)
        #expect(await world.handler().handle(request).succeeded == false)
        #expect(world.added.isEmpty)
    }

    @Test("Repository paths come from owner/repo or a GitHub URL, nothing else")
    func repositoryPaths() {
        #expect(CLICommandHandler.repositoryPath("acme/web") == "acme/web")
        #expect(CLICommandHandler.repositoryPath("https://github.com/acme/web.git") == "acme/web")
        #expect(CLICommandHandler.repositoryPath("github.com/acme/web/pull/3") == "acme/web")
        #expect(CLICommandHandler.repositoryPath("acme") == nil)
        #expect(CLICommandHandler.repositoryPath("acme/web app") == nil)
        #expect(CLICommandHandler.repositoryPath("/web") == nil)
    }

    @Test("repos list and status describe the stores")
    func listAndStatus() async throws {
        let world = World()
        world.repositories[0].defaultPresetId = BuiltInPresets.deepID
        world.repositories[0].reviewProvider = .codex
        let repositories = try #require(await world.handler().handle(CLIRequest(command: .reposList)).repositories)
        #expect(repositories.map(\.repo) == ["acme/web", "acme/old"])
        #expect(repositories[0].defaultPreset == "Deep")
        #expect(repositories[0].provider == "codex")
        #expect(repositories[1].isEnabled == false)

        var finished = QueuedReview(prNumber: "9", prTitle: "Done",
                                    prURL: URL(string: "https://github.com/acme/web/pull/9")!,
                                    repoPath: "acme/web", author: "kim")
        finished.status = .skipped("Too large")
        world.queue = [finished]
        let status = try #require(await world.handler().handle(CLIRequest(command: .status)).status)
        let expected = CLIQueuedReview(pullRequest: "acme/web#9", title: "Done", state: .skipped, detail: "Too large")
        #expect(status.queue == [expected])
    }
}

@Suite("verdi socket")
struct CLICommandServerTests {
    /// Socket paths must stay under 104 bytes, so tests use a short folder of their own
    private func socketPath() throws -> (folder: URL, path: String) {
        let folder = URL(fileURLWithPath: "/tmp").appending(path: "verdi-cli-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (folder, folder.appending(path: "cli.sock").path)
    }

    @Test("A request crosses the socket to the handler and its response comes back")
    func roundTrip() async throws {
        let (folder, path) = try socketPath()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = CLICommandServer()
        try server.start(socketPath: path) { request in
            CLIResponse(succeeded: true, error: "echo \(request.command.rawValue)")
        }
        defer { server.stop() }

        let response = try await Task.detached {
            try CLISocket.send(CLIRequest(command: .status), to: path, timeoutSeconds: 5)
        }.value
        #expect(response == CLIResponse(succeeded: true, error: "echo status"))
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test("A second server does not take a live socket; a stale socket file is replaced")
    func liveAndStaleSockets() async throws {
        let (folder, path) = try socketPath()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = CLICommandServer()
        try first.start(socketPath: path) { _ in CLIResponse(succeeded: true) }
        #expect(throws: CLICommandServer.StartError.alreadyServed(path)) {
            try CLICommandServer().start(socketPath: path) { _ in CLIResponse(succeeded: true) }
        }
        first.stop()
        #expect(!FileManager.default.fileExists(atPath: path))

        // A crash leaves the file behind with nobody listening
        FileManager.default.createFile(atPath: path, contents: Data())
        let second = CLICommandServer()
        try second.start(socketPath: path) { _ in CLIResponse(succeeded: true, error: "second") }
        defer { second.stop() }
        let response = try await Task.detached {
            try CLISocket.send(CLIRequest(command: .version), to: path, timeoutSeconds: 5)
        }.value
        #expect(response.error == "second")
    }

    /// Regression: `stop()` closed the listener under its accept thread. The next server's socket
    /// reused the descriptor number, and the old thread answered with the old handler.
    @Test("A stopped server never answers for the server started after it")
    func stoppedServerStaysSilent() async throws {
        let (folder, path) = try socketPath()
        defer { try? FileManager.default.removeItem(at: folder) }
        for round in 0..<40 {
            let server = CLICommandServer()
            try server.start(socketPath: path) { _ in CLIResponse(succeeded: true, error: "round \(round)") }
            let response = try await Task.detached {
                try CLISocket.send(CLIRequest(command: .version), to: path, timeoutSeconds: 5)
            }.value
            server.stop()
            #expect(response.error == "round \(round)")
        }
    }

    @Test("A request from another protocol version is refused with a reason")
    func versionMismatch() async throws {
        let (folder, path) = try socketPath()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = CLICommandServer()
        try server.start(socketPath: path) { _ in CLIResponse(succeeded: true) }
        defer { server.stop() }
        var request = CLIRequest(command: .status)
        request.version = CLIProtocol.version + 1
        let response = try await Task.detached { try CLISocket.send(request, to: path, timeoutSeconds: 5) }.value
        #expect(response.succeeded == false)
        #expect(response.error?.contains("protocol") == true)
    }

    /// The test process is both sides of the socket, so it stands for a process the app started
    @Test("Commands that write to GitHub are refused for a process the app started, before the handler",
          arguments: [CLIRequest.Command.post, .approve, .comment])
    func writesRefusedForAppProcesses(command: CLIRequest.Command) async throws {
        let (folder, path) = try socketPath()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = CLICommandServer()
        try server.start(socketPath: path) { _ in CLIResponse(succeeded: true, error: "handled") }
        defer { server.stop() }
        let response = try await Task.detached {
            try CLISocket.send(CLIRequest(command: command), to: path, timeoutSeconds: 5)
        }.value
        #expect(response == .failure(CLIPeerOrigin.refusalMessage))
    }

    @Test("A process the app did not start reaches the handler with a write command")
    func writesReachHandlerFromOutside() async throws {
        let (folder, path) = try socketPath()
        defer { try? FileManager.default.removeItem(at: folder) }
        // No process has this id, so the caller's parent chain ends at launchd without meeting it
        let server = CLICommandServer(appProcess: pid_t.max)
        try server.start(socketPath: path) { _ in CLIResponse(succeeded: true, error: "handled") }
        defer { server.stop() }
        let response = try await Task.detached {
            try CLISocket.send(CLIRequest(command: .post), to: path, timeoutSeconds: 5)
        }.value
        #expect(response.error == "handled")
    }

    @Test("A caller that cannot be traced to launchd counts as started by the app")
    func writesRefusedWhenParentUnknown() async throws {
        let (folder, path) = try socketPath()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = CLICommandServer(appProcess: pid_t.max, parentProcess: { _ in nil })
        try server.start(socketPath: path) { _ in CLIResponse(succeeded: true, error: "handled") }
        defer { server.stop() }
        let post = try await Task.detached {
            try CLISocket.send(CLIRequest(command: .post), to: path, timeoutSeconds: 5)
        }.value
        #expect(post == .failure(CLIPeerOrigin.refusalMessage))
        let status = try await Task.detached {
            try CLISocket.send(CLIRequest(command: .status), to: path, timeoutSeconds: 5)
        }.value
        #expect(status.error == "handled", "Commands that write nothing to GitHub stay open to agents")
    }

    @Test("The app and its descendants are recognized through the parent chain")
    func peerOrigin() {
        let parents: [pid_t: pid_t] = [900: 800, 800: 500, 500: 1, 700: 600, 600: 1]
        let parent: CLIPeerOrigin.ParentLookup = { parents[$0] }
        #expect(CLIPeerOrigin.isStartedByApp(peer: 500, app: 500, parent: parent), "the app itself")
        #expect(CLIPeerOrigin.isStartedByApp(peer: 800, app: 500, parent: parent), "a provider process")
        #expect(CLIPeerOrigin.isStartedByApp(peer: 900, app: 500, parent: parent), "a command an agent runs")
        #expect(!CLIPeerOrigin.isStartedByApp(peer: 700, app: 500, parent: parent), "a terminal's shell")
        #expect(!CLIPeerOrigin.isStartedByApp(peer: 1, app: 500, parent: parent))
    }

    @Test("An unreadable caller, a broken chain and an endless chain all count as started by the app")
    func peerOriginFailsClosed() {
        #expect(CLIPeerOrigin.isStartedByApp(peer: nil, app: 500) { _ in 1 })
        #expect(CLIPeerOrigin.isStartedByApp(peer: 0, app: 500) { _ in 1 })
        #expect(CLIPeerOrigin.isStartedByApp(peer: 700, app: 500) { _ in nil }, "the parent exited")
        #expect(CLIPeerOrigin.isStartedByApp(peer: 700, app: 500) { $0 == 700 ? 701 : 700 }, "a loop")
    }

    @Test("A process the app started may read, queue a review and stop one; every other command is refused")
    func refusedCommands() {
        let all: [CLIRequest.Command] = [.version, .review, .prs, .reposList, .reposAdd, .status, .results,
                                         .wait, .stop, .open, .doctor, .reposRemove, .reposSet, .watcher,
                                         .post, .approve, .comment, .skip]
        let refusals = all.map { CLIPeerOrigin.refusal(of: CLIRequest(command: $0), startedByApp: true) }
        let posting = zip(all, refusals).filter { $0.1 == CLIPeerOrigin.refusalMessage }.map(\.0)
        let settings = zip(all, refusals).filter { $0.1 == CLIPeerOrigin.settingsRefusalMessage }.map(\.0)
        let allowed = zip(all, refusals).filter { $0.1 == nil }.map(\.0)
        #expect(posting == [.post, .approve, .comment])
        #expect(settings == [.reposAdd, .reposRemove, .reposSet, .skip])
        #expect(allowed == [.version, .review, .prs, .reposList, .status, .results, .wait, .stop, .open,
                            .doctor, .watcher])
        #expect(all.allSatisfy { CLIPeerOrigin.refusal(of: CLIRequest(command: $0), startedByApp: false) == nil })
    }

    @Test("The watcher's state is readable by a process the app started; pause, resume and check are refused")
    func watcherActionsRefused() {
        func refusal(_ action: CLIRequest.WatcherAction?, startedByApp: Bool = true) -> String? {
            var request = CLIRequest(command: .watcher)
            request.watcherAction = action
            return CLIPeerOrigin.refusal(of: request, startedByApp: startedByApp)
        }
        #expect(refusal(nil) == nil)
        #expect(refusal(.status) == nil)
        for action in [CLIRequest.WatcherAction.pause, .resume, .check] {
            #expect(refusal(action) == CLIPeerOrigin.settingsRefusalMessage)
            #expect(refusal(action, startedByApp: false) == nil)
        }
    }

    /// The test process is both sides of the socket, so it stands for a process the app started
    @Test("A command that changes settings is refused for a process the app started, before the handler")
    func settingsChangesRefusedForAppProcesses() async throws {
        let (folder, path) = try socketPath()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = CLICommandServer()
        try server.start(socketPath: path) { _ in CLIResponse(succeeded: true, error: "handled") }
        defer { server.stop() }
        var watch = CLIRequest(command: .reposSet)
        watch.repo = "acme/app"
        watch.watch = true
        var resume = CLIRequest(command: .watcher)
        resume.watcherAction = .resume
        for request in [watch, resume, CLIRequest(command: .skip)] {
            let response = try await Task.detached {
                try CLISocket.send(request, to: path, timeoutSeconds: 5)
            }.value
            #expect(response == .failure(CLIPeerOrigin.settingsRefusalMessage))
        }
        let state = try await Task.detached {
            try CLISocket.send(CLIRequest(command: .watcher), to: path, timeoutSeconds: 5)
        }.value
        #expect(state.error == "handled")
    }

    @Test("The real parent lookup walks from this process to launchd")
    func liveParentLookup() {
        #expect(CLIPeerOrigin.parentProcess(getpid()) == getppid())
        #expect(!CLIPeerOrigin.isStartedByApp(peer: getpid(), app: pid_t.max, parent: CLIPeerOrigin.parentProcess))
        #expect(CLIPeerOrigin.isStartedByApp(peer: getpid(), app: getppid(), parent: CLIPeerOrigin.parentProcess))
    }

    @Test("Responses print as stable JSON and as readable text")
    func output() {
        let response = CLIResponse(succeeded: true, review: CLIReviewResult(items: [
            CLIReviewItem(pullRequest: "acme/web#1", url: "https://github.com/acme/web/pull/1", title: "Fix",
                          outcome: .queued),
            CLIReviewItem(pullRequest: "acme/web#2", url: "https://github.com/acme/web/pull/2", title: nil,
                          outcome: .skippedReviewed, detail: "reviewed 1 Dec")
        ], ignoredLinkCount: 0))
        let json = CLIOutput.json(response)
        #expect(json.contains("\"outcome\" : \"skipped-reviewed\""))
        #expect(json.contains("https://github.com/acme/web/pull/1"), "URLs keep their slashes unescaped")
        let text = CLIOutput.text(response)
        #expect(text.contains("queued       acme/web#1  Fix"))
        #expect(text.contains("1 queued."))
        #expect(text.contains("--again"))
        #expect(CLIOutput.text(.failure("No preset")) == "Error: No preset")
    }

    @Test("The socket path is refused when macOS cannot hold it")
    func pathTooLong() {
        let path = "/tmp/" + String(repeating: "a", count: 120)
        #expect(throws: CLISocket.Failure.pathTooLong(path)) { _ = try CLISocket.address(for: path) }
    }
}

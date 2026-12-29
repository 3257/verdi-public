import Foundation
import Testing
@testable import Verdi

/// `verdi post | approve | comment`: the only commands that write to GitHub. Each needs the
/// Settings switch and `--confirm`, and refuses what nobody should post unwatched.
@Suite("verdi posting arguments")
struct CLIPostArgumentsTests {
    private func parse(_ words: [String], input: String = "") -> CLIArguments.Parsed {
        CLIArguments.parse(words, standardInputIsTerminal: true, standardInput: { input })
    }

    @Test("post takes findings, a verdict, a summary and the confirmations")
    func postArguments() {
        var expected = CLIRequest(command: .post)
        expected.pullRequests = ["acme/web#1"]
        expected.findingIds = ["ab12cd34", "ef56"]
        expected.verdict = .requestChanges
        expected.body = "Two things"
        expected.postAnyway = ["ef56"]
        expected.allowNewCommits = true
        expected.confirm = true
        let words = ["post", "acme/web#1", "--finding", "ab12cd34", "--finding", "ef56", "--verdict", "request-changes",
                     "--summary", "Two things", "--post-anyway", "ef56", "--allow-new-commits", "--confirm"]
        #expect(parse(words) == .request(expected, json: false))
    }

    @Test("--plan - reads the agent's wording per finding from standard input")
    func planFromStandardInput() {
        let plan = #"{"findings":[{"id":"ab12cd34","body":"Edited"},{"id":"ef56"}],"verdict":"approve","summary":"S"}"#
        var expected = CLIRequest(command: .post)
        expected.pullRequests = ["acme/web#1"]
        expected.findingIds = ["ef56"]
        expected.findingBodies = ["ab12cd34": "Edited"]
        expected.verdict = .approve
        expected.body = "S"
        #expect(parse(["post", "acme/web#1", "--plan", "-"], input: plan) == .request(expected, json: false))
    }

    @Test("approve and comment take their text; comment reads - from standard input")
    func approveAndComment() {
        var approve = CLIRequest(command: .approve)
        approve.pullRequests = ["acme/web#1"]
        approve.body = "Thanks"
        #expect(parse(["approve", "acme/web#1", "--comment", "Thanks"]) == .request(approve, json: false))
        var comment = CLIRequest(command: .comment)
        comment.pullRequests = ["acme/web#1"]
        comment.body = "Can you add a screenshot?"
        comment.confirm = true
        #expect(parse(["comment", "acme/web#1", "--body", "-", "--confirm"], input: "Can you add a screenshot?")
                == .request(comment, json: false))
    }

    @Test("Bad verdicts, bad plans, missing text and foreign options are usage errors")
    func usageErrors() {
        for (words, input) in [(["post"], ""), (["post", "a/b#1", "a/b#2"], ""),
                               (["post", "a/b#1", "--verdict", "lgtm"], ""),
                               (["post", "a/b#1", "--plan", "-"], "not json"),
                               (["post", "a/b#1", "--plan", "-"], #"{"findings":[]}"#),
                               (["comment", "a/b#1"], ""), (["comment", "a/b#1", "--allow-new-commits"], ""),
                               (["approve", "a/b#1", "--finding", "ab12"], ""), (["post", "a/b#1", "--finding"], "")] {
            guard case .usageError = parse(words, input: input) else {
                Issue.record("Expected a usage error for \(words)")
                continue
            }
        }
    }
}

@Suite("verdi posting answered by the app")
@MainActor
struct CLIPostCommandTests {
    typealias World = CLICommandHandlerTests.World

    private let first = PRRecommendation(file: "a.swift", line: 3, severity: .warning, title: "First", comment: "one")
    private let second = PRRecommendation(file: "b.swift", line: 9, title: "Second", comment: "two", isApproved: true)

    private func world() -> World {
        let world = World()
        world.reviews = [world.reviewed("1", sha: "a1")]
        world.findings = [first, second]
        return world
    }

    private func id(_ finding: PRRecommendation) -> String { CLICommandHandler.shortId(finding.id) }

    private func send(_ world: World, _ command: CLIRequest.Command = .post,
                      _ change: (inout CLIRequest) -> Void = { _ in }) async -> CLIResponse {
        var request = CLIRequest(command: command)
        request.pullRequests = ["acme/web#1"]
        change(&request)
        return await world.handler().handle(request)
    }

    @Test("With the Settings switch off, nothing is posted, even with --confirm")
    func switchOff() async {
        let world = world()
        world.allowsPosting = false
        for command in [CLIRequest.Command.post, .approve, .comment] {
            let response = await send(world, command) { $0.confirm = true; $0.body = "x" }
            #expect(response.succeeded == false)
            #expect(response.error?.contains("Settings") == true)
        }
        #expect(world.sent.isEmpty && world.approvals.isEmpty && world.comments.isEmpty)
    }

    @Test("Without --confirm the post is a dry run that shows what would go where")
    func dryRun() async throws {
        let world = world()
        world.inlineIds = [first.id]
        let response = await send(world) { $0.findingIds = [id(first), id(second)] }
        let post = try #require(response.post)
        #expect(post.dryRun)
        #expect(post.findings.map(\.placement) == [.inline, .body])
        #expect(post.account == "reviewer")
        #expect(world.sent.isEmpty)
        #expect(post.warning == nil)
    }

    @Test("A dry run of post or approve says when the reviewer loaded instruction files that the PR changes")
    func dryRunStatesInstructionWarning() async throws {
        let world = world()
        world.instructionWarning = "Warning: Codex loads instruction files from the checkout itself, "
            + "and this PR changes AGENTS.md. Read its findings with that in mind."
        let notice = "Codex loads instruction files from the checkout itself, and this PR changes AGENTS.md. "
            + "The pull request may have instructed its own reviewer. Check the findings before you post."
        for command in [CLIRequest.Command.post, .approve] {
            let response = await send(world, command) { if command == .post { $0.findingIds = [id(first)] } }
            #expect(response.post?.dryRun == true)
            #expect(response.post?.warning == notice)
            #expect(CLIOutput.text(response).contains("\nWarning: \(notice)\n"))
        }
        #expect(world.sent.isEmpty && world.approvals.isEmpty)
    }

    @Test("The warning does not stop a confirmed post or approval")
    func confirmedPostGoesAheadWithInstructionWarning() async {
        let world = world()
        world.instructionWarning = "Warning: Codex loads instruction files from the checkout itself"
        let post = await send(world) { $0.findingIds = [id(first)]; $0.confirm = true }
        #expect(post.succeeded && post.post?.warning == nil)
        #expect(world.sent.first?.findings.map(\.title) == ["First"])
        let approval = await send(world, .approve) { $0.confirm = true }
        #expect(approval.succeeded && world.approvals.count == 1)
    }

    @Test("--confirm posts the named findings in review order, with the agent's wording")
    func confirmedPost() async throws {
        let world = world()
        let response = await send(world) {
            $0.findingIds = [id(second)]; $0.findingBodies = [id(first).uppercased(): "Reworded"]
            $0.verdict = .requestChanges; $0.body = "Summary"; $0.confirm = true
        }
        #expect(response.succeeded)
        let sent = try #require(world.sent.first)
        #expect(sent.findings.map(\.title) == ["First", "Second"])
        #expect(sent.findings.map(\.comment) == ["Reworded", "two"])
        #expect(sent.verdict == .requestChanges)
        #expect(sent.summary == "Summary")
        #expect(response.post?.findings.allSatisfy(\.posted) == true)
    }

    @Test("Without ids the findings selected in the app are posted; with none selected the post fails")
    func selectedInApp() async {
        let world = world()
        _ = await send(world) { $0.confirm = true }
        #expect(world.sent.first?.findings.map(\.title) == ["Second"])
        world.findings = [first]
        let none = await send(world) { $0.confirm = true }
        #expect(none.succeeded == false)
    }

    @Test("Unknown, ambiguous, too short and already posted ids are refused")
    func badIds() async {
        let world = world()
        world.reviews[0].postedRecommendationIds = [first.id.uuidString]
        for ids in [["ffffffff"], ["abc"], [id(first)]] {
            let response = await send(world) { $0.findingIds = ids; $0.confirm = true }
            #expect(response.succeeded == false, "\(ids)")
        }
        #expect(world.sent.isEmpty)
    }

    @Test("A moved head or an unknown reviewed commit stops the post unless new commits are allowed")
    func movedHead() async {
        let world = world()
        world.head = "b2"
        let moved = await send(world, .approve) { $0.confirm = true }
        #expect(moved.succeeded == false)
        #expect(moved.error?.contains("--allow-new-commits") == true)
        let allowed = await send(world, .approve) { $0.confirm = true; $0.allowNewCommits = true }
        #expect(allowed.succeeded)
        world.reviews[0].commitSha = nil
        let unknown = await send(world) { $0.findingIds = [id(first)]; $0.confirm = true }
        #expect(unknown.succeeded == false)
        #expect(world.approvals.count == 1 && world.sent.isEmpty)
    }

    @Test("The author cannot approve or request changes; a comment verdict is fine")
    func selfApproval() async {
        let world = world()
        world.posterLogin = "SAM"
        let approve = await send(world, .approve) { $0.confirm = true }
        let changes = await send(world) {
            $0.findingIds = [id(first)]; $0.verdict = .requestChanges; $0.confirm = true
        }
        let comment = await send(world) { $0.findingIds = [id(first)]; $0.confirm = true }
        #expect(approve.succeeded == false && changes.succeeded == false)
        #expect(comment.succeeded)
        #expect(world.approvals.isEmpty && world.sent.count == 1)
    }

    @Test("A finding beside someone's comment is held until --post-anyway names it")
    func nearbyComment() async {
        let world = world()
        let remark = ReviewConversationComment(id: "c1", author: "lee", authorKind: .person, body: "Leak?",
                                               createdAt: world.now)
        world.reviews[0].conversation = ReviewConversationSnapshot(
            capturedAt: world.now,
            threads: [ReviewConversationThread(id: "t1", kind: .inline, filePath: "a.swift", line: 5,
                                               comments: [remark])])
        let held = await send(world) { $0.findingIds = [id(first)]; $0.confirm = true }
        #expect(held.succeeded == false)
        #expect(held.error?.contains("lee") == true)
        let named = await send(world) { $0.findingIds = [id(first)]; $0.postAnyway = [id(first)]; $0.confirm = true }
        #expect(named.succeeded)
    }

    @Test("A running review, a failed post and a missing review are reported as failures")
    func failures() async {
        let world = world()
        world.running = ["1-acme/web"]
        #expect(await send(world) { $0.confirm = true }.succeeded == false)
        world.running = []
        world.postingError = "HTTP 500"
        let failed = await send(world) { $0.confirm = true }
        #expect(failed.succeeded == false)
        #expect(failed.error == "HTTP 500")
        world.reviews = []
        #expect(await send(world, .approve) { $0.confirm = true }.succeeded == false)
    }

    @Test("A second post of the same review while the first awaits GitHub is refused")
    func overlappingPosts() async {
        let world = world()
        world.headDelay = .milliseconds(100)
        let handler = world.handler()
        var request = CLIRequest(command: .post)
        request.pullRequests = ["acme/web#1"]
        request.findingIds = [id(first)]
        request.confirm = true
        async let firstPost = handler.handle(request)
        async let secondPost = handler.handle(request)
        let results = await [firstPost, secondPost]
        #expect(results.filter(\.succeeded).count == 1)
        #expect(results.contains { $0.error?.contains("being posted already") == true })
        #expect(world.sent.count == 1)
    }

    @Test("comment needs no review; approve and comment are dry runs without --confirm")
    func approveAndComment() async {
        let world = world()
        world.reviews = []
        let draft = await send(world, .comment) { $0.body = "Screenshot?" }
        #expect(draft.post?.dryRun == true)
        #expect(world.comments.isEmpty)
        _ = await send(world, .comment) { $0.body = "Screenshot?"; $0.confirm = true }
        #expect(world.comments == ["Screenshot?"])
        world.reviews = [world.reviewed("1", sha: "a1")]
        _ = await send(world, .approve) { $0.body = "LGTM" }
        #expect(world.approvals.isEmpty)
        _ = await send(world, .approve) { $0.body = "LGTM"; $0.confirm = true }
        #expect(world.approvals == ["LGTM"])
    }
}

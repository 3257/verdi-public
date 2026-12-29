import Foundation
import Testing
@testable import Verdi

/// `verdi skip`: local only, and recorded where the review screen's skip reasons are
@Suite("verdi skip arguments")
struct CLISkipArgumentsTests {
    private func parse(_ words: [String], input: String = "") -> CLIArguments.Parsed {
        CLIArguments.parse(words, standardInputIsTerminal: true, standardInput: { input })
    }

    @Test("skip takes one pull request, findings and an optional reason")
    func skipArguments() {
        var expected = CLIRequest(command: .skip)
        expected.pullRequests = ["acme/web#1"]
        expected.findingIds = ["ab12cd34", "ef56"]
        expected.reason = "pre-existing"
        let words = ["skip", "acme/web#1", "--finding", "ab12cd34", "--finding", "ef56", "--reason", "pre-existing"]
        #expect(parse(words) == .request(expected, json: false))
        expected.reason = nil
        expected.findingIds = ["ab12cd34"]
        #expect(parse(["skip", "acme/web#1", "--finding", "ab12cd34", "--json"]) == .request(expected, json: true))
    }

    @Test("--reason - reads standard input")
    func reasonFromStandardInput() {
        var expected = CLIRequest(command: .skip)
        expected.pullRequests = ["acme/web#1"]
        expected.findingIds = ["ab12"]
        expected.reason = "Too noisy"
        #expect(parse(["skip", "acme/web#1", "--finding", "ab12", "--reason", "-"], input: "Too noisy\n")
                == .request(expected, json: false))
    }

    @Test("No pull request, two, no finding, a missing value or a posting option are usage errors")
    func usageErrors() {
        for words in [["skip"], ["skip", "a/b#1", "a/b#2", "--finding", "ab12"], ["skip", "a/b#1"],
                      ["skip", "a/b#1", "--finding"], ["skip", "a/b#1", "--finding", "ab12", "--confirm"],
                      ["skip", "a/b#1", "--finding", "ab12", "--verdict", "approve"]] {
            guard case .usageError = parse(words) else {
                Issue.record("Expected a usage error for \(words)")
                continue
            }
        }
    }

    @Test("The help text lists skip")
    func helpListsSkip() {
        #expect(CLIArguments.usage.contains("verdi skip <pr> --finding ID… [--reason TEXT]"))
    }
}

@Suite("verdi skip answered by the app")
@MainActor
struct CLISkipCommandTests {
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

    private func send(_ world: World, _ ids: [String], reason: String? = nil) async -> CLIResponse {
        var request = CLIRequest(command: .skip)
        request.pullRequests = ["acme/web#1"]
        request.findingIds = ids
        request.reason = reason
        return await world.handler().handle(request)
    }

    @Test("Skip needs neither the posting switch nor --confirm and records each finding once")
    func skipsWithoutSwitch() async {
        let world = world()
        world.allowsPosting = false
        let response = await send(world, [id(first), id(second).uppercased(), id(first)], reason: "pre-existing")
        #expect(response.succeeded)
        #expect(world.skips.map(\.finding.id) == [first.id, second.id])
        #expect(world.skips.allSatisfy { $0.reason == "Skipped: pre-existing" })
        #expect(world.sent.isEmpty)
    }

    @Test("Without --reason the reason says the skip came from the command line")
    func defaultReason() async {
        let world = world()
        _ = await send(world, [id(first)])
        #expect(world.skips.first?.reason == CLISkip.defaultReason)
    }

    @Test("An unknown id lists the valid ids and changes nothing, even beside a valid one")
    func unknownId() async {
        let world = world()
        let response = await send(world, [id(first), "ffffffff"])
        #expect(response.succeeded == false)
        #expect(response.error?.contains("ffffffff") == true)
        #expect(response.error?.contains(id(first)) == true && response.error?.contains(id(second)) == true)
        #expect(world.skips.isEmpty)
        let short = await send(world, ["abc"])
        #expect(short.succeeded == false && world.skips.isEmpty)
    }

    @Test("A posted finding cannot be skipped, and nothing else changes")
    func alreadyPosted() async {
        let world = world()
        world.reviews[0].postedRecommendationIds = [first.id.uuidString]
        let response = await send(world, [id(second), id(first)])
        #expect(response.succeeded == false)
        #expect(response.error?.contains("posted already") == true)
        #expect(world.skips.isEmpty)
    }

    @Test("A finding skipped before is a no-op with a message")
    func alreadySkipped() async {
        let world = world()
        world.reviews[0].rejectedRecommendationIds = [first.id.uuidString]
        let response = await send(world, [id(first)])
        #expect(response.succeeded)
        #expect(response.message?.contains("Already skipped") == true)
        #expect(world.skips.isEmpty)
        let mixed = await send(world, [id(first), id(second)])
        #expect(mixed.message?.contains("Skipped \(id(second))") == true)
        #expect(world.skips.map(\.finding.id) == [second.id])
    }

    @Test("A review that does not exist or an unnamed pull request fails")
    func noReview() async {
        let world = world()
        world.reviews = []
        #expect(await send(world, [id(first)]).succeeded == false)
        var request = CLIRequest(command: .skip)
        request.findingIds = [id(first)]
        #expect(await world.handler().handle(request).succeeded == false)
    }

    private final class MemoryStorage: StorageProvider, @unchecked Sendable {
        var data: Data?
        func load() throws -> Data? { data }
        func save(_ data: Data) throws { self.data = data }
    }

    @Test("The skip reaches the stores the review screen's skip reason writes, and results shows it dismissed")
    func reachesTheSameStores() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "cli-skip-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let reviews = ReviewedPRStore(storage: MemoryStorage(), reviewsDirectory: directory)
        let feedback = FeedbackStore(storage: MemoryStorage())
        let world = world()
        reviews.add(world.reviews[0])
        let review = world.reviews[0]

        var dependencies = world.handler().dependencies
        dependencies.reviews = { reviews.reviewedPRs }
        dependencies.posting.skipFinding = { review, finding, reason in
            CLISkip.record(finding, reason: reason, review: review, store: reviews, feedbackStore: feedback)
        }
        let handler = CLICommandHandler(dependencies: dependencies)
        var request = CLIRequest(command: .skip)
        request.pullRequests = ["acme/web#1"]
        request.findingIds = [id(first)]
        request.reason = "wrong"
        #expect(await handler.handle(request).succeeded)

        // The review's own record, which the ledger and calibration report count
        #expect(reviews.reviewedPRs.first { $0.id == review.id }?.rejectedRecommendationIds == [first.id.uuidString])
        // The feedback history, which review memory is built from
        let rejection = try #require(feedback.liveRejectedRecommendations.first)
        #expect(rejection.reason == "Skipped: wrong")
        #expect(rejection.reviewId == review.id)
        #expect(rejection.repoPath == "acme/web")
        // The same record the screen's skip reason writes for the same finding
        let screenFeedback = FeedbackStore(storage: MemoryStorage())
        SkipReason.wrong.record([first], target: RejectionTarget(repoPath: "acme/web", review: review,
                                                                 reviewStore: nil), feedbackStore: screenFeedback)
        #expect(screenFeedback.liveRejectedRecommendations.first?.reason == rejection.reason)

        var results = CLIRequest(command: .results)
        results.pullRequests = ["acme/web#1"]
        let listed = try #require(await handler.handle(results).results)
        #expect(listed.findings.map(\.state) == [.dismissed, .selected])
        // A second skip changes nothing
        let again = await handler.handle(request)
        #expect(again.message?.contains("Already skipped") == true)
        #expect(feedback.liveRejectedRecommendations.count == 1)
    }
}

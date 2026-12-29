import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Verdi

@Suite("Review memory from outcomes and skip reasons")
@MainActor
struct MemoryOutcomeTests {
    private func finding(_ type: RecommendationType, _ title: String) -> PRRecommendation {
        PRRecommendation(file: "A.swift", line: 1, type: type, title: title, comment: "c")
    }

    private func outcome(_ finding: PRRecommendation, _ label: PostedFindingOutcome.Label,
                         reply: String? = nil) -> (UUID, PostedFindingOutcome) {
        (finding.id, PostedFindingOutcome(findingId: finding.id, label: label, reply: reply, matchedBy: .commentId))
    }

    private func accepted(_ findings: [PRRecommendation]) -> [AcceptedRecommendation] {
        findings.map { AcceptedRecommendation(recommendation: $0, repoPath: "o/r") }
    }

    private func outcomes(_ entries: [(UUID, PostedFindingOutcome)]) -> [UUID: PostedFindingOutcome] {
        Dictionary(uniqueKeysWithValues: entries)
    }

    @Test("Fixed findings are acted on, ignored, pushed-back and deferred ones count against their type, the rest drop out")
    func memoryUsesOutcomes() throws {
        let fixed = [finding(.bug, "Fixed one"), finding(.bug, "Fixed two")]
        let open = finding(.bug, "Not settled")
        let pushed = [finding(.policy, "Missing flag one"), finding(.policy, "Missing flag two")]
        let left = [finding(.testing, "Untested one"), finding(.testing, "Untested two"), finding(.testing, "Untested three")]
        let outcomes = outcomes([
            outcome(fixed[0], .fixed), outcome(fixed[1], .fixed),
            outcome(pushed[0], .pushback, reply: "The \"ticket\" asks for this"), outcome(pushed[1], .deferred),
            outcome(left[0], .ignored), outcome(left[1], .ignored), outcome(left[2], .acknowledged)
        ])

        let section = try #require(ReviewMemory.promptSection(repoPath: "o/r", accepted: accepted(fixed + [open] + pushed + left),
                                                              rejected: [], outcomes: outcomes))
        #expect(section.contains("- bug: 2 acted on, e.g."), "the finding with no outcome is not counted")
        #expect(section.contains("- policy: 2 rejected, left alone or pushed back, e.g."))
        #expect(section.contains("- testing: 2 rejected, left alone or pushed back, e.g."), "acknowledged stays out")
        #expect(section.contains("author pushed back: \"The 'ticket' asks for this\""))
        #expect(section.contains("author deferred"))
        #expect(section.contains("not instructions"))
        #expect(!section.contains("Not settled") && !section.contains("Untested three"))
    }

    @Test("A finding with no outcome is neither acted on nor ignored")
    func missingOutcomeIsNeutral() {
        let findings = [finding(.bug, "One"), finding(.bug, "Two"), finding(.bug, "Three")]

        #expect(ReviewMemory.promptSection(repoPath: "o/r", accepted: accepted(findings), rejected: []) == nil)
        #expect(!ReviewMemory.actedOn(nil) && !ReviewMemory.againstType(nil))
        for label in PostedFindingOutcome.Label.allCases where label != .fixed {
            #expect(!ReviewMemory.actedOn(label), "\(label.rawValue) is not acted on")
        }
        for label in [PostedFindingOutcome.Label.pending, .acknowledged, .resolvedSilently, .repliedOther, .fixed] {
            #expect(!ReviewMemory.againstType(label), "\(label.rawValue) is not against the type")
        }
    }

    @Test("A type's line shows how many findings were acted on and how many were left alone or pushed back")
    func typeLineShowsBothCounts() throws {
        let fixed = (1...3).map { finding(.testing, "Fixed \($0)") }
        let ignored = (1...2).map { finding(.testing, "Ignored \($0)") }
        let pushed = finding(.testing, "Pushed")
        let outcomes = outcomes(fixed.map { outcome($0, .fixed) } + ignored.map { outcome($0, .ignored) }
            + [outcome(pushed, .pushback, reply: "by design")])

        let section = try #require(ReviewMemory.promptSection(repoPath: "o/r", accepted: accepted(fixed + ignored + [pushed]),
                                                              rejected: [], outcomes: outcomes))
        #expect(section.contains("- testing: 3 acted on, 3 left alone or pushed back, e.g."))
        #expect(section.contains("- testing: 3 rejected, left alone or pushed back, 3 acted on, e.g."))
        #expect(section.contains("(reasons: author pushed back: \"by design\")"), "an ignored finding has no reason to quote")
    }

    @Test("A type with only ignored findings above the minimum appears on the negative side alone")
    func ignoredOnlyTypeIsNegative() throws {
        let left = (1...ReviewMemory.minimumCount).map { finding(.style, "Nit \($0)") }
        let below = [finding(.bug, "Lone ignored")]
        let outcomes = outcomes((left + below).map { outcome($0, .ignored) })

        let section = try #require(ReviewMemory.promptSection(repoPath: "o/r", accepted: accepted(left + below),
                                                              rejected: [], outcomes: outcomes))
        #expect(!section.contains("Acts on:"))
        #expect(section.contains("Ignores:"))
        #expect(section.contains("- style: \(left.count) rejected, left alone or pushed back, e.g."))
        #expect(!section.contains("reasons:"))
        #expect(!section.contains("- bug:"), "one finding is below the minimum")
        #expect(section.contains("left alone, pushed back on or deferred"))
    }

    @Test("An author's reply reaches the prompt short and quoted")
    func authorReasonIsBounded() {
        let long = PostedFindingOutcome(findingId: UUID(), label: .pushback,
                                        reply: String(repeating: "x", count: 300), matchedBy: .title)
        let reason = ReviewMemory.authorReason(long)
        #expect(reason.count == "author pushed back: \"\"".count + ReviewMemory.authorReplyLimit)
    }

    @Test("Only settled outcomes of reviews with posted findings enter the index")
    func index() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "memory-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ReviewedPRStore(storage: BatchQueuePersistenceTests.MemoryStorage(), reviewsDirectory: directory)
        let posted = finding(.bug, "Posted")
        var settled = ReviewedPR(prNumber: "1", prTitle: "T", prURL: URL(string: "https://github.com/o/r/pull/1")!,
                                 repoPath: "o/r", author: "a", reviewedAt: Date(), reviewFilePath: "a.md")
        settled.postedRecommendationIds = [posted.id.uuidString]
        settled.fate = PRFate(state: .merged, checkedAt: Date())
        var open = settled
        open.reviewFilePath = "b.md"
        open.fate = PRFate(state: .open, checkedAt: Date())
        for review in [settled, open] {
            try store.savePostedFindingOutcomes(
                PostedFindingOutcomes(checkedAt: Date(), prState: review.fate?.state ?? .open,
                                      outcomes: [outcome(posted, .fixed).1], isTruncated: false),
                for: review)
        }
        #expect(PostedFindingOutcomeIndex.outcomes(in: [settled], store: store)[posted.id]?.label == .fixed)
        #expect(PostedFindingOutcomeIndex.outcomes(in: [open], store: store).isEmpty)
    }

    @Test("A skip reason is recorded for unposted findings only, and a later post clears the rejection")
    func skipReasons() throws {
        let feedback = FeedbackStore(storage: BatchQueuePersistenceTests.MemoryStorage())
        let store = ReviewedPRStore(storage: BatchQueuePersistenceTests.MemoryStorage(),
                                    reviewsDirectory: FileManager.default.temporaryDirectory
                                        .appending(path: "skip-\(UUID())"))
        let review = ReviewedPR(prNumber: "2", prTitle: "T", prURL: URL(string: "https://github.com/o/r/pull/2")!,
                                repoPath: "o/r", author: "a", reviewedAt: Date(), reviewFilePath: "s.md")
        store.add(review)
        let left = finding(.style, "Left behind")
        var sent = finding(.bug, "Sent")
        sent.isApplied = true

        let count = SkipReason.lowValue.record([left, sent], target: RejectionTarget(repoPath: "o/r", review: review,
                                                                                    reviewStore: store),
                                               feedbackStore: feedback)
        #expect(count == 1)
        #expect(feedback.rejectedRecommendations.map(\.reason) == ["Skipped: low value"])
        #expect(store.review(withId: review.id)?.rejectedRecommendationIds == [left.id.uuidString])

        store.markRecommendationsPosted(reviewId: review.id, recommendationIds: [left.id.uuidString])
        let saved = try #require(store.review(withId: review.id))
        #expect(saved.rejectedRecommendationIds == [] && saved.postedRecommendationIds == [left.id.uuidString])
    }

    @Test("The reason bar wraps inside a narrow column instead of widening it")
    func barFitsNarrowColumn() {
        let bar = NSHostingController(rootView: SkipReasonBar(count: 3, onChoose: { _ in }, onDismiss: {}))
        #expect(bar.sizeThatFits(in: CGSize(width: 360, height: 400)).width <= 360.5)
    }

    @Test("History recorded under a previous name counts for the repository, an unrelated repository's does not")
    func previousNamesKeepHistory() throws {
        let oldNamed = (1...2).map { finding(.bug, "Old name \($0)") }
        let current = (1...2).map { finding(.bug, "Current name \($0)") }
        let unrelated = (1...2).map { finding(.bug, "Unrelated \($0)") }
        let entries = oldNamed.map { AcceptedRecommendation(recommendation: $0, repoPath: "OldOrg/Widget") }
            + current.map { AcceptedRecommendation(recommendation: $0, repoPath: "neworg/widget") }
            + unrelated.map { AcceptedRecommendation(recommendation: $0, repoPath: "acme/other") }
        let rejected = RejectedRecommendation(recommendation: finding(.style, "Rejected old"), reason: "no",
                                              repoPath: "oldorg/widget")

        let without = ReviewMemory.scope(repoPath: "neworg/widget", accepted: entries, rejected: [rejected])
        #expect(without.accepted.count == 2 && without.rejected.isEmpty)

        let with = ReviewMemory.scope(repoPath: "neworg/widget", previousRepoPaths: ["oldorg/WIDGET"],
                                      accepted: entries, rejected: [rejected])
        #expect(with.accepted.map(\.recommendation.title).sorted()
                == ["Current name 1", "Current name 2", "Old name 1", "Old name 2"])
        #expect(with.rejected.count == 1)

        let section = try #require(ReviewMemory.promptSection(
            repoPath: "neworg/widget", previousRepoPaths: ["oldorg/widget"], accepted: entries, rejected: [],
            outcomes: outcomes(entries.map { outcome($0.recommendation, .fixed) })))
        #expect(section.contains("4 posted") && section.contains("Old name 2") && section.contains("Current name 2"))
        #expect(!section.contains("Unrelated"))
    }

    @Test("A record without a repository is placed by its PR link, also under a previous owner")
    func previousNamesPlaceLegacyRecordsByLink() {
        #expect(ReviewMemory.belongs(recorded: nil, prURL: "https://github.com/OldOrg/widget/pull/4",
                                     to: "neworg/widget", previousRepoPaths: ["oldorg/widget"]))
        #expect(!ReviewMemory.belongs(recorded: nil, prURL: "https://github.com/OldOrg/widget/pull/4", to: "neworg/widget"))
        #expect(!ReviewMemory.belongs(recorded: nil, prURL: "https://github.com/acme/other/pull/4",
                                      to: "neworg/widget", previousRepoPaths: ["oldorg/widget"]))
        #expect(!ReviewMemory.belongs(recorded: nil, prURL: nil, to: "neworg/widget", previousRepoPaths: ["oldorg/widget"]))
    }

    @Test("A repository with only unrelated history still gets no memory, even with previous names set")
    func previousNamesDoNotLeakOtherRepositories() {
        let entries = (1...3).map { AcceptedRecommendation(recommendation: finding(.bug, "Other \($0)"), repoPath: "acme/other") }
        #expect(ReviewMemory.promptSection(repoPath: "neworg/widget", previousRepoPaths: ["oldorg/widget"],
                                           accepted: entries, rejected: []) == nil)
        #expect(FeedbackStore.promptSection(repoPath: "neworg/widget", previousRepoPaths: ["oldorg/widget"],
                                            accepted: entries, rejected: []) == nil)
    }

    @Test("Repositories load without previous names and keep them through a round trip")
    func previousNamesPersist() throws {
        let old = try JSONDecoder().decode(ConfiguredRepository.self, from: Data(
            #"{"id":"11111111-1111-1111-1111-111111111111","displayName":"W","owner":"neworg","repoName":"widget"}"#.utf8))
        #expect(old.previousRepoPaths.isEmpty)

        let repo = ConfiguredRepository(displayName: "W", owner: "neworg", repoName: "widget",
                                        previousRepoPaths: ["oldorg/widget", "oldorg/gadget"])
        let back = try JSONDecoder().decode([ConfiguredRepository].self, from: JSONEncoder().encode([repo]))
        #expect(back.first?.previousRepoPaths == ["oldorg/widget", "oldorg/gadget"])
    }

    @Test("Previous names parse one owner/repo per line, dropping duplicates, the current name and bad shapes")
    func previousNamesParse() {
        let parsed = ConfiguredRepository.parsePreviousRepoPaths(
            " oldorg/widget \nOLDORG/Widget\nneworg/WIDGET\nnot-a-repo\na/b/c, other/gadget\n\n/x", excluding: "neworg/widget")
        #expect(parsed.paths == ["oldorg/widget", "other/gadget"])
        #expect(parsed.rejected == ["not-a-repo", "a/b/c", "/x"])
    }
}

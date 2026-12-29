import Foundation
import Testing
@testable import Verdi

@Suite("Posted finding outcomes")
@MainActor
struct PostedFindingOutcomeTests {
    private func comment(_ login: String?, _ body: String, id: Int? = nil,
                         bot: Bool = false) -> ReviewThreadRecord.Comment {
        ReviewThreadRecord.Comment(databaseId: id, login: login, isBot: bot, body: body)
    }

    private func thread(_ replies: [String], resolved: Bool = false, outdated: Bool = false,
                        first: ReviewThreadRecord.Comment? = nil) -> ReviewThreadRecord {
        ReviewThreadRecord(isResolved: resolved, isOutdated: outdated,
                           comments: [first ?? comment("me", "Finding")] + replies.map { comment("author", $0) })
    }

    private func label(_ thread: ReviewThreadRecord, open: Bool = false) -> PostedFindingOutcome.Label {
        PostedFindingOutcomeLabeler.label(thread, poster: "Me", prIsOpen: open).label
    }

    @Test("Replies and thread state map to one label, pushback first")
    func labels() {
        #expect(label(thread(["This is intentional, the ticket asks for it"])) == .pushback)
        #expect(label(thread(["Will handle in a follow-up"])) == .deferred)
        #expect(label(thread(["Tracked in ABC-123"])) == .deferred)
        #expect(label(thread(["Re-check the sub-2 case"])) == .repliedOther, "an ordinary hyphenated word is no ticket")
        #expect(label(thread(["Fixed in a1b2c3d"])) == .fixed)
        #expect(label(thread(["Follow-up done"])) == .fixed, "a fix-like reply beats a deferral")
        #expect(label(thread([], outdated: true)) == .fixed)
        #expect(label(thread(["Makes sense"])) == .acknowledged)
        #expect(label(thread([], resolved: true)) == .resolvedSilently)
        #expect(label(thread(["Hmm"])) == .repliedOther)
        #expect(label(thread([])) == .ignored)
        #expect(label(thread([]), open: true) == .pending)
    }

    @Test("Only the author's replies count: the poster and bots are left out, and the reply is cut short")
    func repliesFromAuthorOnly() {
        let own = ReviewThreadRecord(isResolved: false, isOutdated: false,
                                     comments: [comment("me", "Finding"), comment("ME", "Is this fixed?"),
                                                comment("ci[bot]", "Fixed by automation", bot: true)])
        let result = PostedFindingOutcomeLabeler.label(own, poster: "me", prIsOpen: false)
        #expect(result.label == .ignored && result.reply == nil)
        let long = PostedFindingOutcomeLabeler.label(thread([String(repeating: "word ", count: 100)]),
                                                     poster: "me", prIsOpen: false)
        #expect(long.reply?.count == PostedFindingOutcomeLabeler.replyLimit)
    }

    private func review(posted: [PRRecommendation], commentIds: [UUID: Int] = [:]) -> ReviewedPR {
        var review = ReviewedPR(prNumber: "9", prTitle: "T", prURL: URL(string: "https://github.com/o/r/pull/9")!,
                                repoPath: "o/r", author: "author", reviewedAt: Date(), reviewFilePath: "r.md",
                                commitSha: "abc")
        review.postedRecommendationIds = posted.map(\.id.uuidString)
        review.postedCommentIds = Dictionary(uniqueKeysWithValues: commentIds.map { ($0.key.uuidString, $0.value) })
        return review
    }

    @Test("A saved comment id finds its thread exactly; older findings fall back to the title in the poster's threads")
    func matching() {
        let exact = PRRecommendation(file: "A.swift", line: 1, title: "Leaks the observer", comment: "c")
        let legacy = PRRecommendation(file: "B.swift", line: 2, title: "Missing `await` on save", comment: "c")
        let unposted = PRRecommendation(file: "C.swift", line: 3, title: "Unposted", comment: "c")
        let reviewed = review(posted: [exact, legacy], commentIds: [exact.id: 77])
        let threads = [
            thread(["Someone else quotes: missing await on save"],
                   first: comment("other", "**warning** Missing await on save")),
            thread([], outdated: true, first: comment("me", "**warning** Missing `await` on save — details")),
            thread(["by design"], first: comment("me", "Leaks the observer", id: 77)),
            thread([], first: comment("me", "Unposted"))
        ]
        let outcomes = PostedFindingOutcomeMatcher.outcomes(review: reviewed, findings: [exact, legacy, unposted],
                                                            threads: threads, poster: "ME", prIsOpen: false)
        #expect(outcomes.count == 2)
        #expect(outcomes.first { $0.findingId == exact.id }?.label == .pushback)
        #expect(outcomes.first { $0.findingId == exact.id }?.matchedBy == .commentId)
        #expect(outcomes.first { $0.findingId == legacy.id }?.label == .fixed)
        #expect(outcomes.first { $0.findingId == legacy.id }?.matchedBy == .title)
    }

    @Test("The thread query's answer parses into state, threads and truncation")
    func parse() throws {
        let json = """
        {"data":{"repository":{"pullRequest":{"state":"MERGED",
          "reviewThreads":{"pageInfo":{"hasNextPage":false},"nodes":[
          {"isResolved":true,"isOutdated":false,"comments":{"pageInfo":{"hasNextPage":true},"nodes":[
            {"databaseId":5,"body":"Finding","author":{"login":"me","__typename":"User"}},
            {"databaseId":6,"body":"Done","author":{"login":"copilot","__typename":"Bot"}},
            {"databaseId":7,"body":"Gone","author":null}]}}]}}}}}
        """
        let parsed = try #require(PRReviewThreads.parse(Data(json.utf8)))
        #expect(parsed.state == .merged && parsed.isTruncated)
        #expect(parsed.threads.first?.comments.map(\.isBot) == [false, true, false])
        #expect(parsed.threads.first?.comments.last?.login == nil)
    }

    @Test("A settled PR is read once and shared by its reviews; an open PR is not read")
    func harvest() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "outcomes-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ReviewedPRStore(storage: BatchQueuePersistenceTests.MemoryStorage(), reviewsDirectory: directory)
        let finding = PRRecommendation(file: "A.swift", line: 1, title: "Leaks", comment: "c")
        var merged = review(posted: [finding], commentIds: [finding.id: 11])
        merged.fate = PRFate(state: .merged, checkedAt: Date())
        var again = merged
        again.id = UUID()
        again.reviewFilePath = "r2.md"
        var open = merged
        open.id = UUID()
        open.prNumber = "10"
        open.reviewFilePath = "r3.md"
        open.fate = PRFate(state: .open, checkedAt: Date())
        for item in [merged, again, open] { store.add(item) }

        actor Calls { var count = 0; func add() { count += 1 } }
        let calls = Calls()
        let threads = PRReviewThreads(state: .merged,
                                      threads: [thread(["Fixed"], first: comment("me", "Leaks", id: 11))],
                                      isTruncated: false)
        let updated = await PostedFindingOutcomeHarvester.harvest(
            store: store, poster: { _ in "me" }, fetcher: { _, _ in await calls.add(); return threads })
        let firstCount = await calls.count
        #expect(updated == 2 && firstCount == 1)
        #expect(store.postedFindingOutcomes(for: merged)?.outcomes.first?.label == .fixed)
        #expect(store.postedFindingOutcomes(for: open) == nil)

        let repeated = await PostedFindingOutcomeHarvester.harvest(
            store: store, poster: { _ in "me" }, fetcher: { _, _ in await calls.add(); return threads })
        let secondCount = await calls.count
        #expect(repeated == 0 && secondCount == 1, "a settled PR already read is not read again")
    }

    @Test("Insights groups settled outcomes by finding property and leaves pending ones out")
    func calibration() throws {
        let bug = PRRecommendation(file: "A.swift", line: 1, type: .bug, severity: .critical, title: "B", comment: "c")
        let flag = PRRecommendation(file: "A.swift", line: 2, type: .policy, severity: .warning,
                                    title: "F", comment: "c")
        let waiting = PRRecommendation(file: "A.swift", line: 3, type: .bug, severity: .warning,
                                       title: "W", comment: "c")
        let sample = ReviewSample(reviewedAt: Date(), repoPath: "o/r", tier: nil, models: [], usage: nil,
                                  recommendations: [bug, flag, waiting], postedIds: [], verdicts: [bug.id: .confirmed],
                                  outcomes: nil,
                                  authorOutcomes: [bug.id: .fixed, flag.id: .pushback, waiting.id: .pending])
        let outcomes = CalibrationReport.build(from: [sample]).authorOutcomes
        #expect(outcomes.all.total == 2 && outcomes.all.rate(.fixed) == 0.5)
        let types = try #require(outcomes.rows[.type])
        #expect(types.map(\.key).sorted() == ["bug", "policy"])
        #expect(types.first { $0.key == "policy" }?.rate(.pushback) == 1)
        #expect(outcomes.rows[.verification]?.map(\.key).sorted() == ["confirmed", "not verified"])
    }

    @Test("The diff knows the thread a posted finding started, by saved comment id or by its bold title")
    func threadOfPostedFinding() {
        func inline(_ body: String, id: Int? = nil, file: String = "A.swift") -> ReviewConversationThread {
            ReviewConversationThread(id: "t-\(body.count)-\(id ?? 0)", kind: .inline, filePath: file, line: 1,
                                     comments: [.init(id: "c", databaseId: id, author: "me", authorKind: .person,
                                                      body: body, createdAt: .now)])
        }
        let saved = PRRecommendation(file: "A.swift", line: 1, title: "Leaks the observer", comment: "c",
                                     isApplied: true)
        let legacy = PRRecommendation(file: "A.swift", line: 1, title: "Missing await", comment: "c", isApplied: true)
        let unposted = PRRecommendation(file: "A.swift", line: 1, title: "Unposted", comment: "c")
        let findings = [saved, legacy, unposted]
        let ids = [saved.id.uuidString: 77]

        #expect(inline("anything", id: 77).postedFinding(savedCommentIds: ids, findings: findings)?.id == saved.id)
        #expect(inline("**Missing await** (bug · low)\n\nBody")
            .postedFinding(savedCommentIds: ids, findings: findings)?.id == legacy.id)
        #expect(inline("**Missing await** (bug · low)", file: "B.swift")
            .postedFinding(savedCommentIds: ids, findings: findings) == nil, "another file's thread is not it")
        #expect(inline("**Leaks the observer** quoted by someone", id: 5)
            .postedFinding(savedCommentIds: ids, findings: findings) == nil, "a saved id matches only its comment")
        #expect(inline("**Unposted** (bug · low)").postedFinding(savedCommentIds: ids, findings: findings) == nil)
    }

    @Test("A posted warning finding is found by its title behind the warning sign")
    func threadOfPostedWarningFinding() {
        let warning = PRRecommendation(file: "A.swift", line: 1, severity: .warning, title: "Races the cache",
                                       comment: "c", isApplied: true)
        let thread = ReviewConversationThread(
            id: "t", kind: .inline, filePath: "A.swift", line: 1,
            comments: [.init(id: "c", databaseId: nil, author: "me", authorKind: .person,
                             body: warning.formattedComment(), createdAt: .now)])

        #expect(thread.postedFinding(savedCommentIds: nil, findings: [warning])?.id == warning.id)
    }
}

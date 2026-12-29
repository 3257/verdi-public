import AppKit
import Foundation
import Testing
@testable import Verdi

/// Copying a bulleted list of PRs from Slack or a browser puts the titles in the plain text and
/// the links only in the HTML. These tests pin that the links are found wherever they sit, with
/// whatever text surrounds them, and that a batch starts only with the PRs the sheet keeps.
@Suite("PR links in copied text")
struct PullRequestLinkExtractorTests {
    private func names(_ links: [PullRequestLink]) -> [String] { links.map { "\($0.repoPath)#\($0.number)" } }

    @Test("A copied bullet list yields its PRs from the HTML, in order, once each, around titles and other links")
    func bulletListHTML() {
        let html = """
        <meta charset='utf-8'><ul>
        <li><a href="https://github.com/acme/ios-app/pull/4101" target="_blank">#4101</a> – Fix the login button (<a href="https://acme.atlassian.net/browse/APP-101">APP-101</a>)</li>
        <li><a href="https://github.com/acme/ios-app/pull/4102/files#diff-1">#4102</a> – Update the settings layout, see <a href="https://github.com/acme/ios-app/issues/12">#12</a></li>
        <li>🚀 <a href="https://github.com/acme/ios-app/pull/4103?notification_referrer_id=x&amp;tab=checks">#4103</a> — Release notes</li>
        <li><a href="https://github.com/acme/ios-app/pull/4101#discussion_r1">again</a> and a commit <a href="https://github.com/acme/ios-app/commit/abc123">abc123</a></li>
        </ul>
        """
        let plain = "• #4101 – Fix the login button (APP-101)\n• #4102 – Update the settings layout, see #12\n• 🚀 #4103 — Release notes"
        let links = PullRequestLinkExtractor.links(richTexts: [html], plainTexts: [plain])
        #expect(names(links) == ["acme/ios-app#4101", "acme/ios-app#4102", "acme/ios-app#4103"])
        #expect(links.first?.url.absoluteString == "https://github.com/acme/ios-app/pull/4101")
    }

    @Test("Slack's <url|text>, bare URLs and owner/repo#123 in plain text are all found")
    func plainTextForms() {
        let plain = """
        <https://github.com/acme/web/pull/7|#7 Fix login>
        Also www.github.com/acme/web/pull/8 and acme/api#9, please.
        """
        #expect(names(PullRequestLinkExtractor.links(plainTexts: [plain])) == ["acme/web#7", "acme/web#8", "acme/api#9"])
    }

    @Test("A link inside a redirect or with escaped slashes is found")
    func encodedLinks() {
        let redirect = #"<a href="https://slack-redir.net/link?url=https%3A%2F%2Fgithub.com%2Facme%2Fweb%2Fpull%2F42">x</a>"#
        let escaped = #"<a href="https:&#x2F;&#x2F;github.com&#x2F;acme&#x2F;web&#x2F;pull&#x2F;43">y</a>"#
        #expect(names(PullRequestLinkExtractor.links(richTexts: [redirect, escaped])) == ["acme/web#42", "acme/web#43"])
    }

    @Test("Pull request links on another host are counted, once each, so the sheet can say they were ignored")
    func otherHostLinksAreCounted() {
        let text = """
        https://github.com/fixture/app/pull/1
        https://git.example.test/fixture/app/pull/2
        https://GIT.example.test/fixture/app/pull/2
        https://git.example.test/fixture/app/pull/3
        https://www.github.com/fixture/app/pull/4
        """
        #expect(PullRequestLinkExtractor.links(plainTexts: [text]).map(\.number) == ["1", "4"])
        #expect(PullRequestLinkExtractor.otherHostLinkCount(plainTexts: [text]) == 2)
        #expect(PullRequestLinkExtractor.otherHostLinkCount(plainTexts: ["https://github.com/fixture/app/pull/1"]) == 0)
    }

    @Test("Two spellings of one repository are one PR")
    func caseInsensitiveIdentity() {
        let links = PullRequestLinkExtractor.links(plainTexts: ["github.com/Acme/Web/pull/5 github.com/acme/web/pull/5"])
        #expect(links.count == 1)
    }

    @Test("Issues, commits, PR lists, look-alike hosts, file anchors and short forms in markup are not PRs")
    func notPullRequests() {
        let plain = """
        github.com/acme/web/issues/3 github.com/acme/web/commit/abc github.com/acme/web/pulls
        notgithub.com/acme/web/pull/4 src/View.swift#L12 docs/a/b#5 #4101
        """
        #expect(PullRequestLinkExtractor.links(plainTexts: [plain]).isEmpty)
        #expect(PullRequestLinkExtractor.links(richTexts: ["<p>acme/web#6</p>"]).isEmpty,
                "markup is searched for URLs only")
    }

    @Test("The number ends where the digits end")
    func numberBoundary() {
        #expect(names(PullRequestLinkExtractor.links(plainTexts: ["github.com/acme/web/pull/12345)."])) == ["acme/web#12345"])
    }
}

@Suite("Clipboard flavours", .serialized)
@MainActor
struct ClipboardPullRequestsTests {
    @Test("Links behind RTF text and in the HTML are read, though the plain text has only titles")
    func readsRichFlavours() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("verdi-tests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }

        let rtfText = NSMutableAttributedString(string: "#21 – First\n#22 – Second")
        rtfText.addAttribute(.link, value: URL(string: "https://github.com/acme/web/pull/21")!, range: NSRange(location: 0, length: 3))
        rtfText.addAttribute(.link, value: "https://github.com/acme/web/pull/22", range: NSRange(location: 12, length: 3))
        let rtf = try #require(rtfText.rtf(from: NSRange(location: 0, length: rtfText.length)))

        pasteboard.clearContents()
        pasteboard.setData(rtf, forType: .rtf)
        pasteboard.setString(#"<a href="https://github.com/acme/web/pull/23">#23</a>"#, forType: .html)
        pasteboard.setString("#21 – First\n#22 – Second\n#23", forType: .string)

        let names = ClipboardPullRequests.read(from: pasteboard).map(\.number)
        #expect(Set(names) == ["21", "22", "23"])
        #expect(names.count == 3)
    }
}

@Suite("Clipboard review plan")
struct ClipboardReviewPlanTests {
    private func link(_ number: String, repo: String = "acme/web") -> PullRequestLink {
        PullRequestLink(owner: String(repo.split(separator: "/")[0]), repo: String(repo.split(separator: "/")[1]), number: number)!
    }

    private func review(_ number: String, repo: String = "Acme/Web") -> ReviewedPR {
        ReviewedPR(prNumber: number, prTitle: "Earlier", prURL: URL(string: "https://github.com/\(repo)/pull/\(number)")!,
                   repoPath: repo, author: "a", reviewedAt: Date(timeIntervalSince1970: 0), reviewFilePath: "r.md", commitSha: "abc")
    }

    @Test("New PRs start ticked; reviewed ones unticked; running and queued ones cannot be ticked")
    func statuses() {
        let candidates = ClipboardReviewPlan.candidates(
            links: [link("1"), link("2"), link("3"), link("4")],
            configured: ["Acme/Web"],
            reviews: [review("2")],
            isRunning: { number, _ in number == "3" },
            queuedIds: ["4-Acme/Web"]
        )
        #expect(candidates.map(\.repoPath) == Array(repeating: "Acme/Web", count: 4), "the configured spelling wins")
        #expect(candidates.map(\.isIncluded) == [true, false, false, false])
        #expect(candidates[1].status == .reviewed(Date(timeIntervalSince1970: 0)))
        #expect(candidates[2].status == .running)
        #expect(candidates[3].status == .queued)
        let allConfigured = candidates.allSatisfy { $0.isConfigured }
        #expect(allConfigured)
    }

    @Test("A reviewed PR still at its reviewed commit says there is nothing new; one that moved does not")
    func upToDate() {
        let initial = ClipboardReviewPlan.candidates(links: [link("2")], configured: ["Acme/Web"],
                                                     reviews: [review("2")], isRunning: { _, _ in false },
                                                     queuedIds: [])
        #expect(initial[0].reviewedSha == "abc")
        func lookedUp(head: String?) -> ClipboardReviewCandidate {
            ClipboardReviewPlan.resolved(initial[0], with: .success(.init(title: "Fix", author: "dev", headSha: head)))
        }
        let same = lookedUp(head: "ABC")
        #expect(same.status == .upToDate(Date(timeIntervalSince1970: 0)))
        #expect(!same.isIncluded && same.canInclude, "nothing new, but a deliberate full review stays possible")

        #expect(lookedUp(head: "def").status == .reviewed(Date(timeIntervalSince1970: 0)))
        #expect(lookedUp(head: nil).status == .reviewed(Date(timeIntervalSince1970: 0)))
    }

    @Test("Only a ticked PR with a title and author becomes a queued review")
    func queuedReviews() throws {
        let initial = ClipboardReviewPlan.candidates(links: [link("1"), link("2")], configured: [], reviews: [],
                                                     isRunning: { _, _ in false }, queuedIds: [])
        #expect(initial[0].queuedReview == nil, "not before GitHub returned its title")

        let loaded = ClipboardReviewPlan.resolved(initial[0], with: .success(.init(title: "Fix", author: "dev")))
        let review = try #require(loaded.queuedReview)
        #expect(review.id == "1-acme/web")
        #expect(review.prTitle == "Fix")
        #expect(review.presetId == nil, "each repository's own configuration, as a single review")
        #expect(review.readinessPolicy == .allow, "a PR ticked by hand is reviewed even when not ready")
        #expect(!loaded.isConfigured)

        struct Missing: LocalizedError { var errorDescription: String? { "Could not resolve to a PullRequest" } }
        let failed = ClipboardReviewPlan.resolved(initial[1], with: .failure(Missing()))
        #expect(failed.status == .unavailable("Could not resolve to a PullRequest"))
        #expect(!failed.isIncluded && !failed.canInclude && failed.queuedReview == nil)
    }
}

@Suite("Readiness of queued reviews")
struct QueuedReviewReadinessTests {
    @Test("A batch from a PR list still skips unready PRs")
    func listBatchChecksReadiness() {
        let item = WorkItem(id: "#1", title: "PR", source: .github, author: "a", createdAt: Date(),
                            url: URL(string: "https://github.com/acme/web/pull/1")!, status: "open",
                            description: nil, repoPath: "acme/web")
        #expect(QueuedReview(from: item).readinessPolicy == .skip)
    }
}

@Suite("Batch queue from the clipboard")
@MainActor
struct ClipboardBatchQueueTests {
    final class InMemoryStorage: StorageProvider, @unchecked Sendable {
        // Touched only from the main actor in these tests
        var storedData: Data?
        func load() throws -> Data? { storedData }
        func save(_ data: Data) throws { storedData = data }
    }

    @Test("Pasted reviews join the queue once each and run under its ceiling")
    func enqueueReviews() async {
        let log = BatchRunLog()
        let runner: BatchReviewQueue.ReviewRunner = { review, _ in
            await log.begin(review.id, repo: review.repoPath)
            try? await Task.sleep(for: .milliseconds(30))
            await log.end(repo: review.repoPath)
            return .success(())
        }
        let queue = BatchReviewQueue(reviewRunner: runner, concurrencyLimit: 3, repositoryConcurrencyLimit: { _ in 3 })
        let store = ReviewedPRStore(storage: InMemoryStorage(),
                                    reviewsDirectory: FileManager.default.temporaryDirectory.appending(path: "clip-\(UUID().uuidString)"))
        let reviews = (1...7).map {
            QueuedReview(prNumber: "\($0)", prTitle: "PR \($0)", prURL: URL(string: "https://github.com/acme/web/pull/\($0)")!,
                         repoPath: "acme/web", author: "dev")
        }
        queue.enqueue(reviews: reviews + [reviews[0]], store: store)
        #expect(queue.totalCount == 7)

        let deadline = ContinuousClock.now + .seconds(5)
        while queue.isProcessing && ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        let snapshot = await log.snapshot()
        #expect(snapshot.started.count == 7)
        #expect(snapshot.maxConcurrent == 3)
        #expect(queue.completedCount == 7)
    }
}

@Suite("Clipboard review session")
@MainActor
struct ClipboardReviewSessionTests {
    private actor Counter {
        var calls = 0
        func hit() { calls += 1 }
    }

    private func candidates(_ count: Int) -> [ClipboardReviewCandidate] {
        let links = (1...count).map { PullRequestLink(owner: "acme", repo: "web", number: "\($0)")! }
        return ClipboardReviewPlan.candidates(links: links, configured: ["acme/web"], reviews: [],
                                              isRunning: { _, _ in false }, queuedIds: [])
    }

    @Test("Every row gets its title, however the lookups finish, and Review can start")
    func loadsEveryRow() async {
        let counter = Counter()
        let session = ClipboardReviewSession(candidates: candidates(7), width: 4) { number, _ in
            await counter.hit()
            try await Task.sleep(for: .milliseconds(Int.random(in: 5...60)))
            return .init(title: "PR \(number)", author: "dev")
        }
        await session.waitUntilLoaded()
        #expect(!session.isLoading)
        #expect(session.candidates.map(\.title) == (1...7).map { "PR \($0)" })
        #expect(session.selected.count == 7)
        #expect(await counter.calls == 7)
    }

    @Test("A second start, from a recreated sheet view, does not run the lookups again")
    func startIsIdempotent() async {
        let counter = Counter()
        let session = ClipboardReviewSession(candidates: candidates(3)) { number, _ in
            await counter.hit()
            return .init(title: "PR \(number)", author: "dev")
        }
        session.start()
        session.start()
        await session.waitUntilLoaded()
        #expect(await counter.calls == 3)
    }

    @Test("A lookup that never answers marks its PR unavailable instead of holding the sheet")
    func timesOut() async {
        let session = ClipboardReviewSession(candidates: candidates(2), timeout: .milliseconds(100)) { number, _ in
            if number == "2" { try await Task.sleep(for: .seconds(30)) }
            return .init(title: "PR \(number)", author: "dev")
        }
        await session.waitUntilLoaded()
        #expect(!session.isLoading)
        #expect(session.candidates[0].title == "PR 1")
        #expect(session.candidates[1].status == .unavailable("GitHub did not answer in time"))
        #expect(session.selected.map(\.prNumber) == ["1"])
    }

    @Test("Cancel ends loading; rows never answered cannot be queued")
    func cancelEndsLoading() async {
        let session = ClipboardReviewSession(candidates: candidates(3)) { _, _ in
            try await Task.sleep(for: .seconds(30))
            return .init(title: "never", author: "dev")
        }
        session.start()
        session.cancel()
        await session.waitUntilLoaded()
        #expect(!session.isLoading)
        #expect(session.selected.isEmpty)
        let allUnavailable = session.candidates.allSatisfy { if case .unavailable = $0.status { true } else { false } }
        #expect(allUnavailable)
    }
}

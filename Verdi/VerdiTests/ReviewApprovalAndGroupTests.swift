import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Verdi

@Suite("Approve without comments")
struct ReviewApprovalTests {
    private actor Calls {
        var posted: [(commit: String, body: String, event: GitHubService.ReviewVerdict, comments: Int)] = []
        var headLookups = 0
        func post(_ commit: String, _ body: String, _ event: GitHubService.ReviewVerdict, _ comments: Int) {
            posted.append((commit, body, event, comments))
        }
        func head() { headLookups += 1 }
    }

    private func transport(_ calls: Calls, fails: Bool = false) -> ReviewApproval.Transport {
        ReviewApproval.Transport(
            postReview: { commit, body, event, comments in
                if fails { throw GitHubService.GitHubError.cliError("Can not approve your own pull request") }
                await calls.post(commit, body, event, comments.count)
            },
            headCommit: { await calls.head(); return "head999" }
        )
    }

    @Test("Approves the reviewed commit with no inline comments and the trimmed comment as body")
    func approvesReviewedCommit() async throws {
        let calls = Calls()
        try await ReviewApproval.approve(reviewedCommit: "abc1234", comment: "  Looks good.\n", transport: transport(calls))
        let posted = await calls.posted
        #expect(posted.count == 1)
        #expect(posted.first?.commit == "abc1234")
        #expect(posted.first?.event == .approve)
        #expect(posted.first?.comments == 0)
        #expect(posted.first?.body == "Looks good.")
        #expect(await calls.headLookups == 0)
    }

    @Test("Without a recorded commit it approves the PR's head, and an empty comment posts an empty body")
    func fallsBackToHead() async throws {
        let calls = Calls()
        try await ReviewApproval.approve(reviewedCommit: nil, comment: nil, transport: transport(calls))
        #expect(await calls.posted.first?.commit == "head999")
        #expect(await calls.posted.first?.body == "")
    }

    @Test("A refusal reaches the caller instead of being recorded as approved")
    func refusalThrows() async {
        await #expect(throws: GitHubService.GitHubError.self) {
            try await ReviewApproval.approve(reviewedCommit: "abc1234", comment: nil, transport: transport(Calls(), fails: true))
        }
    }

    @Test("Only a posted APPROVE counts as approved")
    func approvedState() {
        var review = ReviewedPR(prNumber: "1", prTitle: "T", prURL: URL(string: "https://github.com/o/r/pull/1")!, repoPath: "o/r",
                                author: "a", reviewedAt: Date(), reviewFilePath: "r.md", commitSha: "abc")
        #expect(!ReviewApproval.approvedFromVerdi(review))
        review.postedVerdict = "COMMENT"
        #expect(!ReviewApproval.approvedFromVerdi(review))
        review.postedVerdict = "APPROVE"
        #expect(ReviewApproval.approvedFromVerdi(review))
    }

    private func approvalReview(_ number: String = "1") -> ReviewedPR {
        ReviewedPR(prNumber: number, prTitle: "T", prURL: URL(string: "https://github.com/o/r/pull/\(number)")!,
                   repoPath: "o/r", author: "a", reviewedAt: Date(), reviewFilePath: "r.md", commitSha: "abc")
    }

    @Test("Only an approval, from Verdi or found on GitHub, shows the seal")
    func approvalIcon() throws {
        var review = approvalReview()
        #expect(!review.hasApproval && review.icon == "doc.text.magnifyingglass")
        #expect(ReviewStateIcon.label(for: review) == "Reviewed, not approved")
        review.approvedOnGitHub = false
        #expect(!review.hasApproval)
        review.approvedOnGitHub = true
        #expect(review.hasApproval && review.icon == "checkmark.seal.fill")
        review.approvedOnGitHub = nil
        review.postedVerdict = "APPROVE"
        #expect(review.hasApproval && ReviewStateIcon.label(for: review) == "Approved")

        // A record saved before the field existed has no key for it
        let legacy = try JSONEncoder().encode(approvalReview("2"))
        #expect(!(String(bytes: legacy, encoding: .utf8) ?? "").contains("approvedOnGitHub"))
        #expect(try JSONDecoder().decode(ReviewedPR.self, from: legacy).approvedOnGitHub == nil)
    }

    @MainActor
    @Test("A found approval is saved, and a withdrawn one clears it")
    func savesGitHubApproval() throws {
        let store = ReviewedPRStore(
            storage: BatchQueuePersistenceTests.MemoryStorage(),
            reviewsDirectory: FileManager.default.temporaryDirectory.appending(path: "approval-\(UUID())"))
        let review = approvalReview()
        store.add(review)
        store.updateGitHubApproval(reviewId: review.id, approved: true)
        #expect(try #require(store.review(withId: review.id)).hasApproval)
        store.updateGitHubApproval(reviewId: review.id, approved: false)
        #expect(try #require(store.review(withId: review.id)).hasApproval == false)
    }
}

@Suite("Approval given on GitHub")
struct GitHubApprovalStateTests {
    private func state(_ login: String, _ state: String, _ commit: String? = "c1") -> ReviewApproval.ReviewState {
        ReviewApproval.ReviewState(login: login, state: state, commitSha: commit)
    }

    @Test("A later comment leaves an approval standing; changes requested or a dismissal ends it")
    func standing() {
        let approved = [state("me", "APPROVED", "abc"), state("me", "COMMENTED", "def")]
        #expect(ReviewApproval.standingApproval(in: approved, login: "me") == .init(commitSha: "abc"))
        let withdrawn = approved + [state("me", "CHANGES_REQUESTED")]
        #expect(ReviewApproval.standingApproval(in: withdrawn, login: "me") == nil)
        #expect(ReviewApproval.standingApproval(in: approved + [state("me", "DISMISSED")], login: "me") == nil)
        let reapproved = [state("me", "CHANGES_REQUESTED", "abc"), state("me", "APPROVED", "def")]
        #expect(ReviewApproval.standingApproval(in: reapproved, login: "me") == .init(commitSha: "def"))
    }

    @Test("Only the posting account's reviews count, whatever the case of its login")
    func account() {
        let reviews = [state("Someone", "APPROVED"), state("Me", "APPROVED", "")]
        #expect(ReviewApproval.standingApproval(in: reviews, login: "me") == .init(commitSha: nil))
        #expect(ReviewApproval.standingApproval(in: [state("someone", "APPROVED")], login: "me") == nil)
    }

    @Test("The review list parses one tab-separated review per line and skips a deleted account")
    func parse() {
        let data = Data("me\tAPPROVED\tabc123\n\tCOMMENTED\tdef\nbot[bot]\tCOMMENTED\t\n".utf8)
        #expect(ReviewApproval.parseReviewStates(data) == [
            .init(login: "me", state: "APPROVED", commitSha: "abc123"),
            .init(login: "bot[bot]", state: "COMMENTED", commitSha: "")
        ])
    }

    @Test("An approval on another commit says which, and leaves Approve offered")
    func otherCommit() {
        let earlier = ReviewApproval.GitHubApproval(commitSha: "aaaaaaa1111")
        #expect(!ApproveReviewBar.coversReview(earlier, reviewedCommit: "bbbbbbb2222"))
        let note = ApproveReviewBar.approvalNote(earlier, reviewedCommit: "bbbbbbb2222")
        #expect(note.title == "Approved on GitHub at aaaaaaa")
        #expect(ApproveReviewBar.coversReview(earlier, reviewedCommit: "aaaaaaa1111"))
        #expect(ApproveReviewBar.coversReview(.init(commitSha: nil), reviewedCommit: "bbbbbbb2222"))
        #expect(ApproveReviewBar.approvalNote(earlier, reviewedCommit: "aaaaaaa1111").title == "Approved on GitHub")
        #expect(!ApproveReviewBar.coversReview(nil, reviewedCommit: "aaaaaaa1111"))
    }

    @Test("Nothing to post is not ready to approve while a repeated finding or an unresolved thread stands")
    func notReadyToApprove() {
        func thread(_ id: String, resolved: Bool = false, outdated: Bool = false) -> ReviewConversationThread {
            ReviewConversationThread(
                id: id, kind: .inline, filePath: "A.swift", line: 1, isResolved: resolved, isOutdated: outdated,
                comments: [.init(id: "c-\(id)", author: "me", authorKind: .person, body: "Concern", createdAt: .now)]
            )
        }
        var review = ReviewedPR(prNumber: "1", prTitle: "T", prURL: URL(string: "https://github.com/o/r/pull/1")!,
                                repoPath: "o/r", author: "a", reviewedAt: .now, reviewFilePath: "r.md")
        // No saved discussion: the threads are unknown, which is not the same as none
        let unknown = ApproveReviewBar.standing(of: review, repeatedFindings: 0, postedFindings: 0)
        #expect(unknown.blocksApproval)
        #expect(unknown.reasons == ["unresolved threads unknown: the review has no saved GitHub discussion"])
        review.conversation = ReviewConversationSnapshot(capturedAt: .now, threads: [])
        #expect(!ApproveReviewBar.standing(of: review, repeatedFindings: 0, postedFindings: 0).blocksApproval)

        review.conversation = ReviewConversationSnapshot(capturedAt: .now, threads: [
            thread("open"), thread("fixed", outdated: true), thread("unchecked"), thread("done", resolved: true)
        ])
        review.threadStatuses = [.init(id: "open", status: .open), .init(id: "fixed", status: .addressed)]
        let standing = ApproveReviewBar.standing(of: review, repeatedFindings: 2, postedFindings: 1)
        #expect(standing == .init(repeatedFindings: 2, postedFindings: 1,
                                  threadsOpen: 1, threadsUnchecked: 1, threadsFixed: 1))
        #expect(standing.reasons == ["2 findings repeat existing comments", "1 posted finding still open",
                                     "1 unresolved thread still applies", "1 unresolved thread not checked"])

        // A review saved before verdicts were asked leaves every unresolved thread unchecked
        review.threadStatuses = nil
        #expect(ApproveReviewBar.standing(of: review, repeatedFindings: 0, postedFindings: 0).threadsUnchecked == 3)

        review.threadStatuses = ["open", "fixed", "unchecked"].map { .init(id: $0, status: .obsolete) }
        let cleared = ApproveReviewBar.standing(of: review, repeatedFindings: 0, postedFindings: 0)
        #expect(!cleared.blocksApproval)
        #expect(cleared.fixedNote == "3 unresolved threads look fixed; resolve them on GitHub.")
    }

    @Test("The concerns list names each thread with its verdict and note, standing ones first")
    func concernsList() {
        func thread(_ id: String, resolved: Bool = false) -> ReviewConversationThread {
            ReviewConversationThread(
                id: id, kind: .inline, filePath: "A.swift", line: 1, isResolved: resolved,
                comments: [.init(id: "c-\(id)", author: "me", authorKind: .person, body: "Concern", createdAt: .now)]
            )
        }
        var review = ReviewedPR(prNumber: "1", prTitle: "T", prURL: URL(string: "https://github.com/o/r/pull/1")!,
                                repoPath: "o/r", author: "a", reviewedAt: .now, reviewFilePath: "r.md")
        #expect(ApprovalConcerns.build(review: review).isEmpty)

        review.conversation = ReviewConversationSnapshot(capturedAt: .now, threads: [
            thread("fixed"), thread("unchecked"), thread("done", resolved: true), thread("open"), thread("open-2")
        ])
        review.threadStatuses = [.init(id: "fixed", status: .addressed, note: "Guard added"),
                                 .init(id: "open", status: .open, note: "Still force-unwraps"),
                                 .init(id: "open-2", status: .open)]
        let finding = PRRecommendation(file: "A.swift", line: 3, title: "Posted", comment: "Body")
        let concerns = ApprovalConcerns.build(review: review, posted: [finding])
        #expect(concerns.threads.map(\.id) == ["open", "open-2", "unchecked", "fixed"])
        #expect(concerns.standingThreads.map(\.id) == ["open", "open-2", "unchecked"])
        #expect(concerns.fixedThreads.map(\.note) == ["Guard added"])
        #expect(concerns.threads.first?.note == "Still force-unwraps")
        #expect(concerns.posted == [finding])
        // The list and the bar count the same threads
        let standing = ApproveReviewBar.standing(of: review, repeatedFindings: 0, postedFindings: 1)
        #expect(concerns.standingThreads.count == standing.threadsOpen + standing.threadsUnchecked)
        #expect(concerns.fixedThreads.count == standing.threadsFixed)
    }

    @Test("The concerns sheet shows each thread's verdict, note and comments, then the findings")
    @MainActor
    func concernsSheet() throws {
        let date = Date(timeIntervalSince1970: 1_780_000_000)
        func thread(_ id: String, line: Int, body: String, outdated: Bool = false) -> ReviewConversationThread {
            ReviewConversationThread(
                id: id, kind: .inline, filePath: "Sources/Checkout/CartTotals.swift", line: line,
                isOutdated: outdated,
                comments: [.init(id: "c-\(id)", author: "a-reviewer", authorKind: .person, body: body,
                                 createdAt: date)]
            )
        }
        var review = ReviewedPR(prNumber: "42", prTitle: "Round cart totals once",
                                prURL: URL(string: "https://github.com/o/r/pull/42")!,
                                repoPath: "o/r", author: "a", reviewedAt: date, reviewFilePath: "r.md")
        review.conversation = ReviewConversationSnapshot(capturedAt: date, threads: [
            thread("open", line: 18, body: "This still rounds every line before the sum."),
            thread("fixed", line: 40, body: "Use the shared formatter here.", outdated: true)
        ])
        review.threadStatuses = [
            .init(id: "open", status: .open, note: "Line 18 still rounds each item; the total can be off by a cent."),
            .init(id: "fixed", status: .addressed, note: "The shared formatter is used at line 40 now.")
        ]
        let repeated = PRRecommendation(file: "Sources/Checkout/CartTotals.swift", line: 18,
                                        title: "Totals are rounded per line", comment: "Round once.")
        let duplicate = ExternalCommentDuplicate(
            comment: .init(id: "c-dup", author: "a-reviewer", authorKind: .person,
                           body: "This still rounds every line before the sum.", createdAt: date),
            filePath: "Sources/Checkout/CartTotals.swift", line: 18
        )
        let posted = PRRecommendation(file: "Sources/Checkout/Tax.swift", line: 7,
                                      title: "Tax rate is read twice", comment: "Read it once.")
        let concerns = ApprovalConcerns.build(
            review: review, repeated: [.init(finding: repeated, comments: [duplicate])], posted: [posted]
        )
        let host = NSHostingView(rootView: ApprovalConcernsSheet(review: review, concerns: concerns,
                                                                  onShowInDiff: { _, _ in }, onShowFinding: { _ in }))
        let window = HostedWindow(host, size: CGSize(width: 640, height: 620), scheme: .light)
        try ViewSnapshot.expectMatch("approval-concerns-sheet-light", window.render())
    }
}

@Suite("Reviewed PR groups")
@MainActor
struct ReviewedPRGroupSelectionTests {
    private func review(_ number: String, at seconds: TimeInterval) -> ReviewedPR {
        ReviewedPR(prNumber: number, prTitle: "PR \(number)", prURL: URL(string: "https://github.com/o/r/pull/\(number)")!,
                   repoPath: "o/r", author: "a", reviewedAt: Date(timeIntervalSince1970: seconds),
                   reviewFilePath: "r-\(number)-\(seconds).md", commitSha: "abc")
    }

    @Test("A group's newest review is the one its header opens")
    func groupLatest() throws {
        let groups = ReviewedPRsListPanel.groups(of: [review("5", at: 100), review("5", at: 300), review("5", at: 200), review("6", at: 50)])
        let group = try #require(groups.first { $0.prNumber == "5" })
        #expect(group.hasMultipleReviews)
        #expect(group.latest.reviewedAt == Date(timeIntervalSince1970: 300))
        #expect(group.reviews.map(\.reviewedAt) == [300, 200, 100].map { Date(timeIntervalSince1970: $0) })
    }

    @Test("A group's total cost sums the reviews that recorded one")
    func groupTotalCost() throws {
        var first = review("5", at: 100), second = review("5", at: 200), third = review("5", at: 300)
        first.usage = ReviewUsage(costUSD: 1.25)
        second.usage = ReviewUsage(costUSD: 0.94, costIsEstimated: true)
        third.usage = ReviewUsage(costUSD: 0)
        let group = try #require(ReviewedPRsListPanel.groups(of: [first, second, third]).first)
        let total = try #require(group.totalUsage)
        #expect(abs(total.costUSD - 2.19) < 0.0001)
        #expect(total.formattedCost == "≈$2.19")
        #expect(group.costedReviewCount == 2)
        let unpriced = try #require(ReviewedPRsListPanel.groups(of: [review("6", at: 1), review("6", at: 2)]).first)
        #expect(unpriced.totalUsage == nil)
    }

    @Test("The total cost fits the group header at a narrow column width")
    func groupHeaderWithTotal() throws {
        var reviews = (1...5).map { index in
            ReviewedPR(prNumber: "4104",
                       prTitle: "A long pull request title that wraps onto a second line in the list",
                       prURL: URL(string: "https://github.com/o/r/pull/4104")!,
                       repoPath: "an-org/Mobile-Application-iOS",
                       author: "an-author", reviewedAt: Date(timeIntervalSince1970: TimeInterval(index)),
                       reviewFilePath: "r-\(index).md", commitSha: "abc")
        }
        for index in reviews.indices { reviews[index].usage = ReviewUsage(costUSD: 2.47, costIsEstimated: true) }
        reviews[4].postedVerdict = "COMMENT"
        let group = try #require(ReviewedPRsListPanel.groups(of: reviews).first)
        let header = PRGroupHeader(group: group).padding(.horizontal, 12)
        let host = NSHostingView(rootView: header.hostedForSnapshot(.light))
        let window = HostedWindow(host, size: CGSize(width: 340, height: 110), scheme: .light)
        try ViewSnapshot.expectMatch("reviewed-group-header-total-light", window.render())
    }

    @Test("Dates outside this year show the year, so newest-first order reads as such")
    func dateShowsYearWhenNeeded() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_794_000_000)   // 2026
        let thisYear = Date(timeIntervalSince1970: 1_791_000_000)
        let lastYear = Date(timeIntervalSince1970: 1_766_700_000) // Dec 2025
        let locale = Locale(identifier: "en_US")
        func text(_ date: Date) -> String {
            var style = ReviewedPRListRow.shortDateFormat(for: date, now: now, calendar: calendar)
            style.timeZone = calendar.timeZone
            return date.formatted(style.locale(locale))
        }
        #expect(!text(thisYear).contains("2026"))
        #expect(text(lastYear).contains("2025"))
        var subRow = ReviewSubRow.dateTimeFormat(for: lastYear, now: now, calendar: calendar)
        subRow.timeZone = calendar.timeZone
        let withTime = lastYear.formatted(subRow.locale(locale))
        #expect(withTime.contains("2025") && withTime.contains(":"), "a sub-row shows the time as well")
    }
}

@Suite("Approval on a PR that is no longer open")
struct SettledPRApprovalTests {
    @Test("A merged or closed PR offers no approval; an open or unknown one does")
    func settledNote() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(ApproveReviewBar.settledNote(PRFate(state: .merged, checkedAt: now))?.contains("merged") == true)
        #expect(ApproveReviewBar.settledNote(PRFate(state: .closed, checkedAt: now))?.contains("closed") == true)
        #expect(ApproveReviewBar.settledNote(PRFate(state: .open, checkedAt: now)) == nil)
        #expect(ApproveReviewBar.settledNote(nil) == nil)
    }
}

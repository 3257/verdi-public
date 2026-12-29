import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Verdi

/// The review screen hosted in-process and compared with saved images.
///
/// XCUITest needs a fixture app launch, an automation session and the Automation Mode prompt for
/// each test, about 20 s apiece. A hosted render needs none of them and takes well under a second.
/// SwiftUI exposes only its AppKit-backed pieces to in-process accessibility, so these tests
/// compare pixels rather than query elements.
@Suite("Review screen, hosted", .serialized)
@MainActor
struct ReviewScreenHostedTests {
    @Test("Findings, a selection and a folded Posted group", arguments: [ColorScheme.light, .dark])
    func findingsWithSelection(_ scheme: ColorScheme) async throws {
        let screen = try await HostedReviewScreen(markdown: Self.reviewWithFindings, scheme: scheme,
                                                  postedTitles: ["Off-by-one in loop"],
                                                  selectedTitles: ["Potential null dereference"])
        try ViewSnapshot.expectMatch("review-findings-selected-\(scheme)", screen.render())
    }

    @Test("The tidy layout: one-line rows, a posted-state control and a severity menu",
          arguments: [ColorScheme.light, .dark])
    func tidyLayout(_ scheme: ColorScheme) async throws {
        UserDefaults.standard.set(ReviewScreenLayout.tidy.rawValue, forKey: LayoutOptions.reviewScreenKey)
        defer { UserDefaults.standard.removeObject(forKey: LayoutOptions.reviewScreenKey) }
        let screen = try await HostedReviewScreen(markdown: Self.reviewWithFindings, scheme: scheme,
                                                  postedTitles: ["Off-by-one in loop"],
                                                  selectedTitles: ["Potential null dereference"])
        try ViewSnapshot.expectMatch("review-tidy-\(scheme)", screen.render())
    }

    @Test("Confidence shows as bars for every level until a verdict replaces it")
    func verdictReplacesConfidence() async throws {
        let screen = try await HostedReviewScreen(markdown: Self.reviewWithFindings, scheme: .light,
                                                  verdicts: ["Unvalidated input": .confirmed])
        try ViewSnapshot.expectMatch("review-confidence-and-verdict-light", screen.render())
    }

    @Test("The triage deck shows one finding with its keys", arguments: [ColorScheme.light, .dark])
    func triageDeck(_ scheme: ColorScheme) async throws {
        UserDefaults.standard.set(FindingsPresentation.deck.rawValue, forKey: LayoutOptions.findingsKey)
        defer { UserDefaults.standard.removeObject(forKey: LayoutOptions.findingsKey) }
        let screen = try await HostedReviewScreen(markdown: Self.reviewWithFindings, scheme: scheme,
                                                  selectedTitles: ["Potential null dereference"])
        try ViewSnapshot.expectMatch("review-deck-\(scheme)", screen.render())
    }

    @Test("The triage deck shows the finding's hunk under it, and nothing else of the PR",
          arguments: [ColorScheme.light, .dark])
    func triageDeckWithChange(_ scheme: ColorScheme) async throws {
        UserDefaults.standard.set(FindingsPresentation.deck.rawValue, forKey: LayoutOptions.findingsKey)
        defer { UserDefaults.standard.removeObject(forKey: LayoutOptions.findingsKey) }
        let screen = try await HostedReviewScreen(markdown: Self.reviewWithFindings, scheme: scheme,
                                                  selectedTitles: ["Potential null dereference"],
                                                  diff: Self.diffForFindings, liveConversation: Self.discussionOnLine3)
        try ViewSnapshot.expectMatch("review-deck-change-\(scheme)", screen.render())
    }

    @Test("Each finding-actions layout draws the deck's card and bar from one catalog",
          arguments: [FindingActionsLayout.bar, .strip, .agentMenu])
    func deckActionLayouts(_ layout: FindingActionsLayout) async throws {
        let screen = try await HostedReviewScreen(markdown: Self.reviewWithFindings, scheme: .light,
                                                  selectedTitles: ["Potential null dereference"],
                                                  diff: Self.diffForFindings,
                                                  defaults: Self.layoutDefaults(deck: true, actions: layout))
        try ViewSnapshot.expectMatch("review-deck-actions-\(layout.rawValue)-light", screen.render())
    }

    @Test("No finding-actions layout makes the deck wider than a narrow column or taller at zero width",
          arguments: FindingActionsLayout.allCases)
    func deckActionLayoutsFit(_ layout: FindingActionsLayout) async throws {
        let screen = try await HostedReviewScreen(markdown: Self.reviewOffDiffFirst, scheme: .light,
                                                  diff: Self.diffForFindings,
                                                  defaults: Self.layoutDefaults(deck: true, actions: layout))
        let wanted = screen.sizeThatFits(width: 400)
        #expect(wanted.width <= 400.5, "\(layout) asked for \(wanted.width) points in a 400-point column")
        let height = screen.minimumHeight(width: 0)
        #expect(height < 1000, "\(layout) grew the window to \(height) points at zero width")
    }

    @Test("Each review header layout keeps every action and names what costs money",
          arguments: [ReviewHeaderLayout.grouped, .merged, .menu])
    func headerLayouts(_ layout: ReviewHeaderLayout) async throws {
        let screen = try await HostedReviewScreen(markdown: Self.reviewWithFindings, scheme: .light,
                                                  defaults: Self.layoutDefaults(deck: false, header: layout))
        try ViewSnapshot.expectMatch("review-header-\(layout.rawValue)-light", screen.render())
    }

    @Test("No review header layout makes the screen wider than a narrow detail column",
          arguments: ReviewHeaderLayout.allCases)
    func headerLayoutsFit(_ layout: ReviewHeaderLayout) async throws {
        let screen = try await HostedReviewScreen(markdown: Self.reviewWithFindings, scheme: .light,
                                                  defaults: Self.layoutDefaults(deck: false, header: layout))
        let wanted = screen.sizeThatFits(width: 400)
        #expect(wanted.width <= 400.5, "\(layout) asked for \(wanted.width) points in a 400-point column")
    }

    /// A cost and an open badge made the tidy header's one details line wider than the column, so
    /// the whole window grew past its frame and the open badge was squeezed into a tall strip
    @Test("No screen layout's header makes the screen wider than the column with a fate, a cost and a long name",
          arguments: [ReviewScreenLayout.classic, .tidy], [400.0, 600.0])
    func headerWithBadgesFits(_ layout: ReviewScreenLayout, _ width: Double) async throws {
        let fate = PRFate(state: .open, mergedAt: nil, closedAt: nil,
                          checkedAt: Date(timeIntervalSince1970: 1_790_000_000))
        let screen = try await HostedReviewScreen(
            markdown: Self.reviewWithFindings, scheme: .light,
            defaults: Self.layoutDefaults(deck: true, screen: layout), fate: fate,
            usage: ReviewUsage(costUSD: 12.47), repoPath: "an-organization/A-Mobile-Application-iOS")
        let wanted = screen.sizeThatFits(width: width)
        #expect(wanted.width <= width + 0.5,
                "\(layout) asked for \(wanted.width) points in a \(Int(width))-point column")
    }

    /// The store the layout tests read. This suite is serialized, so one name is enough.
    private static let layoutSuite = "verdi-hosted-review-layout"

    /// Layout choices in a store of the test's own, so suites running beside this one keep theirs.
    /// Starting from an empty store also clears what the previous test left.
    private static func layoutDefaults(deck: Bool, actions: FindingActionsLayout = .classic,
                                       header: ReviewHeaderLayout = .classic,
                                       screen: ReviewScreenLayout = .classic) -> UserDefaults {
        let defaults = UserDefaults(suiteName: layoutSuite)!
        defaults.removePersistentDomain(forName: layoutSuite)
        defaults.set(screen.rawValue, forKey: LayoutOptions.reviewScreenKey)
        if deck { defaults.set(FindingsPresentation.deck.rawValue, forKey: LayoutOptions.findingsKey) }
        defaults.set(actions.rawValue, forKey: LayoutOptions.findingActionsKey)
        defaults.set(header.rawValue, forKey: LayoutOptions.reviewHeaderKey)
        return defaults
    }

    /// A reviewer's thread on the finding's own line, with a reply; fixed dates keep the render stable
    private static let discussionOnLine3 = ReviewConversationSnapshot(
        capturedAt: Date(timeIntervalSince1970: 1_790_000_000),
        threads: [ReviewConversationThread(id: "t1", kind: .inline, filePath: "a.swift", line: 3, comments: [
            ReviewConversationComment(id: "c1", author: "reviewer-a", authorKind: .person,
                                      body: "Is the force unwrap safe here?", createdAt: Date(timeIntervalSince1970: 1_790_000_000)),
            ReviewConversationComment(id: "c2", author: "author", authorKind: .person,
                                      body: "The cache is set in `init`.", createdAt: Date(timeIntervalSince1970: 1_790_003_600),
                                      inReplyToId: "c1"),
        ])]
    )

    /// a.swift changes around the first finding's line 3; b.swift is in the diff too and must not show
    private static let diffForFindings = PRDiff(files: DiffParser.parse("""
    diff --git a/a.swift b/a.swift
    --- a/a.swift
    +++ b/a.swift
    @@ -1,4 +1,5 @@
     struct Loader {
         var cache: Cache?
    -    func load() -> Item { cache.item }
    +    func load() -> Item { cache!.item }
    +    func reset() { cache = nil }
     }
    diff --git a/b.swift b/b.swift
    --- a/b.swift
    +++ b/b.swift
    @@ -8,2 +8,2 @@
     let input = read()
    -use(input)
    +use(input.trimmed)
    """))

    @Test("The deck never asks for more than the detail column's width, even with a long note",
          arguments: [400.0, 600.0])
    func deckFitsNarrowColumn(_ width: Double) async throws {
        UserDefaults.standard.set(FindingsPresentation.deck.rawValue, forKey: LayoutOptions.findingsKey)
        defer { UserDefaults.standard.removeObject(forKey: LayoutOptions.findingsKey) }
        // The first finding names b.swift:3, a line no hunk shows, so the deck draws its long note
        let screen = try await HostedReviewScreen(markdown: Self.reviewOffDiffFirst, scheme: .light,
                                                  diff: Self.diffForFindings)
        let wanted = screen.sizeThatFits(width: width)
        #expect(wanted.width <= width + 0.5, "the deck asked for \(wanted.width) points in a \(width)-point column")
    }

    @Test("The deck's minimum height stays bounded when AppKit probes the column at zero width")
    func deckZeroWidthHeight() async throws {
        UserDefaults.standard.set(FindingsPresentation.deck.rawValue, forKey: LayoutOptions.findingsKey)
        defer { UserDefaults.standard.removeObject(forKey: LayoutOptions.findingsKey) }
        let screen = try await HostedReviewScreen(markdown: Self.reviewOffDiffFirst, scheme: .light,
                                                  diff: Self.diffForFindings)
        let height = screen.minimumHeight(width: 0)
        #expect(height < 1000, "the deck grew the window to \(height) points at zero width")
    }

    @Test("A long GitHub thread under the deck's hunk scrolls instead of setting the column's minimum height",
          arguments: [0.0, 700.0])
    func deckLongThreadHeight(_ width: Double) async throws {
        UserDefaults.standard.set(FindingsPresentation.deck.rawValue, forKey: LayoutOptions.findingsKey)
        defer { UserDefaults.standard.removeObject(forKey: LayoutOptions.findingsKey) }
        let screen = try await HostedReviewScreen(markdown: Self.reviewWithFindings, scheme: .light,
                                                  diff: Self.diffForFindings,
                                                  liveConversation: Self.longBotThreadOnLine3)
        let height = screen.minimumHeight(width: width)
        #expect(height < 1000, "the deck grew the window to \(height) points at width \(width)")
    }

    @Test("A long GitHub thread scrolls inside the excerpt, with the keys and the next finding still shown")
    func deckLongThreadRender() async throws {
        UserDefaults.standard.set(FindingsPresentation.deck.rawValue, forKey: LayoutOptions.findingsKey)
        defer { UserDefaults.standard.removeObject(forKey: LayoutOptions.findingsKey) }
        let screen = try await HostedReviewScreen(markdown: Self.reviewWithFindings, scheme: .light,
                                                  diff: Self.diffForFindings,
                                                  liveConversation: Self.longBotThreadOnLine3)
        try ViewSnapshot.expectMatch("review-deck-long-thread-light", screen.render())
    }

    /// A bot review on the finding's own line, as long as the ones code-review bots post
    private static let longBotThreadOnLine3 = ReviewConversationSnapshot(
        capturedAt: Date(timeIntervalSince1970: 1_790_000_000),
        threads: [ReviewConversationThread(id: "t1", kind: .inline, filePath: "a.swift", line: 3, comments: [
            ReviewConversationComment(
                id: "c1", author: "review-bot", authorKind: .bot,
                body: (1...60)
                    .map { "Paragraph \($0): the force unwrap crashes when the cache is not set yet, so guard it." }
                    .joined(separator: "\n\n"),
                createdAt: Date(timeIntervalSince1970: 1_790_000_000))
        ])]
    )

    private static let reviewOffDiffFirst = """
    # Review: PR #7

    <recommendations>
    [
      {"file": "b.swift", "line": 3, "type": "bug", "severity": "critical", "confidence": "high",
       "title": "A finding whose line is outside every hunk", "comment": "One."}
    ]
    </recommendations>
    """

    @Test("The written review is one row above the findings, never unfolded in place")
    func notesOpen() async throws {
        // An old setting from the inline disclosure must not unfold anything
        UserDefaults.standard.set(true, forKey: "review.notesExpanded")
        defer { UserDefaults.standard.removeObject(forKey: "review.notesExpanded") }
        let screen = try await HostedReviewScreen(markdown: Self.reviewWithFindings, scheme: .light)
        try ViewSnapshot.expectMatch("review-notes-open-light", screen.render())
    }

    @Test("No selection bar while nothing is selected")
    func nothingSelected() async throws {
        let screen = try await HostedReviewScreen(markdown: Self.reviewWithFindings, scheme: .light)
        try ViewSnapshot.expectMatch("review-findings-idle-light", screen.render())
    }

    @Test("A review with no findings shows its notes instead of an empty state")
    func notesWithoutFindings() async throws {
        let screen = try await HostedReviewScreen(markdown: Self.reviewWithoutFindings, scheme: .light)
        try ViewSnapshot.expectMatch("review-no-findings-light", screen.render())
    }

    private static let reviewWithFindings = """
    # Review: PR #7

    ## Summary
    Fixture review with three findings.

    <recommendations>
    [
      {"file": "a.swift", "line": 3, "type": "bug", "severity": "critical", "confidence": "high",
       "title": "Potential null dereference", "comment": "One."},
      {"file": "b.swift", "line": 9, "type": "bug", "severity": "warning", "confidence": "medium",
       "title": "Unvalidated input", "comment": "Two."},
      {"file": "c.swift", "line": 12, "type": "bug", "severity": "warning", "confidence": "high",
       "title": "Off-by-one in loop", "comment": "Three."}
    ]
    </recommendations>
    """

    private static let reviewWithoutFindings = """
    # Review: PR #7

    ## Summary
    No defects found. The rename is mechanical.
    """
}

/// One saved review, its workspace loaded and its screen hosted in a window
@MainActor
private final class HostedReviewScreen {
    let workspace: ReviewWorkspace
    private let window: HostedWindow
    private let review: ReviewedPR
    private let store: ReviewedPRStore
    private let directory: URL
    /// Where the hosted views read their layout choices
    private let defaults: UserDefaults

    init(markdown: String, scheme: ColorScheme, postedTitles: Set<String> = [],
         selectedTitles: Set<String> = [], diff: PRDiff? = nil,
         liveConversation: ReviewConversationSnapshot? = nil, defaults: UserDefaults = .standard,
         verdicts: [String: InvestigationVerdict] = [:], fate: PRFate? = nil, usage: ReviewUsage? = nil,
         repoPath: String = "o/r") async throws {
        self.defaults = defaults
        _ = NSApplication.shared
        directory = FileManager.default.temporaryDirectory.appending(path: "hosted-review-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try markdown.write(to: directory.appending(path: "pr-7.md"), atomically: true, encoding: .utf8)

        let store = ReviewedPRStore(storage: HostedMemoryStorage(), reviewsDirectory: directory)
        var review = ReviewedPR(prNumber: "7", prTitle: "Fixture", prURL: URL(string: "https://github.com/o/r/pull/7")!,
                                repoPath: repoPath, author: "author",
                                reviewedAt: Date(timeIntervalSince1970: 1_790_000_000),
                                reviewFilePath: "pr-7.md", commitSha: "abc1234")
        review.fate = fate
        review.usage = usage
        if liveConversation != nil {
            // The review saw no discussion; what the live one holds is new since it. With no saved
            // comment to compare, the duplicate check (a model call) ends before it starts.
            review.conversation = ReviewConversationSnapshot(capturedAt: review.reviewedAt, threads: [])
        }
        store.add(review)

        workspace = ReviewWorkspaceRegistry.shared.workspace(for: review.id)
        // Never gh: the discussion and the diff are the test's own, or none
        workspace.fetchConversation = { _, _ in liveConversation }
        workspace.fetchDiff = { _ in diff }
        await workspace.load(review, store: store)
        await workspace.loadDiff(for: review)
        if liveConversation != nil { await workspace.loadLiveConversation(for: review) }
        let posted = workspace.findingState.recommendations.filter { postedTitles.contains($0.title) }
        if !posted.isEmpty {
            store.markRecommendationsPosted(reviewId: review.id, recommendationIds: posted.map(\.id.uuidString))
            await workspace.load(review, store: store)
        }
        let checked = workspace.findingState.recommendations.compactMap { finding in
            verdicts[finding.title].map {
                FindingInvestigation(recommendationId: finding.id, verdict: $0, summary: "Checked.",
                                     evidence: "a.swift:3", fix: nil, usage: nil, sessionId: nil, model: "",
                                     resumedSession: false,
                                     createdAt: review.reviewedAt)
            }
        }
        if !checked.isEmpty {
            try await store.saveInvestigations(checked, for: review)
            await workspace.load(review, store: store)
        }
        for finding in workspace.findingState.recommendations where selectedTitles.contains(finding.title) {
            workspace.findingState.toggleApproval(id: finding.id)
        }

        self.review = review
        self.store = store
        let screen = PRReviewView(review: review, store: store).defaultAppStorage(defaults)
        let host = NSHostingView(rootView: screen.hostedForSnapshot(scheme))
        window = HostedWindow(host, size: CGSize(width: 1100, height: 760), scheme: scheme)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    func render() throws -> NSBitmapImageRep {
        try window.render()
    }

    /// How tall the window must grow when the screen is offered `width` and a short window.
    /// NSHostingView's minimum-size constraint grows the real window to fit the content's minimum
    /// height, past the screen's edge when that is unbounded; `sizeThatFits` does not report it.
    func minimumHeight(width: Double) -> CGFloat {
        let screen = PRReviewView(review: review, store: store).defaultAppStorage(defaults)
        let host = NSHostingView(rootView: screen.hostedForSnapshot(.light))
        host.sizingOptions = [.minSize]
        let window = HostedWindow(host, size: CGSize(width: width, height: 400), scheme: .light)
        host.layoutSubtreeIfNeeded()
        host.layoutSubtreeIfNeeded()
        // Measuring installs the minimum-size constraint, and the window grows to meet it as the app's does
        _ = host.fittingSize
        withExtendedLifetime(window) {}
        return host.frame.height
    }

    /// How wide the screen wants to be when offered `width`: more than offered is a minimum width
    /// the split view would enforce, squeezing the other columns
    func sizeThatFits(width: Double, height: Double = 2000) -> CGSize {
        let screen = PRReviewView(review: review, store: store).defaultAppStorage(defaults)
        let controller = NSHostingController(rootView: screen.hostedForSnapshot(.light))
        _ = try? window.render()
        return controller.sizeThatFits(in: CGSize(width: width, height: height))
    }
}

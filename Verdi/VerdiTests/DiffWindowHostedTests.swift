import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Verdi

/// The diff window hosted in-process. The diff and the GitHub discussion are put in the review's
/// workspace before hosting, so nothing reaches the network or waits on the view's own tasks.
@Suite("Diff window, hosted", .serialized)
@MainActor
struct DiffWindowHostedTests {
    @Test("Diff with an inline finding, a GitHub thread with a new reply, and the inspector",
          arguments: [ColorScheme.light, .dark])
    func diffWithFindingAndThread(_ scheme: ColorScheme) async throws {
        let window = try await HostedDiffWindow(scheme: scheme)
        try ViewSnapshot.expectMatch("diff-window-\(scheme)", window.renderDiff())
    }

    @Test("The inspector lists findings, and the discussion with the reply marked new",
          arguments: [DiffInspectorTab.findings, .discussion])
    func inspector(_ tab: DiffInspectorTab) async throws {
        let window = try await HostedDiffWindow(scheme: .light, inspectorTab: tab)
        try ViewSnapshot.expectMatch("diff-inspector-\(tab.rawValue.lowercased())-light", window.render())
    }

    @Test("The compact layout folds the view controls into one menu and puts finding actions on the title line",
          arguments: [ColorScheme.light, .dark])
    func compactLayout(_ scheme: ColorScheme) async throws {
        UserDefaults.standard.set(DiffToolbarLayout.compact.rawValue, forKey: LayoutOptions.diffToolbarKey)
        defer { UserDefaults.standard.removeObject(forKey: LayoutOptions.diffToolbarKey) }
        let window = try await HostedDiffWindow(scheme: scheme)
        try ViewSnapshot.expectMatch("diff-window-compact-\(scheme)", window.renderDiff())
    }

    @Test("Each finding-actions layout draws the inline finding's actions, Ask included",
          arguments: [FindingActionsLayout.bar, .strip, .agentMenu])
    func findingActionLayouts(_ layout: FindingActionsLayout) async throws {
        let name = "verdi-hosted-diff-layout"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(layout.rawValue, forKey: LayoutOptions.findingActionsKey)
        let window = try await HostedDiffWindow(scheme: .light, defaults: defaults)
        try ViewSnapshot.expectMatch("diff-window-actions-\(layout.rawValue)-light", window.renderDiff())
    }

    @Test("The files list shows beside the diff once asked for")
    func filesList() async throws {
        UserDefaults.standard.set(true, forKey: "review.diff.showsFileList")
        defer { UserDefaults.standard.removeObject(forKey: "review.diff.showsFileList") }
        let window = try await HostedDiffWindow(scheme: .light)
        try ViewSnapshot.expectMatch("diff-window-files-light", window.renderDiff())
    }
}

/// One saved review with a cached diff, hosted in its diff window
@MainActor
private final class HostedDiffWindow {
    private let window: HostedWindow
    private let directory: URL

    /// The whole window, or with `inspectorTab` only its inspector
    init(scheme: ColorScheme, inspectorTab: DiffInspectorTab? = nil,
         defaults: UserDefaults = .standard) async throws {
        _ = NSApplication.shared
        directory = FileManager.default.temporaryDirectory.appending(path: "hosted-diff-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.reviewMarkdown.write(to: directory.appending(path: "pr-8.md"), atomically: true, encoding: .utf8)

        let commit = "abc1234"

        // Whole hours, so the relative times read the same however long the test takes
        let reviewedAt = Date().addingTimeInterval(-3 * 3600)
        let reviewerComment = ReviewConversationComment(
            id: "c1", author: "reviewer-a", authorKind: .person,
            body: "Should this fall back when the experiment is off?", createdAt: reviewedAt
        )
        let reply = ReviewConversationComment(
            id: "c2", author: "author", authorKind: .person,
            body: "Yes, added in the next commit.", createdAt: Date().addingTimeInterval(-2 * 3600), inReplyToId: "c1"
        )
        let thread = ReviewConversationThread(id: "t1", kind: .inline, filePath: "Sources/Loader.swift", line: 5,
                                              comments: [reviewerComment])

        let store = ReviewedPRStore(storage: HostedMemoryStorage(), reviewsDirectory: directory)
        var review = ReviewedPR(prNumber: "8", prTitle: "Diff fixture",
                                prURL: URL(string: "https://github.com/o/r/pull/8")!,
                                repoPath: "o/r", author: "author", reviewedAt: reviewedAt,
                                reviewFilePath: "pr-8.md", commitSha: commit)
        // A fixed capture date: the Discussion header prints it
        review.conversation = ReviewConversationSnapshot(capturedAt: Date(timeIntervalSince1970: 1_790_000_000),
                                                         threads: [thread])
        store.add(review)

        var current = thread
        current.comments = [reviewerComment, reply]
        let live = ReviewConversationSnapshot(capturedAt: Date(), threads: [current])
        let workspace = ReviewWorkspaceRegistry.shared.workspace(for: review.id)
        workspace.fetchConversation = { _, _ in live }
        // Everything the window reads is loaded before it is hosted, so its first frame is final
        await workspace.load(review, store: store)
        await workspace.loadLiveConversation(for: review)
        workspace.rememberDiff(PRDiff(files: DiffParser.parse(Self.diffText)))

        if let inspectorTab {
            let inspector = DiffInspector(review: review, workspace: workspace, store: store,
                                          tab: .constant(inspectorTab))
            window = HostedWindow(NSHostingView(rootView: inspector.hostedForSnapshot(scheme)),
                                  size: CGSize(width: 340, height: 860), scheme: scheme)
        } else {
            let diffWindow = ReviewDiffWindow(reviewId: review.id, store: store)
            let root = diffWindow.defaultAppStorage(defaults).hostedForSnapshot(scheme)
            window = HostedWindow(NSHostingView(rootView: root),
                                  size: CGSize(width: 1280, height: 860), scheme: scheme)
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    func render() throws -> NSBitmapImageRep {
        try window.render()
    }

    /// The window without its inspector column, which the system draws in a material
    func renderDiff() throws -> NSBitmapImageRep {
        try render().leading(points: 920)
    }

    private static let reviewMarkdown = """
    # Review: PR #8

    ## Summary
    Diff fixture.

    <recommendations>
    [
      {"file": "Sources/Loader.swift", "line": 4, "type": "testing", "severity": "warning", "confidence": "high",
       "title": "Forwarding is untested", "comment": "No test reads the captured arguments."}
    ]
    </recommendations>
    """

    private static let diffText = """
    diff --git a/Sources/Loader.swift b/Sources/Loader.swift
    index 1111111..2222222 100644
    --- a/Sources/Loader.swift
    +++ b/Sources/Loader.swift
    @@ -1,4 +1,7 @@
     struct Loader {
         let primary: Source
    +    func loadMultimedia(region: Region) async throws -> [Item] {
    +        try await primary.loadMultimedia(region: region)
    +    }
         func load() {}
     }
    +
    """
}

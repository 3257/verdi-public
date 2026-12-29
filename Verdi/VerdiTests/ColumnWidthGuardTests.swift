import AppKit
import SwiftUI
import Testing
@testable import Verdi

@Suite("Column width guard")
@MainActor
struct ColumnWidthGuardTests {
    /// Two panes that will not shrink below 280 points each, as the PR detail's History and Comments did
    private var tooWide: some View {
        HStack(spacing: 0) {
            Color.red.frame(minWidth: 280)
            Color.blue.frame(minWidth: 280)
        }
    }

    /// The Activity column's kind chips: one flow row that wraps at its real width
    private var activityChips: some View {
        FlowLayout(spacing: 6) {
            ForEach(["All", "Reviewed (60)", "New commits reviewed (23)", "Not ready (212)",
                     "Skipped, too large (4)", "Review failed (1)"], id: \.self) { label in
                Text(label).padding(.horizontal, 8)
            }
        }
    }

    @Test("Content wider than its column neither widens it nor raises its minimum width")
    func guardBoundsWidth() {
        let guarded = NSHostingController(rootView: tooWide.modifier(ColumnWidthGuard()))
        #expect(guarded.sizeThatFits(in: CGSize(width: 400, height: 300)).width <= 400.5)
        #expect(guarded.sizeThatFits(in: CGSize(width: 0, height: 300)).width <= 0.5)

        let unguarded = NSHostingController(rootView: tooWide)
        #expect(unguarded.sizeThatFits(in: CGSize(width: 400, height: 300)).width > 400.5,
                "without the guard the content asks for more than the column")
    }

    @Test("A flow row answers the zero-width probe with its one-line width; the guard keeps it out of the minimum")
    func flowRowProbe() {
        let unguarded = NSHostingController(rootView: activityChips)
        #expect(unguarded.sizeThatFits(in: CGSize(width: 0, height: 300)).width > 360,
                "wider than the middle column's 360-point minimum: this is what cut the window")
        let guarded = NSHostingController(rootView: activityChips.modifier(ColumnWidthGuard()))
        #expect(guarded.sizeThatFits(in: CGSize(width: 0, height: 300)).width <= 0.5)
        #expect(guarded.sizeThatFits(in: CGSize(width: 360, height: 300)).width <= 360.5)
    }

    @Test("A split view in a guarded column starts after the floating sidebar, not under it")
    func guardKeepsSidebarInset() throws {
        let shell = NavigationSplitView {
            Color.clear.navigationSplitViewColumnWidth(280)
        } content: {
            VSplitView {
                Color.red.frame(minHeight: 50)
                Color.blue.frame(minHeight: 50)
            }
            .modifier(ColumnWidthGuard())
        } detail: {
            Color.clear
        }
        let host = NSHostingView(rootView: shell)
        let window = HostedWindow(host, size: CGSize(width: 1400, height: 600), scheme: .light)
        _ = try window.render()

        let columns = try #require(host.firstDescendant { $0.isVertical })
        let nested = try #require(host.firstDescendant { !$0.isVertical })
        let sidebarInset = try #require(columns.subviews.map(\.safeAreaInsets.left).max())
        guard sidebarInset > 0 else { return }  // the sidebar is not floating on this macOS version
        #expect(nested.safeAreaInsets.left == sidebarInset)
    }
}

private extension NSView {
    func firstDescendant(where matches: (NSSplitView) -> Bool) -> NSSplitView? {
        for subview in subviews {
            if let splitView = subview as? NSSplitView, matches(splitView) { return splitView }
            if let found = subview.firstDescendant(where: matches) { return found }
        }
        return nil
    }
}

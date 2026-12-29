import SwiftUI

/// Keeps a split-view column's content from setting the window's minimum width. AppKit measures
/// each column with a zero-width proposal; a view that answers with more than its column (a
/// `FlowLayout` reports its whole one-line width there) made the window wider than its frame,
/// cutting off every column. With this guard the column keeps its declared minimum, and content
/// that still does not fit runs under the next column's opaque surface.
///
/// Do not clip here. A clip puts AppKit-backed content such as a `VSplitView` in a container
/// that loses the column's safe area, so that content starts under the floating sidebar.
struct ColumnWidthGuard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
}

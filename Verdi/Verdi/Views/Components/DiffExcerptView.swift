import SwiftUI

/// A few diff lines under a finding in the triage deck, coloured as the diff window colours them,
/// with the lines the finding names marked. Long lines scroll sideways rather than wrap.
struct DiffExcerptView: View {
    let excerpt: DiffExcerpt
    /// GitHub discussion on the shown lines, drawn under its line as the diff window draws it
    var threads: [Int: [ReviewConversationThread]] = [:]
    /// Comments the review did not see
    var newCommentIDs: Set<String> = []
    /// The visible width, so a row's background spans it even when its code is short
    @State private var width: CGFloat = 0
    /// The lines and threads at full height, which the excerpt takes when the deck has room
    @State private var contentHeight: CGFloat = 0
    /// The least a long excerpt keeps before it scrolls, so a few lines stay readable under a long card
    private static let minimumScrollingHeight: CGFloat = 120

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "doc.text")
                    .foregroundStyle(.secondary)
                Text(excerpt.path)
                    .font(.appCodeMetadata)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            Divider()
            ScrollView([.horizontal, .vertical]) {
                VStack(alignment: .leading, spacing: 0) {
                    if excerpt.isCutAbove { gap }
                    ForEach(excerpt.lines) { line in
                        row(line)
                        if line.type != .deletion, let number = line.newLineNumber, let onLine = threads[number] {
                            ForEach(onLine) { thread in
                                ExcerptThreadCard(thread: thread, newCommentIDs: newCommentIDs)
                                    .frame(width: max(width - 24, 200), alignment: .leading)
                                    .padding(.leading, 12)
                                    .padding(.vertical, 4)
                            }
                        }
                    }
                    if excerpt.isCutBelow { gap }
                }
                .padding(.vertical, 4)
                .frame(minWidth: width, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollIndicators(.hidden, axes: .horizontal)
            // Its own height when the deck has room, and scrolling when not. Never fixedSize: the deck
            // has no scroll view, so a long thread became the column's minimum height and AppKit grew
            // the window past the screen to meet it.
            .frame(minHeight: min(contentHeight, Self.minimumScrollingHeight), maxHeight: contentHeight)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        }
        .background(Color.appEditorBackground)
        .clipShape(.rect(cornerRadius: AppCornerRadius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous)
                .stroke(Color.appSeparator, lineWidth: AppStroke.hairline)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Change in \(excerpt.path) around line \(excerpt.focus.lowerBound)")
        .accessibilityIdentifier("deck-diff-excerpt")
    }

    private var gap: some View {
        Text("⋯")
            .font(AppTypography.font(.caption, design: .monospaced))
            .foregroundStyle(.tertiary)
            .padding(.leading, 12)
    }

    private func row(_ line: DiffLine) -> some View {
        let isFocus = line.type != .deletion && line.newLineNumber.map(excerpt.focus.contains) == true
        return HStack(spacing: 0) {
            Text(line.oldLineNumber.map(String.init) ?? "")
                .frame(width: 40, alignment: .trailing)
                .foregroundStyle(.tertiary)
            Text(line.newLineNumber.map(String.init) ?? "")
                .frame(width: 40, alignment: .trailing)
                .foregroundStyle(.tertiary)
            Text(marker(line.type))
                .frame(width: 20)
                .foregroundStyle(markerColor(line.type))
            Text(line.content.isEmpty ? " " : line.content)
                .fixedSize()
                .padding(.trailing, 12)
        }
        .font(AppTypography.font(.caption, design: .monospaced))
        .padding(.vertical, 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background(line.type, isFocus: isFocus))
        // An overlay, so the marker takes the row's height instead of setting it
        .overlay(alignment: .leading) {
            if isFocus { Rectangle().fill(Color.appAction).frame(width: 3) }
        }
    }

    private func marker(_ type: DiffLineType) -> String {
        switch type {
        case .addition: "+"
        case .deletion: "−"
        case .context, .header: ""
        }
    }

    private func markerColor(_ type: DiffLineType) -> Color {
        switch type {
        case .addition: Color.appSuccess
        case .deletion: Color.appError
        case .context, .header: .secondary
        }
    }

    private func background(_ type: DiffLineType, isFocus: Bool) -> Color {
        if isFocus { return Color.appAction.opacity(0.14) }
        switch type {
        case .addition: return Color.appSuccess.opacity(0.10)
        case .deletion: return Color.appError.opacity(0.10)
        case .context, .header: return .clear
        }
    }
}

/// One GitHub thread under its line in the excerpt: who said what, and what is new since the review
private struct ExcerptThreadCard: View {
    let thread: ReviewConversationThread
    let newCommentIDs: Set<String>

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "bubble.left.and.text.bubble.right")
                    .foregroundStyle(Color.appRepository)
                Text(thread.comments.first?.author ?? "GitHub reviewer")
                    .font(AppTypography.font(.caption).weight(.semibold))
                if thread.comments.count > 1 {
                    AppStatusBadge(label: "\(thread.comments.count - 1) repl\(thread.comments.count == 2 ? "y" : "ies")", tone: .neutral)
                }
                if thread.isResolved { AppStatusBadge(label: "Resolved", tone: .neutral) }
                if thread.isOutdated { AppStatusBadge(label: "Outdated", tone: .neutral) }
                if thread.comments.contains(where: { newCommentIDs.contains($0.id) }) {
                    AppStatusBadge(label: "New since review", tone: .action)
                }
            }
            ForEach(Array(thread.comments.enumerated()), id: \.element.id) { index, comment in
                if index > 0 { Divider() }
                VStack(alignment: .leading, spacing: 2) {
                    if index > 0 {
                        Text(comment.author)
                            .font(AppTypography.font(.caption).weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    MarkdownText(markdown: comment.body, emptyMessage: "No comment text")
                        .font(AppTypography.font(.callout))
                }
            }
        }
        .padding(10)
        .background(Color.appRepository.opacity(0.08))
        .clipShape(.rect(cornerRadius: AppCornerRadius.control, style: .continuous))
        .overlay(alignment: .leading) {
            Rectangle().fill(Color.appRepository).frame(width: 3)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("GitHub discussion by \(thread.comments.map(\.author).joined(separator: ", "))")
        .accessibilityIdentifier("deck-excerpt-thread-\(thread.id)")
    }
}

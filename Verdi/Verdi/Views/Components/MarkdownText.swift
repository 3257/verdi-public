import SwiftUI

/// Markdown as the app renders it everywhere: headings, lists, quotes, tables and fenced code, with bold,
/// italics and inline code inside. A code span naming a file becomes a link, which the surrounding
/// screen turns into navigation through `OpenURLAction`.
///
/// It lays its blocks out without owning a scroll view. A regular stack is intentional here:
/// Markdown is frequently embedded in an already-lazy conversation or diff. Nesting lazy stacks
/// around multi-line `Text` can make SwiftUI repeatedly negotiate an unbounded height.
struct MarkdownText: View {
    let markdown: String
    /// Text shown when the markdown holds nothing to draw
    var emptyMessage: String?

    /// Parsed off the construction path: these views are rebuilt on every unrelated state change,
    /// and a long comment or review is tens of kilobytes.
    @State private var blocks: [Positioned] = []
    @State private var parsed = false

    private struct Positioned: Identifiable {
        let id: Int
        let block: ReviewMarkdownBlock
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(blocks) { entry in
                MarkdownBlockView(block: entry.block)
            }
            if parsed, blocks.isEmpty, let emptyMessage {
                Text(emptyMessage)
                    .font(AppTypography.font(.callout))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
        .task(id: markdown) {
            blocks = ReviewMarkdownParser.parse(GitHubMarkdown.sanitize(markdown))
                .enumerated()
                .map { Positioned(id: $0.offset, block: $0.element) }
            parsed = true
        }
    }
}

// MARK: - Blocks

/// One parsed block. Shared by the written review and by anything GitHub sends us.
struct MarkdownBlockView: View {
    let block: ReviewMarkdownBlock

    var body: some View {
        switch block {
        case .heading(let level, let text):
            Text(text)
                .font(headingFont(level))
                .padding(.top, level <= 2 ? 16 : 12)
                .padding(.bottom, 4)

        case .paragraph(let text):
            MarkdownInlineText(text)
                .padding(.vertical, 3)

        case .listItem(let marker, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker.map { "\($0)." } ?? "•")
                    .font(AppTypography.font(.callout).monospacedDigit())
                    .foregroundStyle(.secondary)
                MarkdownInlineText(text)
            }
            .padding(.vertical, 2)

        case .quote(let text):
            HStack(alignment: .top, spacing: 8) {
                Rectangle()
                    .fill(Color.appAction.opacity(0.5))
                    .frame(width: 3)
                MarkdownInlineText(text)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)

        case .code(let language, let text):
            VStack(alignment: .leading, spacing: 2) {
                if let language {
                    Text(language)
                        .font(AppTypography.font(.caption2))
                        .foregroundStyle(.secondary)
                }
                // Code must not widen the page, so it scrolls in its own lane
                ScrollView(.horizontal) {
                    Text(text)
                        .font(AppTypography.font(.caption, design: .monospaced))
                        .padding(8)
                }
                .scrollIndicators(.hidden)
                .background(Color.secondary.opacity(0.1))
                .clipShape(.rect(cornerRadius: AppCornerRadius.card, style: .continuous))
            }
            .padding(.vertical, 6)

        case .table(let headers, let rows):
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                    tableRow(headers, isHeader: true)
                    Divider()
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                        tableRow(row, isHeader: false)
                        if index < rows.count - 1 { Divider() }
                    }
                }
                .background(Color.appQuietFill.opacity(0.45))
                .clipShape(.rect(cornerRadius: AppCornerRadius.control, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous)
                        .stroke(Color.secondary.opacity(0.22), lineWidth: AppStroke.hairline)
                }
            }
            .scrollIndicators(.hidden)
            .padding(.vertical, 6)

        case .rule:
            Divider()
                .padding(.vertical, 10)
        }
    }

    @ViewBuilder
    private func tableRow(_ cells: [String], isHeader: Bool) -> some View {
        GridRow {
            ForEach(Array(cells.enumerated()), id: \.offset) { index, cell in
                MarkdownInlineText(cell, expands: false)
                    .fontWeight(isHeader ? .semibold : .regular)
                    .frame(minWidth: 80, maxWidth: 420, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(isHeader ? Color.appQuietFill : .clear)
                    .overlay(alignment: .trailing) {
                        if index < cells.count - 1 {
                            Rectangle()
                                .fill(Color.secondary.opacity(0.16))
                                .frame(width: AppStroke.hairline)
                        }
                    }
            }
        }
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: .title2.bold()
        case 2: .title3.bold()
        default: .headline
        }
    }
}

// MARK: - Inline

/// One line of prose with bold, italics and inline code, where a code span that names a file is a
/// link into the diff
struct MarkdownInlineText: View {
    private let text: AttributedString
    private let expands: Bool

    init(_ markdown: String, expands: Bool = true) {
        text = Self.attributed(markdown)
        self.expands = expands
    }

    var body: some View {
        Text(text)
            .font(AppTypography.font(.callout))
            .frame(maxWidth: expands ? .infinity : nil, alignment: .leading)
    }

    /// Inline-only parsing, so a stray `#` or `-` inside a sentence stays literal. Code spans get a
    /// monospaced face, and those naming a file become links the view turns into navigation.
    /// The prose comes from PR authors, bots and agents, so a link survives only when it opens a
    /// web page or a file in the diff: `file:`, `smb:` or an app's own scheme behind a harmless
    /// label would otherwise go straight to the system.
    static func attributed(_ markdown: String) -> AttributedString {
        var string = (try? AttributedString(
            markdown: markdown,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(markdown)

        for run in string.runs {
            if let link = run.link, !Self.opensSafely(link) {
                string[run.range].link = nil
            }
        }

        for run in string.runs where run.inlinePresentationIntent?.contains(.code) == true {
            string[run.range].font = AppTypography.font(.callout, design: .monospaced)
            let span = String(string[run.range].characters)
            if let reference = ReviewFileReference.parse(span), let url = reference.url {
                string[run.range].link = url
            } else {
                string[run.range].foregroundColor = .secondary
            }
        }
        return string
    }

    static func opensSafely(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "http", "https", ReviewFileReference.scheme: true
        default: false
        }
    }
}

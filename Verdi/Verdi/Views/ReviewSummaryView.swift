import SwiftUI

/// The written review: what the agents concluded per focus area, the incremental verdicts, and the
/// prose that never made it into a posted finding. Rendered from the saved Markdown; the
/// machine-readable blocks are stripped before parsing.
///
/// File references inside inline code (`Sources/File.swift:63`) are links that jump to the diff.
struct ReviewSummaryView: View {
    let content: String
    /// Same signature as the recommendations list, so both surfaces navigate the same way
    var onNavigateToFile: ((String, Int?) -> Void)?
    /// Blocks parsed already, for example by the review's loader; shown without parsing again
    var parsedBlocks: [ReviewMarkdownBlock]?

    /// Parsed when the content changes rather than on construction. This view is built on every
    /// render of the review screen, and a review is tens of kilobytes, so parsing in `init` put a
    /// full parse on the path of every unrelated state change.
    @State private var blocks: [Positioned] = []
    /// Distinguishes "not parsed yet" from "parsed to nothing", so the empty state does not flash
    @State private var parsed = false

    private struct Positioned: Identifiable {
        let id: Int
        let block: ReviewMarkdownBlock
    }

    private var shownBlocks: [Positioned] {
        parsedBlocks.map { $0.enumerated().map { Positioned(id: $0.offset, block: $0.element) } } ?? blocks
    }

    var body: some View {
        Group {
            if !parsed && parsedBlocks == nil {
                Color.clear
            } else if shownBlocks.isEmpty {
                ContentUnavailableView(
                    "Nothing written",
                    systemImage: "text.alignleft",
                    description: Text("This review saved no prose, only findings.")
                )
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(shownBlocks) { entry in
                            MarkdownBlockView(block: entry.block)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .textSelection(.enabled)
                }
            }
        }
        .task(id: content) {
            guard parsedBlocks == nil else { return }
            let parseTask = Task.detached(priority: .userInitiated) {
                ReviewMarkdownParser.parseProse(content)
            }
            let parsedBlocks = await withTaskCancellationHandler {
                await parseTask.value
            } onCancel: {
                parseTask.cancel()
            }
            guard !Task.isCancelled else { return }
            blocks = parsedBlocks
                .enumerated()
                .map { Positioned(id: $0.offset, block: $0.element) }
            parsed = true
        }
        .environment(\.openURL, OpenURLAction { url in
            guard let reference = ReviewFileReference(url: url) else { return .systemAction }
            onNavigateToFile?(reference.path, reference.line)
            return .handled
        })
    }
}

#Preview {
    ReviewSummaryView(content: """
    > **Incremental review** of commits `abc1234…def5678` (2 commits).

    ## Bugs & Logic

    The handler is installed after `apollo.subscribe`, see `Sources/Net/Client.swift:63`.

    - One item with `inline code`
    - Another with a **bold** lead

    ```swift
    let x = 1
    ```
    """)
    .frame(width: 600, height: 500)
}

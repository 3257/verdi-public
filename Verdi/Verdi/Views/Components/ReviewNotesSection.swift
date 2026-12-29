import SwiftUI

/// The written review (analysis per focus area, reasoning that never became a finding) as one row
/// above the findings that opens it in a sheet. Since the diff moved to its own window, these notes
/// showed only in the post sheet and on reviews without findings.
///
/// A sheet, not an inline disclosure: unfolded in place, the notes sat outside the findings' scroll
/// view, pushed the deck off screen and made the window taller than the screen.
struct ReviewNotesSection: View {
    let blocks: [ReviewMarkdownBlock]
    var onNavigateToFile: ((String, Int?) -> Void)?

    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "text.alignleft")
                    .foregroundStyle(Color.appAction)
                Text("Review notes")
                    .font(AppTypography.font(.subheadline))
                    .fontWeight(.semibold)
                Text(headings)
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.forward.square")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .background(Color.appControlBackground, in: .rect(cornerRadius: AppCornerRadius.card, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Read the written review")
        .accessibilityIdentifier("review-notes-toggle")
        .sheet(isPresented: $isPresented) {
            ReviewNotesSheet(blocks: blocks, subtitle: headings) { path, line in
                isPresented = false
                onNavigateToFile?(path, line)
            } onDone: {
                isPresented = false
            }
        }
    }

    /// "Bugs & Logic · Security · Error Handling": what the notes cover
    private var headings: String {
        blocks.compactMap { block -> String? in
            if case .heading(_, let text) = block { return text }
            return nil
        }
        .prefix(4)
        .joined(separator: " · ")
    }
}

private struct ReviewNotesSheet: View {
    let blocks: [ReviewMarkdownBlock]
    let subtitle: String
    let onNavigateToFile: (String, Int?) -> Void
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            AppSheetHeader(title: "Review notes", subtitle: subtitle.isEmpty ? nil : subtitle) {
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
            }
            Divider()
            AppSheetBody {
                // Blocks repeat ("No findings." per focus area), so they are identified by position
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    MarkdownBlockView(block: block)
                }
            }
            .environment(\.openURL, OpenURLAction { url in
                guard let reference = ReviewFileReference(url: url) else { return .systemAction }
                onNavigateToFile(reference.path, reference.line)
                return .handled
            })
            .accessibilityIdentifier("review-notes-content")
        }
        .frame(minWidth: 560, idealWidth: 720, minHeight: 360, idealHeight: 620)
    }
}

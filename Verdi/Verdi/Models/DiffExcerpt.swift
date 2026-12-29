import Foundation

/// The few diff lines around one finding: the hunk that holds its line, cut to `context` lines
/// on each side of the lines it names (its own, or its suggestion's range). Nothing else of the
/// PR is loaded or drawn, so the triage deck can show the change under the finding.
struct DiffExcerpt: Equatable {
    let path: String
    let lines: [DiffLine]
    /// New-file lines the finding names, highlighted
    let focus: ClosedRange<Int>
    let isCutAbove: Bool
    let isCutBelow: Bool

    enum Outcome: Equatable {
        case excerpt(DiffExcerpt)
        /// The finding names a file or line the diff does not show, with the reason
        case notInDiff(String)
        /// A general finding with no file
        case noLocation
    }

    static let defaultContext = 6

    static func make(for finding: PRRecommendation, in diff: PRDiff, context: Int = defaultContext) -> Outcome {
        guard let file = finding.file else { return .noLocation }
        guard let fileDiff = diff.files.first(where: { $0.displayPath == file }) else {
            return .notInDiff("\(file) is not in this diff.")
        }
        if let reason = finding.unplacedReason(in: fileDiff) { return .notInDiff(reason) }
        guard let line = finding.line else { return .notInDiff("It names the file but no line.") }

        let block = finding.postableSuggestion
        let start = block?.startLine ?? line
        let end = max(start, start + (block?.lineCount ?? 1) - 1)
        let names = { (diffLine: DiffLine) in
            diffLine.type != .deletion && diffLine.newLineNumber.map { (start...end).contains($0) } == true
        }
        guard let hunk = fileDiff.hunks.first(where: { $0.lines.contains(where: names) }),
              let first = hunk.lines.firstIndex(where: names),
              let last = hunk.lines.lastIndex(where: names) else {
            return .notInDiff("Line \(line) is not in the diff.")
        }
        let lower = max(hunk.lines.startIndex, first - context)
        let upper = min(hunk.lines.endIndex - 1, last + context)
        return .excerpt(DiffExcerpt(
            path: file,
            lines: Array(hunk.lines[lower...upper]).filter { $0.type != .header },
            focus: start...end,
            isCutAbove: lower > hunk.lines.startIndex,
            isCutBelow: upper < hunk.lines.endIndex - 1
        ))
    }

    /// New-file lines the excerpt shows
    var shownLines: Set<Int> {
        Set(lines.filter { $0.type != .deletion }.compactMap(\.newLineNumber))
    }

    /// GitHub inline threads on the lines this excerpt shows, by line, oldest first on each line
    func threads(from all: [ReviewConversationThread]) -> [Int: [ReviewConversationThread]] {
        let shown = shownLines
        let matching = all.filter { thread in
            thread.kind == .inline && thread.filePath == path && !thread.comments.isEmpty
                && thread.line.map(shown.contains) == true
        }
        return Dictionary(grouping: matching) { $0.line ?? 0 }
            .mapValues { $0.sorted { ($0.comments.first?.createdAt ?? .distantPast) < ($1.comments.first?.createdAt ?? .distantPast) } }
    }
}

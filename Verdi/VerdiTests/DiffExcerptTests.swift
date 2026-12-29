import Foundation
import Testing
@testable import Verdi

/// The triage deck shows only the lines around a finding, from the one hunk that holds them
@Suite("Diff excerpt for one finding")
struct DiffExcerptTests {
    /// Line 20 is added in a hunk of new lines 10–34; another hunk and another file exist too
    private let diff: PRDiff = {
        var lines: [DiffLine] = [DiffLine(type: .header, content: "@@ -10,24 +10,25 @@")]
        for number in 10...34 {
            lines.append(number == 20
                ? DiffLine(type: .addition, content: "line \(number)", newLineNumber: number)
                : DiffLine(type: .context, content: "line \(number)", oldLineNumber: number, newLineNumber: number))
            if number == 19 { lines.append(DiffLine(type: .deletion, content: "old 19b", oldLineNumber: 20)) }
        }
        let first = DiffHunk(header: "@@ -10,24 +10,25 @@", oldStart: 10, oldCount: 24, newStart: 10, newCount: 25, lines: lines)
        let second = DiffHunk(header: "@@ -80,1 +81,1 @@", oldStart: 80, oldCount: 1, newStart: 81, newCount: 1,
                              lines: [DiffLine(type: .addition, content: "far away", newLineNumber: 81)])
        let other = FileDiff(oldPath: "b.swift", newPath: "b.swift", hunks: [
            DiffHunk(header: "@@ -1 +1 @@", oldStart: 1, oldCount: 1, newStart: 1, newCount: 1,
                     lines: [DiffLine(type: .addition, content: "b", newLineNumber: 1)])
        ])
        return PRDiff(files: [FileDiff(oldPath: "a.swift", newPath: "a.swift", hunks: [first, second]), other])
    }()

    private func excerpt(_ finding: PRRecommendation, context: Int = 3) -> DiffExcerpt? {
        if case .excerpt(let excerpt) = DiffExcerpt.make(for: finding, in: diff, context: context) { return excerpt }
        return nil
    }

    @Test("Only the finding's hunk, cut to the context on each side, with the removed line kept")
    func cutsToContext() throws {
        let cut = try #require(excerpt(PRRecommendation(file: "a.swift", line: 20, title: "t", comment: "c")))
        #expect(cut.path == "a.swift")
        #expect(cut.focus == 20...20)
        #expect(cut.lines.map(\.content) == ["line 18", "line 19", "old 19b", "line 20", "line 21", "line 22", "line 23"])
        #expect(cut.isCutAbove && cut.isCutBelow)
        #expect(!cut.lines.contains { $0.content == "far away" || $0.content == "b" }, "nothing from other hunks or files")
    }

    @Test("A suggestion's whole range is in focus")
    func suggestionRange() throws {
        var finding = PRRecommendation(file: "a.swift", line: 20, title: "t", comment: "c")
        finding.applySuggestion(DiffSuggestion(path: "a.swift", startLine: 20, lineCount: 3, replacement: "x\ny\nz"))
        let cut = try #require(excerpt(finding, context: 1))
        #expect(cut.focus == 20...22)
        #expect(cut.lines.first?.content == "old 19b")
        #expect(cut.lines.last?.content == "line 23")
    }

    @Test("Near the top of a hunk the excerpt starts at the hunk, not before it")
    func clampsToHunk() throws {
        let cut = try #require(excerpt(PRRecommendation(file: "a.swift", line: 11, title: "t", comment: "c")))
        #expect(cut.lines.first?.content == "line 10")
        #expect(!cut.isCutAbove)
    }

    @Test("A line outside the hunks, an unknown file, an unconfirmed line and a general finding say so")
    func outsideTheDiff() {
        #expect(DiffExcerpt.make(for: PRRecommendation(file: "a.swift", line: 60, title: "t", comment: "c"), in: diff)
                == .notInDiff("Line 60 is not in the diff. GitHub takes inline comments only on lines a hunk shows."))
        #expect(DiffExcerpt.make(for: PRRecommendation(file: "z.swift", line: 1, title: "t", comment: "c"), in: diff)
                == .notInDiff("z.swift is not in this diff."))
        let unconfirmed = PRRecommendation(file: "a.swift", line: 20, title: "t", comment: "c", lineCheck: .unconfirmed)
        if case .notInDiff = DiffExcerpt.make(for: unconfirmed, in: diff) {} else { Issue.record("an unconfirmed line is not shown as fact") }
        #expect(DiffExcerpt.make(for: PRRecommendation(title: "t", comment: "c"), in: diff) == .noLocation)
    }

    @Test("Only threads on the excerpt's own lines in its own file are shown, by line")
    func threadsOnShownLines() throws {
        let cut = try #require(excerpt(PRRecommendation(file: "a.swift", line: 20, title: "t", comment: "c")))
        func thread(_ id: String, file: String = "a.swift", line: Int?, kind: ReviewConversationThread.Kind = .inline) -> ReviewConversationThread {
            ReviewConversationThread(id: id, kind: kind, filePath: file, line: line, comments: [
                ReviewConversationComment(id: "c-\(id)", author: "a", authorKind: .person, body: "b", createdAt: Date())
            ])
        }
        let byLine = cut.threads(from: [
            thread("on", line: 20), thread("near", line: 22), thread("outside", line: 40),
            thread("other-file", file: "b.swift", line: 20), thread("general", line: nil, kind: .general),
        ])
        #expect(byLine[20]?.map(\.id) == ["on"])
        #expect(byLine[22]?.map(\.id) == ["near"])
        #expect(byLine.count == 2)
    }
}

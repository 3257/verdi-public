import Foundation
import SwiftUI
import Testing
@testable import Verdi

@Suite("Diff rendering")
struct DiffRenderingTests {
    @Test("A code chunk colours each line by type and keeps empty lines and missing sides one line high")
    func codeTextLines() {
        let lines: [DiffLine?] = [
            DiffLine(type: .addition, content: "added", newLineNumber: 1),
            DiffLine(type: .context, content: "", oldLineNumber: 1, newLineNumber: 2),
            nil
        ]
        let text = DiffCodeText.attributed(lines)
        #expect(String(text.characters) == "added\n \n ")
        let runs = text.runs.map { String(text[$0.range].characters) }
        #expect(runs.first == "added")
    }

    @Test("Equal lines make equal chunks, so SwiftUI can skip rebuilding them")
    func codeTextEquatable() {
        let line = DiffLine(type: .context, content: "let x = 1", oldLineNumber: 3, newLineNumber: 3)
        #expect(DiffCodeText(lines: [line]) == DiffCodeText(lines: [line]))
        #expect(DiffCodeText(lines: [line]) != DiffCodeText(lines: [nil]))
    }

    @Test("Only a file's first finding expands it, so editing or selecting one keeps collapsed files closed")
    func newlyCommentedFiles() {
        #expect(PRDiffView.newlyCommented(before: ["a.swift", "b.swift"], after: ["a.swift", "b.swift"]).isEmpty)
        #expect(PRDiffView.newlyCommented(before: ["a.swift", nil], after: ["a.swift", "c.swift", nil]) == ["c.swift"])
    }
}

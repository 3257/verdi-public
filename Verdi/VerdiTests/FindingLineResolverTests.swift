import Testing
import Foundation
@testable import Verdi

/// The deterministic line check: a reviewer's line number is checked against the code it quotes,
/// in the file at the reviewed commit, and posting and the diff then agree on where it goes.
@Suite("Finding line resolver")
struct FindingLineResolverTests {
    private let file = [
        "import Foundation",                                  // 1
        "",                                                   // 2
        "struct Strip: View {",                               // 3
        "    @ViewBuilder",                                   // 4
        "    func body(content: Content) -> some View {",     // 5
        "        if isEnabled {",                             // 6
        "            content.ignoresSafeArea(edges: edges)",  // 7
        "        } else {",                                   // 8
        "            content",                                // 9
        "        }",                                          // 10
        "    }",                                              // 11
        "}",                                                  // 12
        "let other = content.ignoresSafeArea(edges: edges)",  // 13
    ]

    private func finding(line: Int?, anchor: String?, file: String? = "Strip.swift") -> PRRecommendation {
        PRRecommendation(file: file, line: line, type: .bug, severity: .warning, confidence: .high,
                         title: "Branch rebuilds the view", comment: "Identity changes.", anchor: anchor)
    }

    private func resolve(_ findings: [PRRecommendation], changed: Set<Int> = []) -> [PRRecommendation] {
        FindingLineResolver.resolve(findings, fileText: { [file] path in
            path == "Strip.swift" ? .complete(file) : nil
        }, changedLines: ["Strip.swift": changed])
    }

    @Test("The quote on the reported line verifies it and keeps the id")
    func verifiesReportedLine() throws {
        let original = finding(line: 6, anchor: "if isEnabled {")
        let resolved = try #require(resolve([original]).first)
        #expect(resolved.lineCheck == .verified)
        #expect(resolved.line == 6)
        #expect(resolved.id == original.id)
    }

    @Test("Indentation and inner spacing are not evidence")
    func ignoresWhitespace() {
        let resolved = resolve([finding(line: 6, anchor: "  if   isEnabled  {\t")])
        #expect(resolved.first?.lineCheck == .verified)
    }

    @Test("An off-by-a-few line moves to the quoted code and keeps the reported line")
    func correctsNearbyLine() throws {
        let resolved = try #require(resolve([finding(line: 4, anchor: "if isEnabled {")]).first)
        #expect(resolved.lineCheck == .corrected)
        #expect(resolved.line == 6)
        #expect(resolved.reportedLine == 4)
        #expect(resolved.id == PRRecommendation.deterministicId(
            file: "Strip.swift", line: 6, title: resolved.title, comment: resolved.comment))
    }

    @Test("A whole-line match beats a nearer partial one")
    func exactBeatsPartial() {
        let resolved = resolve([finding(line: 12, anchor: "content.ignoresSafeArea(edges: edges)")])
        // Line 13 holds the call inside a longer line and is nearer; line 7 is the line itself
        #expect(resolved.first?.line == 7)
    }

    @Test("Of two whole-line occurrences the nearer one wins")
    func picksNearestOccurrence() {
        let lines = ["first()", "x", "x", "x", "first()"]
        let resolved = FindingLineResolver.resolve([finding(line: 4, anchor: "first()", file: "T.swift")],
                                                   fileText: { _ in .complete(lines) })
        #expect(resolved.first?.line == 5)
    }

    @Test("A tie goes to a line GitHub can comment on")
    func tieBreaksToChangedLine() {
        let tied = ["abc()", "x", "abc()"]
        let resolved = FindingLineResolver.resolve([finding(line: 2, anchor: "abc()", file: "T.swift")],
                                                   fileText: { _ in .complete(tied) },
                                                   changedLines: ["T.swift": [3]])
        #expect(resolved.first?.line == 3)
    }

    @Test("A quote that is nowhere in the file leaves the line unconfirmed")
    func unconfirmedWhenMissing() throws {
        let resolved = try #require(resolve([finding(line: 6, anchor: "if isDisabled {")]).first)
        #expect(resolved.lineCheck == .unconfirmed)
        #expect(resolved.line == 6)
    }

    @Test("A lone brace verifies only where reported and never moves a finding")
    func weakQuoteDoesNotMove() {
        #expect(resolve([finding(line: 10, anchor: "}")]).first?.lineCheck == .verified)
        let moved = resolve([finding(line: 6, anchor: "}")]).first
        #expect(moved?.lineCheck == .unconfirmed)
        #expect(moved?.line == 6)
    }

    @Test("A copied diff marker and a trailing ellipsis are dropped from the quote")
    func toleratesCopiedMarkers() {
        #expect(resolve([finding(line: 7, anchor: "+            content.ignoresSafeArea(edges: edges)")]).first?.lineCheck == .verified)
        #expect(resolve([finding(line: 5, anchor: "func body(content: Content) ...")]).first?.lineCheck == .verified)
    }

    @Test("A missing quote leaves the line standing, marked unchecked")
    func noAnchor() {
        let resolved = resolve([finding(line: 6, anchor: nil)]).first
        #expect(resolved?.lineCheck == .noAnchor)
        #expect(resolved?.line == 6)
    }

    @Test("An unreadable file and a general finding are left alone")
    func uncheckedWhenNoSource() {
        let unknown = finding(line: 3, anchor: "struct Strip: View {", file: "Other.swift")
        let general = finding(line: nil, anchor: nil, file: nil)
        let resolved = resolve([unknown, general])
        #expect(resolved == [unknown, general])
    }

    @Test("With only the hunks known, a quote outside them stays unchecked rather than unconfirmed")
    func hunksOnlyIsCautious() {
        let hunks: [Int: String] = [20: "let value = compute()", 21: "use(value)"]
        let source: (String) -> FindingLineResolver.FileText? = { _ in .hunksOnly(hunks) }
        let outside = FindingLineResolver.resolve([finding(line: 90, anchor: "return cachedValue ?? fallback")], fileText: source)
        #expect(outside.first?.lineCheck == nil)
        let inside = FindingLineResolver.resolve([finding(line: 19, anchor: "let value = compute()")], fileText: source)
        #expect(inside.first?.lineCheck == .corrected)
        #expect(inside.first?.line == 20)
    }

    @Test("A moved finding's separate suggestion start moves with it")
    func suggestionStartShifts() {
        var original = finding(line: 4, anchor: "if isEnabled {")
        original.suggestion = "if flag {"
        original.suggestionStartLine = 5
        let resolved = resolve([original]).first
        #expect(resolved?.line == 6)
        #expect(resolved?.suggestionStartLine == 7)
    }

    @Test("An already checked finding is not checked again")
    func idempotent() {
        let once = resolve([finding(line: 4, anchor: "if isEnabled {")])
        #expect(resolve(once) == once)
    }

    @Test("The review output's block is rewritten with checked lines and still parses")
    func rewritesBlock() throws {
        let output = """
        ## Bugs
        Prose before the block.
        <recommendations>
        [{"file": "Strip.swift", "line": 4, "anchor": "if isEnabled {", "type": "bug", "severity": "warning",
          "title": "Branch rebuilds the view", "comment": "Identity changes.", "confidence": "high"}]
        </recommendations>
        """
        let result = FindingLineResolver.resolveBlock(in: output, scheme: .standard, fileText: { [file] _ in .complete(file) })
        #expect(result.output.hasPrefix("## Bugs\nProse before the block.\n"))
        #expect(result.summary.corrected == 1)
        let parsed = try #require(RecommendationParser.parse(from: result.output).first)
        #expect(parsed.line == 6)
        #expect(parsed.lineCheck == .corrected)
        #expect(parsed.reportedLine == 4)
        #expect(parsed.anchor == "if isEnabled {")
    }

    @Test("A check result written by the agent itself is ignored")
    func agentCannotSkipTheCheck() throws {
        let output = """
        <recommendations>
        [{"file": "Strip.swift", "line": 2, "anchor": "if isDisabled {", "line_check": "verified",
          "reported_line": 2, "title": "t", "comment": "c", "confidence": "high"}]
        </recommendations>
        """
        let result = FindingLineResolver.resolveBlock(in: output, scheme: .standard, fileText: { [file] _ in .complete(file) })
        let parsed = try #require(RecommendationParser.parse(from: result.output).first)
        #expect(parsed.lineCheck == .unconfirmed)
        #expect(parsed.reportedLine == nil)
    }

    @Test("Output whose block cannot be read is returned untouched")
    func malformedBlockUntouched() {
        let output = "<recommendations>\n[{\"file\": \n</recommendations>"
        let result = FindingLineResolver.resolveBlock(in: output, scheme: .standard, fileText: { _ in nil })
        #expect(result.output == output)
        #expect(result.summary.isEmpty)
    }

    @Test("A path that leaves the checkout is never read")
    func confinesPaths() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "line-resolver-\(UUID().uuidString)")
        let checkout = root.appending(path: "checkout")
        try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "inside()\n".write(to: checkout.appending(path: "A.swift"), atomically: true, encoding: .utf8)
        try "secret()\n".write(to: root.appending(path: "Outside.swift"), atomically: true, encoding: .utf8)
        let source = FindingLineResolver.fileTextSource(roots: [checkout])
        guard case .complete(let lines) = source("A.swift") else {
            Issue.record("The checked-out file should be read")
            return
        }
        #expect(lines.first == "inside()")
        #expect(source("../Outside.swift").map { _ in true } == nil)
    }
}

@Suite("Diff line numbering")
struct DiffLineNumberingTests {
    @Test("Added and context lines carry their new-file number; removed lines carry none")
    func numbersHunkLines() {
        let diff = """
        diff --git a/A.swift b/A.swift
        --- a/A.swift
        +++ b/A.swift
        @@ -9,4 +9,4 @@ struct A {
         let a = 1
        -let b = 2
        --- not a header, a removed line
        +let b = 3
        ++++ not a header, an added line
         let c = 4
        \\ No newline at end of file
        """
        let lines = DiffLineNumbering.annotate(diff).split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines[0] == "diff --git a/A.swift b/A.swift")
        #expect(lines[2] == "+++ b/A.swift")
        #expect(lines[3] == "@@ -9,4 +9,4 @@ struct A {")
        #expect(lines[4] == " 9  let a = 1")
        #expect(lines[5] == "   -let b = 2")
        #expect(lines[6] == "   --- not a header, a removed line")
        #expect(lines[7] == "10 +let b = 3")
        #expect(lines[8] == "11 ++++ not a header, an added line")
        #expect(lines[9] == "12  let c = 4")
        #expect(lines[10] == "   \\ No newline at end of file")
    }

    @Test("A second file and a header without lengths restart the count")
    func multipleFiles() {
        let diff = """
        --- a/A.swift
        +++ b/A.swift
        @@ -1 +1 @@
        -old
        +new
        --- a/B.swift
        +++ b/B.swift
        @@ -0,0 +1,2 @@
        +first
        +second
        """
        let annotated = DiffLineNumbering.annotate(diff)
        #expect(annotated.contains("\n1 +new\n--- a/B.swift\n+++ b/B.swift\n"))
        #expect(annotated.hasSuffix("\n1 +first\n2 +second"))
    }
}

@Suite("Finding placement")
struct FindingPlacementTests {
    private let fileDiff: FileDiff = {
        let lines = [
            DiffLine(type: .context, content: "func foo() {", oldLineNumber: 1, newLineNumber: 1),
            DiffLine(type: .addition, content: "    added()", newLineNumber: 2),
            DiffLine(type: .context, content: "}", oldLineNumber: 2, newLineNumber: 3),
        ]
        let hunk = DiffHunk(header: "@@ -1,2 +1,3 @@", oldStart: 1, oldCount: 2, newStart: 1, newCount: 3, lines: lines)
        return FileDiff(oldPath: "a.swift", newPath: "a.swift", hunks: [hunk])
    }()

    @Test("A line in a hunk is placeable; one outside says why not")
    func placeableLines() {
        #expect(PRRecommendation(file: "a.swift", line: 2, title: "t", comment: "c").isPlaceable(in: fileDiff))
        let outside = PRRecommendation(file: "a.swift", line: 93, title: "t", comment: "c")
        #expect(!outside.isPlaceable(in: fileDiff))
        #expect(outside.unplacedReason(in: fileDiff)?.contains("Line 93 is not in the diff") == true)
    }

    @Test("An unconfirmed line is never placed, even inside a hunk")
    func unconfirmedNotPlaced() {
        let finding = PRRecommendation(file: "a.swift", line: 2, title: "t", comment: "c", lineCheck: .unconfirmed)
        #expect(!finding.isPlaceable(in: fileDiff))
        let partition = GitHubService.partitionForReview(findings: [finding], diff: PRDiff(files: [fileDiff]))
        #expect(partition.unanchored == [finding])
    }

    @Test("A suggestion is placed on the lines it replaces")
    func suggestionRangeDecides() {
        var finding = PRRecommendation(file: "a.swift", line: 9, title: "t", comment: "c")
        finding.applySuggestion(DiffSuggestion(path: "a.swift", startLine: 2, lineCount: 2, replacement: "x\ny"))
        #expect(finding.isPlaceable(in: fileDiff))
    }
}

@Suite("Finding line fields")
struct FindingLineFieldsTests {
    @Test("Anchor and check survive serialize and parse; old JSON still reads")
    func roundTrip() throws {
        let finding = PRRecommendation(file: "a.swift", line: 6, title: "t", comment: "c",
                                       anchor: "if isEnabled {", lineCheck: .corrected, reportedLine: 4)
        let parsed = try #require(RecommendationParser.parse(from: RecommendationParser.serialize([finding])).first)
        #expect(parsed.anchor == "if isEnabled {")
        #expect(parsed.lineCheck == .corrected)
        #expect(parsed.reportedLine == 4)

        let legacy = Data(#"{"id":"\#(UUID().uuidString)","title":"t","comment":"c","line":3}"#.utf8)
        let decoded = try JSONDecoder().decode(PRRecommendation.self, from: legacy)
        #expect(decoded.anchor == nil && decoded.lineCheck == nil && decoded.reportedLine == nil)

        let future = Data(#"{"id":"\#(UUID().uuidString)","title":"t","comment":"c","lineCheck":"someday"}"#.utf8)
        #expect(try JSONDecoder().decode(PRRecommendation.self, from: future).lineCheck == nil)
    }

    @Test("The format instructions ask for the anchor and the new-file line")
    func promptAsksForAnchor() {
        let text = RecommendationParser.promptInstructions(scheme: .standard)
        #expect(text.contains("\"anchor\""))
        #expect(text.contains("Never count lines down from an @@ hunk header"))
    }
}

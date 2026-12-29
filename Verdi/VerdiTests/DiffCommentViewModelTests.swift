import Testing
@testable import Verdi

@Suite("DiffCommentViewModel Tests")
@MainActor
struct DiffCommentViewModelTests {
    @Test("startAddingComment sets state")
    func startAddingComment() {
        let vm = DiffCommentViewModel()
        vm.startAddingComment(file: "test.swift", line: 42)
        #expect(vm.isAddingComment == true)
        #expect(vm.commentTargetLine == 42)
        #expect(vm.commentTargetFile == "test.swift")
    }

    @Test("cancelAddingComment clears state")
    func cancelAddingComment() {
        let vm = DiffCommentViewModel()
        vm.startAddingComment(file: "test.swift", line: 42)
        vm.draftCommentTitle = "Title"
        vm.cancelAddingComment()
        #expect(vm.isAddingComment == false)
        #expect(vm.commentTargetLine == nil)
        #expect(vm.commentTargetFile == nil)
    }

    @Test("createRecommendation returns nil with empty fields")
    func emptyFieldsReturnsNil() {
        let vm = DiffCommentViewModel()
        vm.startAddingComment(file: "test.swift", line: 42)
        #expect(vm.createRecommendation() == nil)
    }

    @Test("createRecommendation returns nil with empty title")
    func emptyTitleReturnsNil() {
        let vm = DiffCommentViewModel()
        vm.startAddingComment(file: "test.swift", line: 42)
        vm.draftCommentText = "Body"
        #expect(vm.createRecommendation() == nil)
    }

    @Test("createRecommendation returns nil with empty text")
    func emptyTextReturnsNil() {
        let vm = DiffCommentViewModel()
        vm.startAddingComment(file: "test.swift", line: 42)
        vm.draftCommentTitle = "Title"
        #expect(vm.createRecommendation() == nil)
    }

    @Test("createRecommendation returns valid recommendation")
    func validRecommendation() {
        let vm = DiffCommentViewModel()
        vm.startAddingComment(file: "test.swift", line: 42)
        vm.draftCommentTitle = "Title"
        vm.draftCommentText = "Body"
        let rec = vm.createRecommendation()
        #expect(rec?.file == "test.swift")
        #expect(rec?.line == 42)
        #expect(rec?.title == "Title")
        #expect(rec?.comment == "Body")
        #expect(rec?.isApproved == true)  // Auto-approved
        #expect(rec?.isApplied == false)
    }

    @Test("createRecommendation returns nil when no target set")
    func noTargetReturnsNil() {
        let vm = DiffCommentViewModel()
        // Don't call startAddingComment
        vm.draftCommentTitle = "Title"
        vm.draftCommentText = "Body"
        #expect(vm.createRecommendation() == nil)
    }

    @Test("severity defaults to suggestion")
    func defaultSeverity() {
        let vm = DiffCommentViewModel()
        vm.startAddingComment(file: "test.swift", line: 42)
        #expect(vm.draftCommentSeverity == .suggestion)
    }

    @Test("startAddingComment resets severity to default")
    func resetsSeverity() {
        let vm = DiffCommentViewModel()
        vm.draftCommentSeverity = .critical
        vm.startAddingComment(file: "test.swift", line: 42)
        #expect(vm.draftCommentSeverity == .suggestion)
    }
}

// MARK: - File Order

@Suite("PR diff file order")
struct PRDiffFileOrderTests {
    @Test("A diff with a path twice keeps the first position")
    func diffFileOrderToleratesDuplicates() {
        let diff = PRDiff(files: [
            FileDiff(oldPath: "a.swift", newPath: nil),
            FileDiff(oldPath: nil, newPath: "a.swift"),
            FileDiff(),
            FileDiff(),
            FileDiff(newPath: "b.swift")
        ])
        #expect(diff.fileOrder == ["a.swift": 0, "unknown": 2, "b.swift": 4])
    }
}

// MARK: - Hunk Parsing

@Suite("Diff parser hunk bodies")
struct DiffParserHunkTests {
    private func lines(_ diff: String) -> [DiffLine] {
        DiffParser.parse(diff).flatMap(\.hunks).flatMap(\.lines)
    }

    @Test("A deleted SQL comment reads like a file header but stays a deletion, and the hunk continues")
    func deletedDoubleDashLine() {
        let diff = """
        diff --git a/q.sql b/q.sql
        --- a/q.sql
        +++ b/q.sql
        @@ -1,2 +1,2 @@
        --- legacy note
         SELECT 1;
        +SELECT 2;
        """
        let parsed = lines(diff)
        #expect(parsed.map(\.type) == [.deletion, .context, .addition])
        #expect(parsed.first?.content == "-- legacy note")
        #expect(parsed.last?.newLineNumber == 2)
    }

    @Test("A deleted YAML or Markdown rule and an added ++ line keep their lines")
    func deletedRuleAndAddedPlusPlus() {
        let diff = """
        diff --git a/a.md b/a.md
        --- a/a.md
        +++ b/a.md
        @@ -1,2 +1,2 @@
        ----
        +++x
         tail
        """
        let parsed = lines(diff)
        #expect(parsed.map(\.type) == [.deletion, .addition, .context])
        #expect(parsed.map(\.content) == ["---", "++x", "tail"])
        #expect(parsed.last?.oldLineNumber == 2 && parsed.last?.newLineNumber == 2)
    }

    @Test("Omitted counts mean one line, and several hunks and files all parse")
    func omittedCountsAndSeveralHunks() {
        let diff = """
        diff --git a/one.txt b/one.txt
        --- a/one.txt
        +++ b/one.txt
        @@ -1 +1 @@
        --- old
        +++ new
        @@ -10,2 +10,2 @@ func f()
         keep
        -gone
        +came
        diff --git a/two.txt b/two.txt
        --- a/two.txt
        +++ b/two.txt
        @@ -5 +5,2 @@
         same
        +added
        """
        let files = DiffParser.parse(diff)
        #expect(files.map(\.displayPath) == ["one.txt", "two.txt"])
        #expect(files.first?.hunks.count == 2)
        #expect(files.first?.hunks.first?.lines.map(\.content) == ["-- old", "++ new"])
        #expect(files.first?.hunks.last?.lines.map(\.type) == [.context, .deletion, .addition])
        #expect(files.first?.hunks.last?.lines.last?.newLineNumber == 11)
        #expect(files.last?.hunks.first?.lines.map(\.content) == ["same", "added"])
    }

    @Test("A hand-written header that undercounts keeps its later body lines, but not a file header")
    func undercountedHeader() {
        let diff = """
        diff --git a/a.txt b/a.txt
        @@ -1 +1 @@
         a
        +b
        --- a/stray.txt
        """
        #expect(lines(diff).map(\.content) == ["a", "b"])
    }

    @Test("No-newline markers are skipped without ending the hunk or the file")
    func noNewlineMarker() {
        let diff = """
        diff --git a/a.txt b/a.txt
        --- a/a.txt
        +++ b/a.txt
        @@ -1,2 +1,2 @@
         first
        -old
        \\ No newline at end of file
        +new
        \\ No newline at end of file
        diff --git a/b.txt b/b.txt
        --- a/b.txt
        +++ b/b.txt
        @@ -1 +1 @@
        -b
        +c

        """
        let files = DiffParser.parse(diff)
        #expect(files.count == 2)
        #expect(files.first?.hunks.first?.lines.map(\.content) == ["first", "old", "new"])
        #expect(files.last?.hunks.first?.lines.map(\.content) == ["b", "c"])
    }
}

// MARK: - Segment Identity

@Suite("Diff segment identity")
@MainActor
struct DiffSegmentIdentityTests {
    @Test("Rebuilding a segment from the same lines keeps its id, so ForEach keeps its view")
    func segmentIdsAreStable() {
        let lines = [DiffLine(type: .addition, content: "a", newLineNumber: 1),
                     DiffLine(type: .context, content: "b", oldLineNumber: 1, newLineNumber: 2)]
        #expect(DiffSegment(lines: lines).id == DiffSegment(lines: lines).id)
        #expect(DiffSegment(lines: lines).id != DiffSegment(lines: Array(lines.dropFirst())).id)

        let pairs = [LinePair(old: nil, new: lines[0]), LinePair(old: lines[1], new: lines[1])]
        #expect(SplitDiffSegment(pairs: pairs).id == SplitDiffSegment(pairs: pairs).id)
        #expect(SplitDiffSegment(pairs: pairs).id == lines[0].id)
    }

    @Test("Long segments split into bounded chunks in both the unified and the split view")
    func chunking() {
        let limit = SideBySideDiffView.maximumCodeLinesPerChunk
        let items = Array(0..<(limit * 2 + 1))
        let chunks = SideBySideDiffView.chunked(items)
        #expect(chunks.map(\.count) == [limit, limit, 1])
        #expect(chunks.flatMap { $0 } == items)
        #expect(SideBySideDiffView.chunked([Int]()).isEmpty)
    }
}

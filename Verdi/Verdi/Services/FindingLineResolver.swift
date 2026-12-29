import Foundation

/// Checks each finding's reported line against the line it quotes (`anchor`) in the file at the
/// reviewed commit, without a model. A reviewer's line number is a claim; its quote is evidence.
///
/// - The quote on the reported line: `.verified`.
/// - The quote elsewhere: the finding moves to the nearest occurrence, `.corrected`, and keeps the
///   reported line. A suggestion anchored at a separate start line moves with it.
/// - The quote absent, or too short to tell lines apart: `.unconfirmed`, so posting never places
///   the finding on a line nothing ties it to.
/// - No quote: `.noAnchor`, the line stands unchecked.
///
/// A file Verdi cannot read is left unchecked (`lineCheck == nil`): absence of evidence is not a
/// wrong line. When only the diff hunks are known, a quote found nowhere in them is also left
/// unchecked, because the line may sit in code the hunks do not show.
enum FindingLineResolver {
    /// The reviewed file's text, as far as Verdi knows it
    enum FileText: Sendable {
        /// Every line of the file at the reviewed commit, line 1 first
        case complete([String])
        /// Only the new-side lines of the diff hunks, by line number
        case hunksOnly([Int: String])
    }

    /// A quote needs at least this many letters or digits to be told apart from other lines
    static let minimumDistinctiveCharacters = 3
    /// A partial quote (a long line cut short) must be at least this long to be matched inside a line
    static let minimumPartialLength = 12

    /// Resolve every finding with a file and a line; general findings pass through untouched.
    /// `changedLines` (new-side added and context lines per file) breaks ties between equally near
    /// occurrences in favour of one GitHub can comment on.
    static func resolve(
        _ findings: [PRRecommendation],
        fileText: (String) -> FileText?,
        changedLines: [String: Set<Int>] = [:]
    ) -> [PRRecommendation] {
        findings.map { finding in
            guard let file = finding.file, let line = finding.line, finding.lineCheck == nil else { return finding }
            guard let anchor = finding.anchor else { return with(finding, check: .noAnchor) }
            guard let text = fileText(file) else { return finding }
            return resolve(finding, line: line, anchor: anchor, text: text, preferred: changedLines[file] ?? [])
        }
    }

    private static func resolve(
        _ finding: PRRecommendation, line: Int, anchor: String, text: FileText, preferred: Set<Int>
    ) -> PRRecommendation {
        let quote = normalizedQuote(anchor)
        guard !quote.isEmpty else { return with(finding, check: .noAnchor) }

        let lines: [(number: Int, text: String)]
        switch text {
        case .complete(let all):
            lines = all.enumerated().map { ($0.offset + 1, normalized($0.element)) }
        case .hunksOnly(let known):
            lines = known.sorted { $0.key < $1.key }.map { ($0.key, normalized($0.value)) }
        }

        if lines.first(where: { $0.number == line }).map({ matches($0.text, quote: quote) }) == true {
            return with(finding, check: .verified)
        }

        // A lone brace or `return` matches dozens of lines; moving to one of them would be a guess
        let distinctive = quote.unicodeScalars.filter(CharacterSet.alphanumerics.contains).count
            >= minimumDistinctiveCharacters
        // A whole-line match is stronger evidence than a quote found inside a longer line
        let exact = distinctive ? lines.filter { $0.text == quote }.map(\.number) : []
        let candidates = exact.isEmpty && distinctive ? lines.filter { matches($0.text, quote: quote) }.map(\.number) : exact
        guard let target = nearest(to: line, in: candidates, preferring: preferred) else {
            if case .hunksOnly = text, distinctive { return finding }
            return with(finding, check: .unconfirmed)
        }
        return moved(finding, from: line, to: target)
    }

    /// The closest occurrence; on a tie, one on a changed line, then the earlier one
    static func nearest(to line: Int, in candidates: [Int], preferring preferred: Set<Int>) -> Int? {
        candidates.min { lhs, rhs in
            let (dl, dr) = (abs(lhs - line), abs(rhs - line))
            if dl != dr { return dl < dr }
            let (pl, pr) = (preferred.contains(lhs), preferred.contains(rhs))
            if pl != pr { return pl }
            return lhs < rhs
        }
    }

    /// Exact match after whitespace is collapsed, or a long partial quote inside the line
    static func matches(_ line: String, quote: String) -> Bool {
        line == quote || (quote.count >= minimumPartialLength && line.contains(quote))
    }

    /// Whitespace runs collapsed, ends trimmed: indentation and alignment are not evidence
    static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The first non-empty quoted line, without a diff marker the reviewer copied along, and
    /// without an ellipsis that marks where a long line was cut short
    static func normalizedQuote(_ anchor: String) -> String {
        guard var line = anchor.split(separator: "\n").map(String.init)
            .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return "" }
        if let first = line.first, first == "+" || first == "-", line.dropFirst().first?.isWhitespace == true {
            line.removeFirst()
        }
        var quote = normalized(line)
        for ellipsis in ["...", "…"] {
            if quote.hasSuffix(ellipsis) { quote = normalized(String(quote.dropLast(ellipsis.count))) }
            if quote.hasPrefix(ellipsis) { quote = normalized(String(quote.dropFirst(ellipsis.count))) }
        }
        return quote
    }

    private static func with(_ finding: PRRecommendation, check: FindingLineCheck) -> PRRecommendation {
        var checked = finding
        checked.lineCheck = check
        return checked
    }

    /// The finding at its quoted line. The id is rebuilt from the new line, as if the reviewer had
    /// reported it there: nothing has been posted or stored under the old one yet.
    private static func moved(_ finding: PRRecommendation, from line: Int, to target: Int) -> PRRecommendation {
        let shift = target - line
        var relocated = PRRecommendation(
            file: finding.file, line: target, type: finding.type, severity: finding.severity,
            confidence: finding.confidence, title: finding.title, comment: finding.comment,
            isApproved: finding.isApproved, isApplied: finding.isApplied,
            suggestion: finding.suggestion, suggestionLineCount: finding.suggestionLineCount,
            suggestionStartLine: finding.suggestionStartLine.map { $0 + shift },
            anchor: finding.anchor, lineCheck: .corrected, reportedLine: line
        )
        relocated.sourceArea = finding.sourceArea
        return relocated
    }
}

extension FindingLineResolver {
    /// Rewrites the last `<recommendations>` block of an agent's output with checked lines. Call it
    /// only on fresh agent output, never on a saved review: it discards any check result found.
    /// Output without a readable block is returned unchanged, so a parse problem is never turned
    /// into lost findings here.
    static func resolveBlock(
        in output: String,
        scheme: SeverityScheme,
        fileText: (String) -> FileText?,
        changedLines: [String: Set<Int>] = [:]
    ) -> (output: String, summary: Summary) {
        let outcome = RecommendationParser.parseDetailed(from: output, scheme: scheme)
        guard outcome.diagnostic == nil || outcome.diagnostic == .noBlock,
              !outcome.recommendations.isEmpty,
              let end = output.range(of: "</recommendations>", options: .backwards),
              let start = output.range(of: "<recommendations>", options: .backwards,
                                       range: output.startIndex..<end.lowerBound) else {
            return (output, Summary())
        }
        // Agent output is untrusted: a check result it wrote itself, perhaps prompted by PR text,
        // would otherwise skip the check
        let unchecked = outcome.recommendations.map { finding in
            var raw = finding
            raw.lineCheck = nil
            raw.reportedLine = nil
            return raw
        }
        let resolved = resolve(unchecked, fileText: fileText, changedLines: changedLines)
        let rewritten = output.replacingCharacters(
            in: start.lowerBound..<end.upperBound, with: RecommendationParser.serialize(resolved)
        )
        return (rewritten, Summary(resolved))
    }

    /// Counts for the review log
    struct Summary: Equatable, Sendable {
        var verified = 0
        var corrected = 0
        var unconfirmed = 0
        var noAnchor = 0
        var unchecked = 0

        init() {}

        init(_ findings: [PRRecommendation]) {
            for finding in findings where finding.file != nil && finding.line != nil {
                switch finding.lineCheck {
                case .verified: verified += 1
                case .corrected: corrected += 1
                case .unconfirmed: unconfirmed += 1
                case .noAnchor: noAnchor += 1
                case nil: unchecked += 1
                }
            }
        }

        var isEmpty: Bool { verified + corrected + unconfirmed + noAnchor + unchecked == 0 }

        var logLine: String {
            "Finding lines: \(verified) verified, \(corrected) corrected, \(unconfirmed) unconfirmed, "
                + "\(noAnchor) without a quote, \(unchecked) not checked"
        }
    }
}

extension FindingLineResolver {
    /// What a review's prepared context knows about each file at the reviewed commit, best first:
    /// the copy pasted into the prompt, the checked-out worktree, the staged copies, then the hunks.
    /// Paths come from model output, so a file outside those folders is never read.
    static func fileTextSource(for context: ReviewCodeContext?) -> (String) -> FileText? {
        guard let context else { return { _ in nil } }
        return fileTextSource(
            snapshots: context.inlinedFiles,
            roots: [context.checkoutPath, context.filesDirectory].compactMap { $0 },
            diff: context.diff
        )
    }

    /// The same lookup from its parts; a resumed review has only its checkout
    static func fileTextSource(
        snapshots inlined: [ReviewFileSnapshot] = [], roots: [URL], diff: String? = nil
    ) -> (String) -> FileText? {
        let snapshots = Dictionary(inlined.map { ($0.path, $0.contents) }, uniquingKeysWith: { first, _ in first })
        let hunks = diff.map(hunkLines(from:)) ?? [:]
        let roots = roots.map(\.standardizedFileURL)
        return { path in
            if let contents = snapshots[path] { return .complete(lines(of: contents)) }
            for root in roots {
                let url = root.appending(path: path).standardizedFileURL
                guard url.path.hasPrefix(root.path + "/"),
                      let contents = try? String(contentsOf: url, encoding: .utf8) else { continue }
                return .complete(lines(of: contents))
            }
            return hunks[path].map(FileText.hunksOnly)
        }
    }

    /// New-side added and context lines per file, for tie-breaks between equally near occurrences
    static func changedLines(from diff: String?) -> [String: Set<Int>] {
        guard let diff else { return [:] }
        return hunkLines(from: diff).mapValues { Set($0.keys) }
    }

    private static func hunkLines(from diff: String) -> [String: [Int: String]] {
        var result: [String: [Int: String]] = [:]
        for file in DiffParser.parse(diff) {
            var known: [Int: String] = [:]
            for hunk in file.hunks {
                for line in hunk.lines where line.type == .addition || line.type == .context {
                    if let number = line.newLineNumber { known[number] = line.content }
                }
            }
            result[file.displayPath, default: [:]].merge(known) { first, _ in first }
        }
        return result
    }

    private static func lines(of contents: String) -> [String] {
        contents.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }
}

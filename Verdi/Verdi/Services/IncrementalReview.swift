import Foundation

// MARK: - Context

/// What a re-review knows about the previous one: the delta since the reviewed commit,
/// the findings made then, and what the agents learned
struct IncrementalReviewContext: Equatable, Sendable {
    let previousSha: String
    let headSha: String
    /// Unified diff of the commits since `previousSha`
    let deltaDiff: String
    /// Files touched by those commits
    let deltaFiles: [String]
    let commitCount: Int?
    /// Findings from the previous review, ids preserved so posted state survives
    let priorFindings: [PRRecommendation]
    /// Ids already posted to GitHub
    let postedIds: Set<String>
    /// The previous context pack's combined agent summary
    let previousSummary: String

    var shortPrevious: String { String(previousSha.prefix(7)) }
    var shortHead: String { String(headSha.prefix(7)) }

    /// Old-side line ranges the delta rewrote, per file
    var touchedRanges: [String: [ClosedRange<Int>]] { DeltaDiff.oldLineRanges(in: deltaDiff) }

    /// Whether the new commits rewrote the lines a finding points at (static hint, not a verdict)
    func deltaTouches(_ finding: PRRecommendation) -> Bool {
        guard let file = finding.file, let ranges = touchedRanges[file] else { return false }
        guard let line = finding.line else { return true }   // file-level finding on a touched file
        return ranges.contains { $0.contains(line) }
    }
}

// MARK: - Delta

/// Computes the diff between the reviewed commit and the current head
enum DeltaDiff {
    enum ReadOnlyComparison: Equatable, Sendable {
        case changes(diff: String, commitCount: Int)
        case noChanges
        case unrelatedHistory
        case unavailable
    }

    /// Exact range used for a post-review comparison after GitHub confirms the saved SHA is still
    /// the merge base of the current PR head.
    static func sinceReviewRange(previousSha: String, headSha: String) -> String? {
        guard !previousSha.isEmpty, !headSha.isEmpty, previousSha != headSha else { return nil }
        return "\(previousSha)...\(headSha)"
    }

    /// Paths from `+++ b/` lines of file headers. Only lines between `diff --git` and the first
    /// hunk count: an added line `++ b/x` reads `+++ b/x` in the diff, and the PR author writes it.
    static func changedFiles(in diff: String) -> [String] {
        var inHeader = false
        return diff.split(separator: "\n").compactMap { line in
            if line.hasPrefix("diff --git ") { inHeader = true; return nil }
            if line.hasPrefix("@@") { inHeader = false; return nil }
            guard inHeader, line.hasPrefix("+++ "), let path = headerPath(line.dropFirst(4)),
                  path.hasPrefix("b/") else { return nil }
            let relative = String(path.dropFirst(2))
            guard !relative.hasPrefix("/"), !relative.split(separator: "/").contains("..") else { return nil }
            return relative
        }
    }

    private static let quotedPathEscapes: [UInt8: UInt8] = [
        UInt8(ascii: "a"): 0x07, UInt8(ascii: "b"): 0x08, UInt8(ascii: "t"): 0x09, UInt8(ascii: "n"): 0x0A,
        UInt8(ascii: "v"): 0x0B, UInt8(ascii: "f"): 0x0C, UInt8(ascii: "r"): 0x0D
    ]

    /// The path of a `---`/`+++` header, prefix included. Git ends a name that contains a space
    /// with a tab, and C-quotes names with non-ASCII or control characters (`"b/caf\303\251"`).
    static func headerPath(_ field: Substring) -> String? {
        guard field.first == "\"" else {
            let path = field.prefix { $0 != "\t" }
            return path.isEmpty ? nil : String(path)
        }
        let input = Array(field.utf8)
        var bytes: [UInt8] = []
        var index = 1
        while index < input.count {
            let byte = input[index]
            if byte == UInt8(ascii: "\"") {
                // A name git quoted may still be invalid UTF-8; keep it readable rather than drop it.
                // swiftlint:disable:next optional_data_string_conversion
                return String(decoding: bytes, as: UTF8.self)
            }
            guard byte == UInt8(ascii: "\\"), index + 1 < input.count else {
                bytes.append(byte)
                index += 1
                continue
            }
            let octalDigits = UInt8(ascii: "0")...UInt8(ascii: "7")
            if index + 3 < input.count, input[(index + 1)...(index + 3)].allSatisfy(octalDigits.contains) {
                let value = input[(index + 1)...(index + 3)].reduce(0) { $0 * 8 + Int($1 - UInt8(ascii: "0")) }
                bytes.append(UInt8(truncatingIfNeeded: value))
                index += 4
                continue
            }
            let escaped = input[index + 1]
            bytes.append(quotedPathEscapes[escaped] ?? escaped)
            index += 2
        }
        return nil
    }

    /// Old-side line ranges each hunk replaces, keyed by the file's pre-change path.
    /// A pure insertion (`-12,0`) is recorded as the single line it sits after.
    static func oldLineRanges(in diff: String) -> [String: [ClosedRange<Int>]] {
        var result: [String: [ClosedRange<Int>]] = [:]
        for section in sections(in: diff) {
            guard let file = section.oldPath else { continue }
            for hunk in section.hunks {
                let end = hunk.oldCount == 0 ? hunk.oldStart : hunk.oldStart + hunk.oldCount - 1
                result[file, default: []].append(max(hunk.oldStart, 1)...max(end, hunk.oldStart, 1))
            }
        }
        return result
    }

    struct Hunk: Equatable, Sendable {
        let oldStart: Int, oldCount: Int, newStart: Int, newCount: Int
        /// The first character of each body line: " ", "-" or "+"
        var markers: [Character] = []

        /// "@@ -start,count +start,count @@"; a missing count means 1
        init?(header: Substring) {
            let fields = header.split(separator: " ")
            func range(_ sign: Character) -> (start: Int, count: Int)? {
                guard let field = fields.first(where: { $0.first == sign }) else { return nil }
                let parts = field.dropFirst().split(separator: ",")
                guard let start = parts.first.flatMap({ Int($0) }) else { return nil }
                return (start, parts.count > 1 ? Int(parts[1]) ?? 1 : 1)
            }
            guard let old = range("-"), let new = range("+") else { return nil }
            oldStart = old.start
            oldCount = old.count
            newStart = new.start
            newCount = new.count
        }

        // With a zero count git names the line before the hunk
        var firstOld: Int { oldCount == 0 ? oldStart + 1 : oldStart }
        var oldEnd: Int { oldCount == 0 ? oldStart + 1 : oldStart + oldCount }
        var newEnd: Int { newCount == 0 ? newStart + 1 : newStart + newCount }

        /// The new-side line of an old line inside this hunk; nil when the hunk removed it
        func newLine(forOld line: Int) -> Int? {
            var old = oldStart, new = newStart
            for marker in markers {
                switch marker {
                case " ":
                    if old == line { return new }
                    old += 1
                    new += 1
                case "-":
                    if old == line { return nil }
                    old += 1
                default:
                    new += 1
                }
            }
            return nil
        }
    }

    /// One file of a unified diff; a nil path is `/dev/null` (added or deleted file)
    struct FileSection: Equatable, Sendable {
        var oldPath: String?
        var newPath: String?
        var hunks: [Hunk] = []
    }

    /// Splits a unified diff into files and hunks. Hunk bodies are consumed by their line counts,
    /// so a removed line that reads `--- x` or an added `+++ x` is not mistaken for a file header.
    static func sections(in diff: String) -> [FileSection] {
        var result: [FileSection] = []
        var remaining = (old: 0, new: 0)
        var sawNewHeader = false
        for line in diff.split(separator: "\n", omittingEmptySubsequences: false) {
            if remaining.old > 0 || remaining.new > 0, !line.hasPrefix("@@"), !line.hasPrefix("diff --git ") {
                if let marker = consumeHunkLine(line, remaining: &remaining) {
                    result[result.count - 1].hunks[result[result.count - 1].hunks.count - 1].markers.append(marker)
                }
                continue
            }
            remaining = (0, 0)
            if line.hasPrefix("@@"), !result.isEmpty, let hunk = Hunk(header: line) {
                result[result.count - 1].hunks.append(hunk)
                remaining = (hunk.oldCount, hunk.newCount)
            } else {
                applyFileHeader(line, to: &result, sawNewHeader: &sawNewHeader)
            }
        }
        return result
    }

    private static func consumeHunkLine(_ line: Substring, remaining: inout (old: Int, new: Int)) -> Character? {
        let marker = line.first ?? " "   // some tools strip the space of an empty context line
        switch marker {
        case "-": remaining.old -= 1
        case "+": remaining.new -= 1
        case " ": remaining = (remaining.old - 1, remaining.new - 1)
        default: return nil              // "\ No newline at end of file"
        }
        return marker
    }

    private static func applyFileHeader(
        _ line: Substring, to result: inout [FileSection], sawNewHeader: inout Bool
    ) {
        func strip(_ path: String?, _ prefix: String) -> String? {
            guard let path, path != "/dev/null" else { return nil }
            return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
        }
        if line.hasPrefix("diff --git ") {
            result.append(FileSection())
            sawNewHeader = false
        } else if line.hasPrefix("--- ") {
            if result.isEmpty || sawNewHeader || !result[result.count - 1].hunks.isEmpty {
                result.append(FileSection())
                sawNewHeader = false
            }
            result[result.count - 1].oldPath = strip(headerPath(line.dropFirst(4)), "a/")
        } else if result.isEmpty {
            return
        } else if line.hasPrefix("+++ ") {
            result[result.count - 1].newPath = strip(headerPath(line.dropFirst(4)), "b/")
            sawNewHeader = true
        } else if line.hasPrefix("rename from ") {
            // A pure rename has no ---/+++ lines
            result[result.count - 1].oldPath = String(line.dropFirst("rename from ".count))
        } else if line.hasPrefix("rename to ") {
            result[result.count - 1].newPath = String(line.dropFirst("rename to ".count))
        }
    }

    /// Where a line of the reviewed commit sits after the delta: same file (or its new name) and
    /// shifted line. Nil when the delta removed or rewrote that line, or deleted the file.
    static func mapLine(
        _ line: Int, inFile file: String, sections: [FileSection]
    ) -> (file: String, line: Int)? {
        guard let section = sections.first(where: { $0.oldPath == file }) else {
            // Untouched by the delta, unless the file is new there (then the old line is gone)
            return sections.contains { $0.oldPath == nil && $0.newPath == file } ? nil : (file, line)
        }
        guard let newPath = section.newPath else { return nil }
        var offset = 0
        for hunk in section.hunks {
            if line < hunk.firstOld { return (newPath, line + offset) }
            if line < hunk.oldEnd { return hunk.newLine(forOld: line).map { (newPath, $0) } }
            offset = hunk.newEnd - hunk.oldEnd
        }
        return (newPath, line + offset)
    }

    /// Added and removed line counts, ignoring the file headers
    static func size(of diff: String) -> PRSize {
        var additions = 0, deletions = 0
        for line in diff.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("+") && !line.hasPrefix("+++") { additions += 1 }
            else if line.hasPrefix("-") && !line.hasPrefix("---") { deletions += 1 }
        }
        return PRSize(additions: additions, deletions: deletions)
    }

    /// Delta inside a worktree already at the new head. Nil when the previous commit is not an
    /// ancestor (rebase or force-push) or is unknown to the repository; callers fall back to a full review.
    ///
    /// When the base branch was merged into the PR after the reviewed commit ("Update branch"),
    /// `previousSha..HEAD` also carries the base-branch commits. The merge base with the base
    /// branch then is no longer an ancestor of `previousSha`, and the delta keeps only the files
    /// the PR itself changes. A file changed by both sides keeps its whole delta.
    static func fromWorktree(
        _ path: URL, previousSha: String, mergeBaseSha: String? = nil
    ) async -> (diff: String, commitCount: Int)? {
        func git(_ arguments: [String]) async -> String? { try? await ReviewWorktreePool.gitAsync(arguments, in: path) }
        guard await git(["merge-base", "--is-ancestor", previousSha, "HEAD"]) != nil else { return nil }
        guard var diff = await git(["diff", "\(previousSha)..HEAD"]) else { return nil }
        var countArguments = ["rev-list", "--count", "HEAD", "^\(previousSha)"]
        if let mergeBaseSha, !mergeBaseSha.isEmpty,
           await git(["merge-base", "--is-ancestor", mergeBaseSha, previousSha]) == nil {
            guard let prFiles = await git(["diff", "--name-only", "\(mergeBaseSha)..HEAD"]) else { return nil }
            diff = restrict(diff, toFiles: Set(prFiles.split(separator: "\n").map(String.init)))
            countArguments.append("^\(mergeBaseSha)")
        }
        let count = await git(countArguments).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        return (diff, count)
    }

    /// The per-file sections of a unified diff whose old or new path is in `files`
    static func restrict(_ diff: String, toFiles files: Set<String>) -> String {
        let kept = sections(of: diff).filter { !sectionPaths($0).isDisjoint(with: files) }
        return kept.isEmpty ? "" : kept.flatMap { $0 }.joined(separator: "\n") + "\n"
    }

    /// Whether two diffs of one PR make the same change: the same files with the same added and
    /// removed lines. Context lines, hunk positions and blob ids of the old side come from the
    /// base branch and do not count. False for an empty diff, so a failed read never looks equal.
    static func sameOwnChange(_ first: String, _ second: String) -> Bool {
        let one = ownChange(in: first)
        return !one.isEmpty && one == ownChange(in: second)
    }

    private static func ownChange(in diff: String) -> [String: [Substring]] {
        var result: [String: [Substring]] = [:]
        for section in sections(of: diff) {
            let paths = sectionPaths(section)
            guard !paths.isEmpty else { continue }
            let body = section.drop { !$0.hasPrefix("@@") }
            let lines: [Substring]
            if body.isEmpty {
                // Binary, rename-only or mode-only: the header says what changed. Of the index
                // line only the new blob counts.
                lines = section.dropFirst().map { line in
                    guard line.hasPrefix("index "), let range = line.range(of: "..") else { return line }
                    return line[range.upperBound...]
                }
            } else {
                lines = body.filter { $0.hasPrefix("+") || $0.hasPrefix("-") }
            }
            result[paths.sorted().joined(separator: "\n"), default: []].append(contentsOf: lines)
        }
        return result
    }

    /// Every old and new path in a unified diff, deleted and binary files included
    static func paths(in diff: String) -> Set<String> {
        sections(of: diff).reduce(into: Set<String>()) { $0.formUnion(sectionPaths($1)) }
    }

    private static func sections(of diff: String) -> [[Substring]] {
        var lines = diff.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        var sections: [[Substring]] = []
        for line in lines {
            if line.hasPrefix("diff --git ") || sections.isEmpty {
                sections.append([line])
            } else {
                sections[sections.count - 1].append(line)
            }
        }
        return sections
    }

    private static func sectionPaths(_ section: [Substring]) -> Set<String> {
        var paths = Set<String>()
        for line in section {
            if line.hasPrefix("--- a/") { paths.insert(String(line.dropFirst("--- a/".count))) }
            if line.hasPrefix("+++ b/") { paths.insert(String(line.dropFirst("+++ b/".count))) }
        }
        // Binary and mode-only sections have no ---/+++ lines: "diff --git a/<path> b/<path>"
        if paths.isEmpty, let header = section.first, header.hasPrefix("diff --git a/") {
            let rest = header.dropFirst("diff --git a/".count)
            let path = rest.prefix(max(0, (rest.count - 3) / 2))
            if rest == path + " b/" + path { paths.insert(String(path)) }
        }
        return paths
    }

    /// Delta from GitHub's compare endpoint, for reviews without a local clone
    static func fromGitHub(repoPath: String, previousSha: String, headSha: String) async -> String? {
#if FIXTURE_RUNTIME
        // Fixture binary only (compiled out of production).
        if let fake = FixtureReviewEngine.fakeDeltaDiff(repoPath: repoPath, prNumber: previousSha) {
            return fake
        }
#endif
        guard let gh = ExecutableFinder.find("gh"),
              let range = sinceReviewRange(previousSha: previousSha, headSha: headSha) else { return nil }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = gh
                process.arguments = [
                    "api", "-H", "Accept: application/vnd.github.diff",
                    "repos/\(repoPath)/compare/\(range)"
                ]
                ExecutableFinder.configureGitHubEnvironment(for: process, repoPath: repoPath)
                process.standardInput = FileHandle.nullDevice
                let out = Pipe()
                process.standardOutput = out
                process.standardError = FileHandle.nullDevice
                do { try process.run() } catch { continuation.resume(returning: nil); return }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard process.terminationStatus == 0, let text = String(data: data, encoding: .utf8), !text.isEmpty else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: text)
            }
        }
    }

    /// GitHub's comparison of `base...head`: their merge base, the commits only `head` has
    /// (`aheadBy`) and the commits only `base` has (`behindBy`)
    struct GitHubComparison: Equatable, Sendable {
        let mergeBase: String
        let aheadBy: Int
        let behindBy: Int
    }

    static func parseComparison(_ value: String) -> GitHubComparison? {
        let fields = value.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\t")
        guard fields.count == 3, let ahead = Int(fields[1]), let behind = Int(fields[2]) else { return nil }
        return GitHubComparison(mergeBase: String(fields[0]), aheadBy: ahead, behindBy: behind)
    }

    static func comparisonFromGitHub(repoPath: String, base: String, head: String) async -> GitHubComparison? {
#if FIXTURE_RUNTIME
        // Fixture binary only (compiled out of production): no GitHub call for fixture repositories.
        if FixtureContext.shared?.isActive == true { return nil }
#endif
        guard !base.isEmpty, !head.isEmpty, let ghPath = ExecutableFinder.find("gh") else { return nil }
        let process = Process()
        process.executableURL = ghPath
        process.arguments = ["api", "repos/\(repoPath)/compare/\(base)...\(head)",
                             "--jq", "[.merge_base_commit.sha, .ahead_by, .behind_by] | @tsv"]
        ExecutableFinder.configureGitHubEnvironment(for: process, repoPath: repoPath)
        guard let output = try? await AsyncProcessRunner.shared.run(process), output.status == 0 else { return nil }
        return parseComparison(String(bytes: output.stdout, encoding: .utf8) ?? "")
    }

    /// Applies the `fromWorktree` rules to a delta read from GitHub's `previousSha...head` compare.
    /// Nil when the reviewed commit is not an ancestor of the head (rebase or force-push), so the
    /// caller runs a full review. `baseSinceReview` compares the PR's merge base with the reviewed
    /// commit: its `behindBy` counts the base-branch commits merged into the PR after the review.
    /// Those commits leave the count, and the delta keeps only the files in `prDiff`, the PR's own
    /// diff. An unknown `sinceReview` is nil too: after a force-push GitHub's three-dot compare
    /// still answers, from the merge base, so only the ancestry check tells new commits from a
    /// rebase. An unknown `baseSinceReview` keeps only the PR's files, as base merges may be in it.
    static func scopeGitHubDelta(
        _ delta: String, previousSha: String, prDiff: String?,
        sinceReview: GitHubComparison?, baseSinceReview: GitHubComparison?
    ) -> (diff: String, commitCount: Int?)? {
        guard let sinceReview else { return nil }
        guard sinceReview.mergeBase.caseInsensitiveCompare(previousSha) == .orderedSame else { return nil }
        guard let baseSinceReview else {
            return (prDiff.map { restrict(delta, toFiles: paths(in: $0)) } ?? delta, sinceReview.aheadBy)
        }
        guard baseSinceReview.behindBy > 0 else { return (delta, sinceReview.aheadBy) }
        let commitCount = max(0, sinceReview.aheadBy - baseSinceReview.behindBy)
        guard let prDiff else { return (delta, commitCount) }
        return (restrict(delta, toFiles: paths(in: prDiff)), commitCount)
    }

    /// A UI-only comparison of the saved review commit through the current PR head. Verify that
    /// the saved commit remains the GitHub merge base first, so a rebase or force-push cannot
    /// make an unrelated range look like a since-review delta. This never invokes a provider.
    static func readOnlyComparisonFromGitHub(
        repoPath: String,
        previousSha: String,
        headSha: String
    ) async -> ReadOnlyComparison {
        guard !previousSha.isEmpty, !headSha.isEmpty else { return .unavailable }
        guard previousSha != headSha else { return .noChanges }
        guard let gh = ExecutableFinder.find("gh") else { return .unavailable }

        guard let range = sinceReviewRange(previousSha: previousSha, headSha: headSha) else { return .noChanges }
        let reviewHistoryPath = "repos/\(repoPath)/compare/\(range)"
        let reviewHistory: (mergeBase: String, commitCount: Int)? = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: runCompareMetadata(gh: gh, repoPath: repoPath, comparisonPath: reviewHistoryPath))
            }
        }
        guard let reviewHistory else { return .unavailable }
        guard reviewHistory.mergeBase.caseInsensitiveCompare(previousSha) == .orderedSame else { return .unrelatedHistory }
        guard reviewHistory.commitCount > 0 else { return .noChanges }

        guard let diff = await fromGitHub(
            repoPath: repoPath,
            previousSha: previousSha,
            headSha: headSha
        ) else {
            return .unavailable
        }
        return .changes(diff: diff, commitCount: reviewHistory.commitCount)
    }

    /// GitHub's merge base of the base branch and the PR head; nil when the compare call fails
    static func mergeBaseFromGitHub(repoPath: String, baseBranch: String, headSha: String) async -> String? {
        guard !baseBranch.isEmpty, !headSha.isEmpty, let ghPath = ExecutableFinder.find("gh") else { return nil }
        let process = Process()
        process.executableURL = ghPath
        process.arguments = ["api", "repos/\(repoPath)/compare/\(baseBranch)...\(headSha)",
                             "--jq", "[.merge_base_commit.sha, .ahead_by] | @tsv"]
        ExecutableFinder.configureGitHubEnvironment(for: process, repoPath: repoPath)
        guard let output = try? await AsyncProcessRunner.shared.run(process), output.status == 0 else { return nil }
        let mergeBase = parseCompareMetadata(String(bytes: output.stdout, encoding: .utf8) ?? "")?.mergeBase
        return mergeBase?.isEmpty == false ? mergeBase : nil
    }

    static func parseCompareMetadata(_ value: String) -> (mergeBase: String, commitCount: Int)? {
        let fields = value.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\t")
        guard fields.count == 2, let count = Int(fields[1]) else { return nil }
        return (String(fields[0]), count)
    }

    static func compareMetadata(_ value: String, confirmsAncestor expectedSha: String) -> Bool {
        guard let metadata = parseCompareMetadata(value) else { return false }
        return metadata.mergeBase.caseInsensitiveCompare(expectedSha) == .orderedSame
    }

    private static func runCompareMetadata(gh: URL, repoPath: String, comparisonPath: String) -> (mergeBase: String, commitCount: Int)? {
        let process = Process()
        process.executableURL = gh
        process.arguments = ["api", comparisonPath, "--jq", "[.merge_base_commit.sha, .ahead_by] | @tsv"]
        ExecutableFinder.configureGitHubEnvironment(for: process, repoPath: repoPath)
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0,
                  let text = String(data: data, encoding: .utf8) else { return nil }
            return parseCompareMetadata(text)
        } catch {
            return nil
        }
    }
}

// MARK: - Finding Status

enum FindingStatus: String, Codable, Equatable, Sendable {
    /// The new commits fix it
    case addressed
    /// Still applies as written
    case open
    /// The code or the concern is gone
    case obsolete
}

struct FindingStatusEntry: Codable, Hashable, Sendable {
    let id: String
    let status: FindingStatus
    var note: String?
}

/// The `<finding_status>` block an incremental review returns for the previous findings, and the
/// `<thread_status>` block any review returns for the PR's unresolved inline threads
enum FindingStatusParser {
    static let openTag = "<finding_status>"
    static let closeTag = "</finding_status>"
    static let threadOpenTag = "<thread_status>"
    static let threadCloseTag = "</thread_status>"

    /// Entries from every block, combined per id; nil when no block could be read.
    /// A parallel re-review writes one block per agent: a finding stays open when any agent says
    /// so, otherwise the first verdict wins. Items are read one by one, so a bad entry costs only itself.
    static func parse(from content: String, openTag: String = openTag, closeTag: String = closeTag)
        -> [FindingStatusEntry]? {
        var combined: [FindingStatusEntry] = []
        var indexById: [String: Int] = [:]
        var readAny = false
        for range in blockRanges(in: content, openTag: openTag, closeTag: closeTag) {
            guard let entries = parseBlock(String(content[range])) else { continue }
            readAny = true
            for entry in entries {
                let key = entry.id.lowercased()
                if let index = indexById[key] {
                    if entry.status == .open && combined[index].status != .open { combined[index] = entry }
                } else {
                    indexById[key] = combined.count
                    combined.append(entry)
                }
            }
        }
        return readAny ? combined : nil
    }

    /// Status words agents use instead of the three asked for
    static func status(forWord word: String) -> FindingStatus? {
        let normalized = word.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            .replacing("_", with: " ").replacing("-", with: " ")
        switch normalized {
        case "addressed", "fixed", "resolved", "done": return .addressed
        case "open", "still open", "unresolved", "not addressed", "not fixed", "unchanged", "remains": return .open
        case "obsolete", "removed", "gone", "outdated", "no longer applies", "not applicable": return .obsolete
        default: return nil
        }
    }

    private static func parseBlock(_ body: String) -> [FindingStatusEntry]? {
        // Tolerate a ``` or ```json fence around the array
        guard let first = body.firstIndex(of: "["), let last = body.lastIndex(of: "]"), first < last,
              let data = String(body[first...last]).data(using: .utf8) else { return nil }
        struct Loose: Decodable { let id: String; let status: String; let note: String? }
        struct Lossy: Decodable {
            let value: Loose?
            init(from decoder: Decoder) throws { value = try? Loose(from: decoder) }
        }
        guard let items = try? JSONDecoder().decode([Lossy].self, from: data) else { return nil }
        return items.compactMap(\.value).compactMap { entry in
            guard let status = status(forWord: entry.status) else { return nil }
            let id = entry.id.trimmingCharacters(in: .whitespaces)
            return FindingStatusEntry(id: id, status: status, note: entry.note)
        }
    }

    /// Each complete block, from the open tag nearest its close tag, so a tag named in prose
    /// before the real block does not swallow the text between them
    private static func blockRanges(in content: String, openTag: String, closeTag: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var searchStart = content.startIndex
        while let close = content.range(of: closeTag, range: searchStart..<content.endIndex) {
            if let open = content.range(of: openTag, options: .backwards, range: searchStart..<close.lowerBound) {
                ranges.append(open.upperBound..<close.lowerBound)
            }
            searchStart = close.upperBound
        }
        return ranges
    }

    /// Content without the blocks, trimmed
    static func strip(from content: String, openTag: String = openTag, closeTag: String = closeTag) -> String {
        var cleaned = ""
        var cursor = content.startIndex
        for range in blockRanges(in: content, openTag: openTag, closeTag: closeTag) {
            cleaned += content[cursor..<content.index(range.lowerBound, offsetBy: -openTag.count)]
            cursor = content.index(range.upperBound, offsetBy: closeTag.count)
        }
        cleaned += content[cursor...]
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Composer

/// The saved markdown of an incremental review and what to carry forward
struct ComposedIncrementalReview: Equatable, Sendable {
    let markdown: String
    /// Findings kept (still open) plus new ones
    let recommendations: [PRRecommendation]
    /// Posted ids that still refer to a kept finding
    let keptPostedIds: [String]
    /// Ids of previous findings kept as still open
    let carriedIds: [String]
    let addressed: Int
    let stillOpen: Int
    let obsolete: Int
    let newFindings: Int
    /// Previous findings the new commits closed (addressed or obsolete), with the agent's note
    let resolved: [ResolvedFinding]
    /// Previous findings the agents gave no readable verdict for; kept as still open
    var statusUnavailable = 0
    /// Carried findings whose lines the new commits rewrote
    var touchedCarriedIds: [String] = []
}

enum IncrementalReviewComposer {
    /// Merge the agent's output with the previous findings: prior findings are listed with their
    /// status, only still-open ones stay in the recommendations block, new findings are appended.
    /// Prior findings without a status are kept as still open and counted in a visible notice.
    /// Carried findings move to their line at the new head, keeping their id so posted state survives.
    static func compose(
        runOutput: String, context: IncrementalReviewContext, statuses: [FindingStatusEntry]?,
        scheme: SeverityScheme = .standard
    ) -> ComposedIncrementalReview {
        let sections = DeltaDiff.sections(in: context.deltaDiff)
        let prior = context.priorFindings.map {
            (original: $0, current: relocate($0, sections: sections, since: context.shortPrevious))
        }
        let reported = separateRepeats(RecommendationParser.parse(from: runOutput, scheme: scheme), prior: prior)
        let verdicts = Verdicts(prior: prior, statuses: statuses, reReported: reported.reReported)
        let newFindings = reported.new

        // A block that did not decode stays as raw text rather than being stripped with its findings
        let readable = ReviewMerger.keepingUnreadableFindings(in: runOutput, heading: "New", scheme: scheme)
        let prose = ContextSummaryParser.strip(
            from: FindingStatusParser.strip(from: RecommendationParser.stripRecommendationsBlock(from: readable))
        )
        var markdown = summary(context: context, verdicts: verdicts, newFindings: newFindings.count)
        markdown += previousFindingsSection(context: context, verdicts: verdicts)
        markdown += "## New changes\n\n" + prose

        var recommendations = verdicts.open.map(\.current) + newFindings
        recommendations.sort { $0.severity.sortOrder < $1.severity.sortOrder }
        if !recommendations.isEmpty {
            markdown += "\n\n" + RecommendationParser.serialize(recommendations)
        }

        let keptIds = Set(recommendations.map { $0.id.uuidString })
        let keptPosted = context.postedIds.filter { keptIds.contains($0) }.sorted()

        return ComposedIncrementalReview(
            markdown: markdown.trimmingCharacters(in: .whitespacesAndNewlines),
            recommendations: recommendations,
            keptPostedIds: keptPosted,
            carriedIds: verdicts.open.map { $0.current.id.uuidString },
            addressed: verdicts.addressed.count,
            stillOpen: verdicts.open.count,
            obsolete: verdicts.obsolete.count,
            newFindings: newFindings.count,
            resolved: verdicts.addressed.map { ResolvedFinding($0.0, status: .addressed, note: $0.1) }
                + verdicts.obsolete.map { ResolvedFinding($0.0, status: .obsolete, note: $0.1) },
            statusUnavailable: verdicts.missingStatus.count,
            touchedCarriedIds: verdicts.open.filter { context.deltaTouches($0.original) }
                .map { $0.current.id.uuidString }
        )
    }

    /// The previous findings sorted by verdict
    private struct Verdicts {
        var addressed: [(PRRecommendation, String?)] = []
        var open: [(original: PRRecommendation, current: PRRecommendation)] = []
        var obsolete: [(PRRecommendation, String?)] = []
        /// Kept open only because no agent gave a readable verdict
        var missingStatus = Set<UUID>()

        init(prior: [(original: PRRecommendation, current: PRRecommendation)],
             statuses: [FindingStatusEntry]?, reReported: Set<UUID>) {
            let statusById = Dictionary(
                (statuses ?? []).map { ($0.id.lowercased(), $0) }, uniquingKeysWith: { first, _ in first }
            )
            for (finding, current) in prior {
                let entry = statusById[finding.id.uuidString.lowercased()]
                let repeated = reReported.contains(finding.id)
                let status: FindingStatus = repeated ? .open : entry?.status ?? .open
                switch status {
                case .addressed: addressed.append((finding, entry?.note))
                case .open: open.append((finding, current))
                case .obsolete: obsolete.append((finding, entry?.note))
                }
                if entry == nil && !repeated { missingStatus.insert(finding.id) }
            }
        }
    }

    /// A previous finding reported again, verbatim or reworded, is still open whatever its verdict;
    /// only findings that match none of them are new
    private static func separateRepeats(
        _ reported: [PRRecommendation], prior: [(original: PRRecommendation, current: PRRecommendation)]
    ) -> (new: [PRRecommendation], reReported: Set<UUID>) {
        var reReported = Set<UUID>()
        var new: [PRRecommendation] = []
        for finding in reported {
            if let match = prior.first(where: {
                $0.original.id == finding.id || $0.current.id == finding.id
                    || RecommendationDeduplicator.isFuzzyMatch($0.current, finding)
            }) {
                reReported.insert(match.original.id)
            } else {
                new.append(finding)
            }
        }
        return (new, reReported)
    }

    private static func summary(context: IncrementalReviewContext, verdicts: Verdicts, newFindings: Int) -> String {
        let files = context.deltaFiles.count
        var markdown = "> **Incremental review** of commits `\(context.shortPrevious)…\(context.shortHead)`"
        if let count = context.commitCount, count > 0 { markdown += " (\(count) commit\(count == 1 ? "" : "s"))" }
        markdown += ": \(files) file\(files == 1 ? "" : "s") changed since the previous review. "
        markdown += "Previous findings: \(verdicts.addressed.count) addressed · \(verdicts.open.count) still open · "
            + "\(verdicts.obsolete.count) obsolete. New findings: \(newFindings).\n\n"
        let unavailable = verdicts.missingStatus.count
        if unavailable > 0 {
            let plural = unavailable != 1
            markdown += "> ⚠️ Status unavailable for \(unavailable) previous finding\(plural ? "s" : ""): "
                + "the agents gave no readable verdict, so \(plural ? "they are" : "it is") kept as still open.\n\n"
        }
        return markdown
    }

    private static func previousFindingsSection(context: IncrementalReviewContext, verdicts: Verdicts) -> String {
        guard !context.priorFindings.isEmpty else { return "" }
        var markdown = "## Previous findings\n\n"
        for (finding, note) in verdicts.addressed { markdown += line("Addressed", finding, note) }
        for item in verdicts.open {
            var notes: [String] = []
            if verdicts.missingStatus.contains(item.original.id) { notes.append("status unavailable") }
            if context.deltaTouches(item.original) { notes.append("the new commits touch these lines; verify") }
            markdown += line("Still open", item.current, notes.isEmpty ? nil : notes.joined(separator: "; "))
        }
        for (finding, note) in verdicts.obsolete { markdown += line("Obsolete", finding, note) }
        return markdown + "\n"
    }

    /// A previous finding placed at the new head: line (and suggestion) shifted through the delta,
    /// file renamed with it. When the delta rewrote the line itself the finding keeps its file but
    /// loses the line, so posting puts it in the review body instead of on unrelated code.
    static func relocate(
        _ finding: PRRecommendation, sections: [DeltaDiff.FileSection], since shortSha: String
    ) -> PRRecommendation {
        guard let file = finding.file else { return finding }
        func rebuilt(
            file: String, line: Int?, comment: String, keepSuggestion: Bool, suggestionStart: Int?
        ) -> PRRecommendation {
            PRRecommendation(
                id: finding.id, file: file, line: line, type: finding.type, severity: finding.severity,
                confidence: finding.confidence, title: finding.title, comment: comment,
                isApproved: finding.isApproved, isApplied: finding.isApplied,
                suggestion: keepSuggestion ? finding.suggestion : nil,
                suggestionLineCount: keepSuggestion ? finding.suggestionLineCount : nil,
                suggestionStartLine: keepSuggestion ? suggestionStart : nil,
                // The delta maps lines exactly, so a checked line stays checked where it moved.
                // The reported line belonged to the old commit and is not carried.
                anchor: finding.anchor,
                lineCheck: line == nil ? nil : finding.lineCheck,
                reportedLine: line == finding.line ? finding.reportedLine : nil
            )
        }
        guard let line = finding.line else {
            guard let section = sections.first(where: { $0.oldPath == file }), let newPath = section.newPath,
                  newPath != file else { return finding }
            return rebuilt(file: newPath, line: nil, comment: finding.comment,
                           keepSuggestion: true, suggestionStart: nil)
        }
        guard let mapped = DeltaDiff.mapLine(line, inFile: file, sections: sections) else {
            let note = "_Reported at line \(line) of commit \(shortSha); the commits since then changed that code, "
                + "so this finding is no longer pinned to a line._"
            return rebuilt(file: sections.first { $0.oldPath == file }?.newPath ?? file, line: nil,
                           comment: finding.comment + "\n\n" + note, keepSuggestion: false, suggestionStart: nil)
        }
        if mapped.file == file && mapped.line == line { return finding }
        // The suggestion replaces a run of lines; it survives only if that run moved as one block
        var suggestionStart: Int?
        var keepSuggestion = finding.suggestion == nil
        if finding.suggestion != nil {
            let start = finding.suggestionStartLine ?? line
            let count = max(finding.suggestionLineCount ?? 1, 1)
            let moved = (start..<(start + count)).map { DeltaDiff.mapLine($0, inFile: file, sections: sections) }
            if let first = moved.first.flatMap({ $0 }),
               moved.enumerated().allSatisfy({
                   $0.element?.file == first.file && $0.element?.line == first.line + $0.offset
               }) {
                keepSuggestion = true
                suggestionStart = finding.suggestionStartLine == nil ? nil : first.line
            }
        }
        return rebuilt(file: mapped.file, line: mapped.line, comment: finding.comment,
                       keepSuggestion: keepSuggestion, suggestionStart: suggestionStart)
    }

    /// Recovers the closed findings from the "Previous findings" section of a review saved before
    /// they were stored structurally. Reads only the lines `line(_:_:_:)` writes.
    static func parseResolved(markdown: String) -> [ResolvedFinding] {
        guard let start = markdown.range(of: "## Previous findings") else { return [] }
        let section = markdown[start.upperBound...]
        let body = section.range(of: "\n## ").map { section[..<$0.lowerBound] } ?? section
        // - **Addressed** — Title (`path:12`) — note
        // The location anchors the split, so a title or note may contain " — " itself. Without a
        // location the first " — " after the title is taken as the start of the note.
        let located = /^- \*\*(Addressed|Obsolete)\*\* — (.+?) \(`([^`:]+)(?::(\d+))?`\)(?: — (.+))?$/
        let bare = /^- \*\*(Addressed|Obsolete)\*\* — (.+?)(?: — (.+))?$/
        return body.split(separator: "\n").compactMap { line -> ResolvedFinding? in
            if let match = line.wholeMatch(of: located) {
                return ResolvedFinding(
                    id: "recovered-\(line)", title: String(match.2), file: String(match.3), line: match.4.flatMap { Int($0) },
                    severity: nil, type: nil, status: match.1 == "Addressed" ? .addressed : .obsolete, note: match.5.map(String.init)
                )
            }
            guard let match = line.wholeMatch(of: bare) else { return nil }
            return ResolvedFinding(
                id: "recovered-\(line)", title: String(match.2), file: nil, line: nil,
                severity: nil, type: nil, status: match.1 == "Addressed" ? .addressed : .obsolete, note: match.3.map(String.init)
            )
        }
    }

    private static func line(_ status: String, _ finding: PRRecommendation, _ note: String?) -> String {
        var location = ""
        if let file = finding.file {
            location = " (`\(file)" + (finding.line.map { ":\($0)" } ?? "") + "`)"
        }
        var text = "- **\(status)** — \(finding.title)\(location)"
        if let note, !note.isEmpty { text += " — \(note)" }
        return text + "\n"
    }
}

// MARK: - Seed

/// What the entry point knows before the delta is computed
struct IncrementalSeed: Sendable {
    let previousSha: String
    let priorFindings: [PRRecommendation]
    let postedIds: Set<String>
    let previousSummary: String
    /// The previous review's finding verdicts, by finding
    var previousVerdicts: [UUID: FindingInvestigation] = [:]
}

/// What a re-review does with the verdicts the previous review reached for its carried findings
enum CarriedVerdicts {
    /// A carried finding whose lines the new commits left alone keeps its earlier verdict, marked
    /// with the commit it was reached at and without its cost, which the earlier review already
    /// counted. One whose lines they rewrote, or one never verified, is to be checked again.
    static func plan(
        carried: [PRRecommendation], touchedIds: Set<String>,
        previous: [UUID: FindingInvestigation], previousSha: String
    ) -> (copied: [FindingInvestigation], recheck: [PRRecommendation]) {
        var copied: [FindingInvestigation] = []
        var recheck: [PRRecommendation] = []
        for finding in carried {
            if !touchedIds.contains(finding.id.uuidString), var verdict = previous[finding.id] {
                verdict.verifiedAtSha = verdict.verifiedAtSha ?? previousSha
                verdict.usage = nil
                copied.append(verdict)
            } else {
                recheck.append(finding)
            }
        }
        return (copied, recheck)
    }
}

// MARK: - Outcomes

/// Posting and follow-up counts have separate populations: current recommendations,
/// all previous findings, and the subset of previous findings actually posted to GitHub.
struct ReviewFindingSummary {
    var currentTotal: Int
    var currentPosted: Int
    var outcomes: FindingOutcomes?
    var previousPostedIds: Set<String>?

    var currentUnposted: Int { max(0, currentTotal - currentPosted) }
    var currentSummary: String {
        "Current recommendations: \(currentPosted) of \(currentTotal) posted · \(currentUnposted) not posted"
    }
    var allPreviousSummary: String? {
        outcomes.map { "All previous findings: \($0.addressed) of \($0.previousTotal) addressed" }
    }
    var postedPreviousAddressed: Int? {
        guard let outcomes, let previousPostedIds else { return nil }
        if outcomes.addressed == 0 || previousPostedIds.isEmpty { return 0 }
        // Legacy Markdown has titles but no original IDs. Do not report zero from those IDs.
        guard let resolved = outcomes.resolved else { return nil }
        let addressedIds = Set(resolved.filter { $0.status == .addressed }.map(\.id))
        guard addressedIds.count == outcomes.addressed,
              addressedIds.allSatisfy({ UUID(uuidString: $0) != nil }) else { return nil }
        return addressedIds.intersection(previousPostedIds).count
    }
    var postedPreviousSummary: String? {
        guard outcomes != nil else { return nil }
        guard let previousPostedIds else { return "Previously posted findings: history unavailable" }
        guard let addressed = postedPreviousAddressed else {
            return "Previously posted findings: \(previousPostedIds.count) posted · addressed count unavailable"
        }
        return "Previously posted findings: \(addressed) of \(previousPostedIds.count) addressed"
    }
    /// The same fact for the follow-up line, which already names the previous review
    var postedPreviousShortSummary: String? {
        guard outcomes != nil else { return nil }
        guard let previousPostedIds else { return "posted history unavailable" }
        guard !previousPostedIds.isEmpty else { return nil }
        guard let addressed = postedPreviousAddressed else {
            return "\(previousPostedIds.count) posted, addressed count unavailable"
        }
        return "\(addressed) of \(previousPostedIds.count) posted addressed"
    }
}

/// How the previous review's findings fared, stored on the incremental review's entry
struct FindingOutcomes: Codable, Equatable, Hashable, Sendable {
    var sinceSha: String
    var addressed: Int
    var stillOpen: Int
    var obsolete: Int
    var newFindings: Int
    /// The addressed and obsolete findings themselves; nil on reviews saved before this was recorded
    var resolved: [ResolvedFinding]? = nil

    var shortSha: String { String(sinceSha.prefix(7)) }

    var previousTotal: Int { addressed + stillOpen + obsolete }

    /// "3 of 5 addressed"
    var shortSummary: String { "\(addressed) of \(previousTotal) addressed" }

    /// "3 addressed · 1 still open · 1 obsolete · 2 new", for a header that already names the commit
    var summaryWithoutSha: String {
        "\(addressed) addressed · \(stillOpen) still open · \(obsolete) obsolete · \(newFindings) new"
    }

    /// "3 addressed · 1 still open · 1 obsolete · 2 new since abc1234"
    var summary: String {
        "\(addressed) addressed · \(stillOpen) still open · \(obsolete) obsolete · \(newFindings) new since \(sinceSha.prefix(7))"
    }
}

/// A previous finding the follow-up commits closed, kept so the app can show what was fixed and why
struct ResolvedFinding: Codable, Equatable, Hashable, Sendable, Identifiable {
    var id: String
    var title: String
    var file: String?
    var line: Int?
    /// nil when recovered from an older review's Markdown, which does not record them
    var severity: RecommendationSeverity?
    var type: RecommendationType?
    var status: FindingStatus
    var note: String?

    init(id: String, title: String, file: String?, line: Int?, severity: RecommendationSeverity?, type: RecommendationType?, status: FindingStatus, note: String?) {
        self.id = id
        self.title = title
        self.file = file
        self.line = line
        self.severity = severity
        self.type = type
        self.status = status
        self.note = note
    }

    init(_ finding: PRRecommendation, status: FindingStatus, note: String?) {
        self.init(id: finding.id.uuidString, title: finding.title, file: finding.file, line: finding.line,
                  severity: finding.severity, type: finding.type, status: status, note: note)
    }

    /// "path:12", "path" or empty
    var location: String {
        guard let file else { return "" }
        return line.map { "\(file):\($0)" } ?? file
    }
}

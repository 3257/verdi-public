import Foundation

/// Parses unified diff format output from `gh pr diff`
enum DiffParser {

    /// Parse a unified diff string into structured FileDiff objects
    /// - Parameter diffText: Raw diff output from `gh pr diff`
    /// - Returns: Array of FileDiff objects representing each changed file
    static func parse(_ diffText: String) -> [FileDiff] {
        guard !diffText.isEmpty else { return [] }

        var files: [FileDiff] = []
        let lines = diffText.components(separatedBy: "\n")
        var index = 0

        while index < lines.count {
            // Look for "diff --git" header
            if lines[index].hasPrefix("diff --git ") {
                if let (fileDiff, nextIndex) = parseFileDiff(lines: lines, startIndex: index) {
                    files.append(fileDiff)
                    index = nextIndex
                } else {
                    index += 1
                }
            } else {
                index += 1
            }
        }

        return files
    }

    /// Parse a single file's diff starting from a "diff --git" line
    private static func parseFileDiff(lines: [String], startIndex: Int) -> (FileDiff, Int)? {
        guard startIndex < lines.count else { return nil }

        let diffLine = lines[startIndex]
        var index = startIndex + 1

        // Parse the "diff --git a/path b/path" line
        let (oldPath, newPath) = parseDiffHeader(diffLine)

        var isBinary = false
        var isRenamed = false
        var hunks: [DiffHunk] = []

        // Skip metadata lines until we hit --- or the next diff --git
        while index < lines.count {
            let line = lines[index]

            // Check for next file diff
            if line.hasPrefix("diff --git ") {
                break
            }

            // Check for binary file
            if line.hasPrefix("Binary files") || line.contains("GIT binary patch") {
                isBinary = true
                index += 1
                continue
            }

            // Check for rename
            if line.hasPrefix("rename from") || line.hasPrefix("rename to") {
                isRenamed = true
                index += 1
                continue
            }

            // Skip other metadata
            if line.hasPrefix("index ") ||
               line.hasPrefix("new file mode") ||
               line.hasPrefix("deleted file mode") ||
               line.hasPrefix("old mode") ||
               line.hasPrefix("new mode") ||
               line.hasPrefix("similarity index") ||
               line.hasPrefix("dissimilarity index") ||
               line.hasPrefix("copy from") ||
               line.hasPrefix("copy to") {
                index += 1
                continue
            }

            // Parse --- and +++ headers
            if line.hasPrefix("---") {
                index += 1
                if index < lines.count && lines[index].hasPrefix("+++") {
                    index += 1
                }
                continue
            }

            // Parse hunk
            if line.hasPrefix("@@") {
                if let (hunk, nextIndex) = parseHunk(lines: lines, startIndex: index) {
                    hunks.append(hunk)
                    index = nextIndex
                } else {
                    index += 1
                }
                continue
            }

            index += 1
        }

        let fileDiff = FileDiff(
            oldPath: oldPath,
            newPath: newPath,
            hunks: hunks,
            isBinary: isBinary,
            isRenamed: isRenamed
        )

        return (fileDiff, index)
    }

    /// Parse "diff --git a/path b/path" header
    private static func parseDiffHeader(_ line: String) -> (oldPath: String?, newPath: String?) {
        // Format: "diff --git a/old/path b/new/path"
        let pattern = #"diff --git a/(.+?) b/(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let oldRange = Range(match.range(at: 1), in: line),
              let newRange = Range(match.range(at: 2), in: line) else {
            return (nil, nil)
        }

        let oldPath = String(line[oldRange])
        let newPath = String(line[newRange])

        return (oldPath, newPath)
    }

    /// Parse a hunk starting from an @@ line
    private static func parseHunk(lines: [String], startIndex: Int) -> (DiffHunk, Int)? {
        guard startIndex < lines.count else { return nil }

        let headerLine = lines[startIndex]

        // Parse "@@ -oldStart,oldCount +newStart,newCount @@" format
        // Examples: "@@ -10,5 +10,6 @@", "@@ -1 +1,2 @@", "@@ -10,5 +10,6 @@ func name()"
        let pattern = #"@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: headerLine, range: NSRange(headerLine.startIndex..., in: headerLine)) else {
            return nil
        }

        func extractInt(at index: Int) -> Int? {
            guard let range = Range(match.range(at: index), in: headerLine) else { return nil }
            return Int(headerLine[range])
        }

        let oldStart = extractInt(at: 1) ?? 1
        let oldCount = extractInt(at: 2) ?? 1
        let newStart = extractInt(at: 3) ?? 1
        let newCount = extractInt(at: 4) ?? 1

        var diffLines: [DiffLine] = []
        var index = startIndex + 1
        var currentOldLine = oldStart
        var currentNewLine = newStart
        // The header's counts say how many body lines follow. Within them content is never
        // inspected for headers: a deleted "-- comment" reads "--- comment" and an added "++x"
        // reads "+++x". "@@" and "diff --git" cannot start a body line, so they end it anyway.
        var remainingOld = oldCount
        var remainingNew = newCount

        while index < lines.count {
            let line = lines[index]

            // A text ending in a newline splits into a trailing empty element, which is not a line
            if line.isEmpty && index == lines.count - 1 {
                break
            }
            // A real diff ends the hunk once the counts are used up. A hand-written one may
            // undercount, so later body lines are still read unless they look like file headers.
            if remainingOld <= 0 && remainingNew <= 0 && (line.hasPrefix("---") || line.hasPrefix("+++")) {
                break
            }

            let type: DiffLineType
            let content: String
            var oldLineNum: Int?
            var newLineNum: Int?

            if line.hasPrefix("+") {
                type = .addition
                content = String(line.dropFirst())
                newLineNum = currentNewLine
                currentNewLine += 1
                remainingNew -= 1
            } else if line.hasPrefix("-") {
                type = .deletion
                content = String(line.dropFirst())
                oldLineNum = currentOldLine
                currentOldLine += 1
                remainingOld -= 1
            } else if line.hasPrefix(" ") || line.isEmpty {
                // Some tools strip the leading space of an empty context line
                type = .context
                content = line.hasPrefix(" ") ? String(line.dropFirst()) : line
                oldLineNum = currentOldLine
                newLineNum = currentNewLine
                currentOldLine += 1
                currentNewLine += 1
                remainingOld -= 1
                remainingNew -= 1
            } else if line.hasPrefix("\\") {
                // "\ No newline at end of file" belongs to the previous line and has no number
                index += 1
                continue
            } else {
                // The next hunk or file, or the counts promised more lines than the diff has
                break
            }

            let diffLine = DiffLine(
                type: type,
                content: content,
                oldLineNumber: oldLineNum,
                newLineNumber: newLineNum
            )
            diffLines.append(diffLine)
            index += 1
        }

        let hunk = DiffHunk(
            header: headerLine,
            oldStart: oldStart,
            oldCount: oldCount,
            newStart: newStart,
            newCount: newCount,
            lines: diffLines
        )

        return (hunk, index)
    }
}

import Foundation

/// Puts the new-file line number in front of every line of a unified diff, so a reviewer reads a
/// finding's line instead of counting down from an `@@` header. Removed lines get a blank number:
/// they have no line in the new file and cannot carry an inline comment.
///
/// Hunk lines are counted against the header's old and new lengths, so a removed line that reads
/// `--- x` or an added `+++ x` is not mistaken for a file header.
enum DiffLineNumbering {
    static func annotate(_ diff: String) -> String {
        let lines = diff.split(separator: "\n", omittingEmptySubsequences: false)
        let width = max(String(maxNewLine(in: lines)).count, 1)
        let blank = String(repeating: " ", count: width)
        var remainingOld = 0
        var remainingNew = 0
        var nextNew = 0
        var output: [String] = []
        output.reserveCapacity(lines.count)

        for line in lines {
            let inHunk = remainingOld > 0 || remainingNew > 0
            if inHunk, let marker = line.first ?? (line.isEmpty ? " " : nil) {
                switch marker {
                case "+":
                    output.append(padded(nextNew, width) + " " + line)
                    nextNew += 1
                    remainingNew -= 1
                    continue
                case "-":
                    output.append(blank + " " + line)
                    remainingOld -= 1
                    continue
                case " ":
                    // Some tools strip the space from an empty context line
                    output.append(padded(nextNew, width) + " " + (line.isEmpty ? " " : line))
                    nextNew += 1
                    remainingOld -= 1
                    remainingNew -= 1
                    continue
                default:
                    break
                }
            }
            if line.hasPrefix("\\") {
                output.append(blank + " " + line)
                continue
            }
            if let header = hunkHeader(line) {
                remainingOld = header.oldCount
                remainingNew = header.newCount
                nextNew = header.newStart
            } else {
                remainingOld = 0
                remainingNew = 0
            }
            output.append(String(line))
        }
        return output.joined(separator: "\n")
    }

    /// `@@ -a,b +c,d @@`: the old and new lengths and the first new line. A missing length is 1.
    static func hunkHeader(_ line: Substring) -> (oldCount: Int, newStart: Int, newCount: Int)? {
        guard line.hasPrefix("@@ ") else { return nil }
        let fields = line.split(separator: " ")
        guard fields.count >= 3, fields[1].hasPrefix("-"), fields[2].hasPrefix("+") else { return nil }
        func range(_ field: Substring) -> (start: Int, count: Int)? {
            let parts = field.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
            guard let start = parts.first.flatMap({ Int($0) }) else { return nil }
            let count = parts.count > 1 ? Int(parts[1]) : 1
            return count.map { (start, $0) }
        }
        guard let old = range(fields[1]), let new = range(fields[2]) else { return nil }
        return (old.count, new.start, new.count)
    }

    private static func maxNewLine(in lines: [Substring]) -> Int {
        lines.compactMap(hunkHeader).map { $0.newStart + $0.newCount }.max() ?? 0
    }

    private static func padded(_ number: Int, _ width: Int) -> String {
        let text = String(number)
        return String(repeating: " ", count: max(width - text.count, 0)) + text
    }
}

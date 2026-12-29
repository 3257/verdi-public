import Foundation

/// What GitHub sends is not the Markdown the review parser expects: comments carry HTML blocks,
/// task lists, and the invisible markers bots leave behind. This puts a body into the subset the
/// parser understands, without trying to be an HTML renderer.
enum GitHubMarkdown {
    /// Rewrites a comment or description body for `ReviewMarkdownParser`.
    ///
    /// - `<details>` / `<summary>` become a bold line and its content, because a collapsed block
    ///   whose tags are printed literally is worse than an open one.
    /// - `- [x]` and `- [ ]` become ballot boxes, so a checklist reads as one.
    /// - HTML comments, which is where bots hide their state, are dropped whole.
    /// - `<br>` becomes a line break, and any other lone tag is dropped.
    /// - Inline HTML links and formatting emitted by GitHub bots become ordinary Markdown.
    /// - `<picture>` and `<img>` become the image's alt text in bold.
    static func sanitize(_ body: String) -> String {
        // GitHub bot reviews can mix CRLF table rows with LF prose. Normalize first so
        // splitting into lines never inserts phantom blank rows into a Markdown table.
        let normalized = body
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var text = normalized.replacingOccurrences(
            of: "<!--.*?-->", with: "", options: [.regularExpression, .caseInsensitive]
        )
        text = text.replacingOccurrences(
            of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive]
        )
        text = imagesAsAltText(in: text)
        text = markdownLinks(in: text)
        for (pattern, replacement) in [
            ("<code(?:\\s[^>]*)?>", "`"), ("</code\\s*>", "`"),
            ("<(?:strong|b)(?:\\s[^>]*)?>", "**"), ("</(?:strong|b)\\s*>", "**"),
            ("<(?:em|i)(?:\\s[^>]*)?>", "*"), ("</(?:em|i)\\s*>", "*"),
            ("<(?:del|s)(?:\\s[^>]*)?>", "~~"), ("</(?:del|s)\\s*>", "~~")
        ] {
            text = text.replacingOccurrences(
                of: pattern, with: replacement, options: [.regularExpression, .caseInsensitive]
            )
        }

        var lines: [String] = []
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if let summary = summaryText(in: trimmed) {
                lines.append(summary.isEmpty ? "" : "**\(summary)**")
                continue
            }
            if isDroppableTag(trimmed) { continue }

            lines.append(taskListItem(in: line) ?? line)
        }

        return collapseBlankRuns(lines).joined(separator: "\n")
    }

    /// Review bots draw badges as `<picture>` with light and dark `<source>`s around an `<img>`.
    /// The app shows no remote images, so each image becomes its alt text in bold, which keeps
    /// a label such as "Medium severity" and drops the markup.
    private static func imagesAsAltText(in body: String) -> String {
        var text = body.replacingOccurrences(
            of: #"(?i)</?picture\b[^>]*>|<source\b[^>]*>"#, with: "", options: .regularExpression
        )
        let image = #"(?is)<img\b[^>]*>"#
        let alt = #"(?is)\balt\s*=\s*(["'])(.*?)\1"#
        while let tag = text.range(of: image, options: .regularExpression) {
            var label = ""
            if let expression = try? NSRegularExpression(pattern: alt) {
                let tagText = String(text[tag])
                if let match = expression.firstMatch(in: tagText, range: NSRange(tagText.startIndex..., in: tagText)),
                   let value = Range(match.range(at: 2), in: tagText) {
                    label = decodeHTMLEntities(String(tagText[value])).trimmingCharacters(in: .whitespaces)
                }
            }
            text.replaceSubrange(tag, with: label.isEmpty ? "" : "**\(label)**")
        }
        return text
    }

    /// GitHub's own bot comments sometimes contain rendered-HTML anchors rather than Markdown.
    /// Convert them before block parsing so the label is readable and the URL remains clickable.
    private static func markdownLinks(in body: String) -> String {
        let pattern = #"(?is)<a\b[^>]*\bhref\s*=\s*(["'])(.*?)\1[^>]*>(.*?)</a\s*>"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return body }
        var result = body
        while let match = expression.firstMatch(
            in: result,
            range: NSRange(result.startIndex..., in: result)
        ),
        let whole = Range(match.range(at: 0), in: result),
        let href = Range(match.range(at: 2), in: result),
        let label = Range(match.range(at: 3), in: result) {
            let url = decodeHTMLEntities(String(result[href]))
            let title = decodeHTMLEntities(String(result[label]))
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            result.replaceSubrange(whole, with: "[\(title)](\(url))")
        }
        return result
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }

    /// The text of a `<summary>…</summary>` line, or nil when the line is not one
    private static func summaryText(in line: String) -> String? {
        guard let open = line.range(of: "<summary>", options: .caseInsensitive) else { return nil }
        let rest = line[open.upperBound...]
        guard let close = rest.range(of: "</summary>", options: .caseInsensitive) else {
            return String(rest).trimmingCharacters(in: .whitespaces)
        }
        return String(rest[..<close.lowerBound]).trimmingCharacters(in: .whitespaces)
    }

    /// A line that is nothing but one HTML tag carries no text worth keeping
    private static func isDroppableTag(_ line: String) -> Bool {
        guard line.hasPrefix("<"), line.hasSuffix(">") else { return false }
        // A tag with text around it is left alone; only a lone tag goes
        return line.range(of: "^</?[A-Za-z][^<>]*>$", options: .regularExpression) != nil
    }

    /// `- [x] Done` → `- ☑︎ Done`, keeping the bullet the parser needs
    private static func taskListItem(in line: String) -> String? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }
        let rest = line.dropFirst(indent.count)
        for bullet in ["- ", "* ", "+ "] where rest.hasPrefix(bullet) {
            let item = rest.dropFirst(bullet.count)
            if item.hasPrefix("[x] ") || item.hasPrefix("[X] ") {
                return "\(indent)- ☑︎ \(item.dropFirst(4))"
            }
            if item.hasPrefix("[ ] ") {
                return "\(indent)- ☐ \(item.dropFirst(4))"
            }
        }
        return nil
    }

    /// Two blank lines separate blocks; more than that is the hole a dropped tag left behind
    private static func collapseBlankRuns(_ lines: [String]) -> [String] {
        var result: [String] = []
        var blanks = 0
        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                blanks += 1
                if blanks > 1 { continue }
            } else {
                blanks = 0
            }
            result.append(line)
        }
        while result.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { result.removeFirst() }
        while result.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { result.removeLast() }
        return result
    }
}

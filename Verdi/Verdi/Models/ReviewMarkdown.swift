import Foundation

// MARK: - Blocks

/// One block of a review's written analysis, as the parser sees it.
/// Deliberately small: reviews are agent prose, not arbitrary documents, so the parser covers the
/// constructs the prompts ask for (headings, paragraphs, lists, quotes, tables, fenced code) and treats
/// anything else as a paragraph rather than guessing.
enum ReviewMarkdownBlock: Equatable, Sendable {
    /// `## Bugs & Logic`, level 1...6
    case heading(level: Int, text: String)
    /// A run of ordinary lines, joined into one paragraph
    case paragraph(String)
    /// A list item; `marker` is the number for ordered lists, nil for bullets
    case listItem(marker: String?, text: String)
    /// A `>` quote, consecutive lines joined
    case quote(String)
    /// A fenced code block, kept verbatim
    case code(language: String?, text: String)
    /// A GitHub-flavoured pipe table. The separator row is structural and is not retained.
    case table(headers: [String], rows: [[String]])
    /// `---`
    case rule

    /// The text a reader sees, without the marker
    var plainText: String {
        switch self {
        case .heading(_, let text), .paragraph(let text), .quote(let text), .code(_, let text): text
        case .listItem(_, let text): text
        case .table(let headers, let rows):
            ([headers] + rows).flatMap { $0 }.joined(separator: " ")
        case .rule: ""
        }
    }
}

// MARK: - Parser

/// Turns a saved review's Markdown into blocks a view can lay out.
enum ReviewMarkdownParser {
    /// The review as written by the agents: the machine-readable blocks the app parses elsewhere
    /// (`<recommendations>`, `<finding_status>`, `<context_summary>`) are removed first so the
    /// reader only sees prose.
    static func prose(from content: String) -> String {
        ContextSummaryParser.strip(
            from: FindingStatusParser.strip(
                from: RecommendationParser.stripRecommendationsBlock(from: content)
            )
        )
    }

    /// Blocks for the prose of a saved review
    static func parseProse(_ content: String) -> [ReviewMarkdownBlock] {
        parse(prose(from: content))
    }

    static func parse(_ markdown: String) -> [ReviewMarkdownBlock] {
        var blocks: [ReviewMarkdownBlock] = []
        // Lines of the current paragraph or quote, flushed when the run ends
        var paragraph: [String] = []
        var quote: [String] = []

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(paragraph.joined(separator: " ")))
            paragraph = []
        }
        func flushQuote() {
            guard !quote.isEmpty else { return }
            blocks.append(.quote(quote.joined(separator: " ")))
            quote = []
        }
        func flush() {
            flushParagraph()
            flushQuote()
        }

        // GitHub bot bodies can mix CRLF table rows with LF prose. Splitting on the newline
        // CharacterSet treats CR and LF as two separators, inserting an empty line between
        // adjacent table rows and preventing the header/delimiter pair from being recognised.
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var lines = normalized.components(separatedBy: "\n")[...]
        while let raw = lines.first {
            lines = lines.dropFirst()
            let line = raw.trimmingCharacters(in: .whitespaces)

            // Fenced code: everything up to the closing fence is verbatim, including blank lines
            if line.hasPrefix("```") {
                flush()
                let language = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                while let next = lines.first, !next.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    body.append(next)
                    lines = lines.dropFirst()
                }
                if lines.first != nil { lines = lines.dropFirst() }   // closing fence
                blocks.append(.code(language: language.isEmpty ? nil : language,
                                    text: body.joined(separator: "\n")))
                continue
            }

            if line.isEmpty {
                flush()
                continue
            }

            // GitHub tables are recognised only when a header is immediately followed by a valid
            // delimiter row. That keeps ordinary prose containing a pipe as ordinary prose.
            if let headers = tableCells(in: line),
               let next = lines.first,
               let delimiters = tableCells(in: next.trimmingCharacters(in: .whitespaces)),
               headers.count == delimiters.count,
               delimiters.allSatisfy(isTableDelimiter) {
                flush()
                lines = lines.dropFirst()
                var rows: [[String]] = []
                while let candidate = lines.first,
                      !candidate.trimmingCharacters(in: .whitespaces).isEmpty,
                      let cells = tableCells(in: candidate.trimmingCharacters(in: .whitespaces)) {
                    rows.append(normalizedTableRow(cells, columnCount: headers.count))
                    lines = lines.dropFirst()
                }
                blocks.append(.table(headers: headers, rows: rows))
                continue
            }

            if line.allSatisfy({ $0 == "-" }) && line.count >= 3 {
                flush()
                blocks.append(.rule)
                continue
            }

            if let heading = heading(in: line) {
                flush()
                blocks.append(heading)
                continue
            }

            if line.hasPrefix(">") {
                flushParagraph()
                quote.append(String(line.dropFirst()).trimmingCharacters(in: .whitespaces))
                continue
            }

            if let item = listItem(in: line) {
                flush()
                blocks.append(item)
                continue
            }

            flushQuote()
            paragraph.append(line)
        }
        flush()
        return blocks
    }

    /// `### Title` → heading, up to six levels
    private static func heading(in line: String) -> ReviewMarkdownBlock? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let rest = String(line.dropFirst(hashes))
        guard rest.hasPrefix(" ") else { return nil }
        return .heading(level: hashes, text: rest.trimmingCharacters(in: .whitespaces))
    }

    /// `- item`, `* item` or `3. item`
    private static func listItem(in line: String) -> ReviewMarkdownBlock? {
        for bullet in ["- ", "* ", "+ "] where line.hasPrefix(bullet) {
            return .listItem(marker: nil, text: String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces))
        }
        let digits = line.prefix { $0.isNumber }
        guard !digits.isEmpty, line.dropFirst(digits.count).hasPrefix(". ") else { return nil }
        let text = line.dropFirst(digits.count + 2).trimmingCharacters(in: .whitespaces)
        return .listItem(marker: String(digits), text: text)
    }

    /// Splits a pipe row while preserving pipes escaped with a backslash or contained in code spans.
    private static func tableCells(in line: String) -> [String]? {
        guard line.contains("|") else { return nil }
        var text = line
        if text.first == "|" { text.removeFirst() }
        if text.last == "|", !text.hasSuffix("\\|") { text.removeLast() }

        var cells: [String] = []
        var cell = ""
        var escaped = false
        var inCode = false
        for character in text {
            if escaped {
                cell.append(character)
                escaped = false
            } else if character == "\\" {
                cell.append(character)
                escaped = true
            } else if character == "`" {
                inCode.toggle()
                cell.append(character)
            } else if character == "|", !inCode {
                cells.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
            } else {
                cell.append(character)
            }
        }
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        return cells.count >= 2 ? cells : nil
    }

    private static func isTableDelimiter(_ cell: String) -> Bool {
        let body = cell.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
        return body.count >= 3 && body.allSatisfy { $0 == "-" }
    }

    private static func normalizedTableRow(_ cells: [String], columnCount: Int) -> [String] {
        if cells.count == columnCount { return cells }
        if cells.count < columnCount {
            return cells + Array(repeating: "", count: columnCount - cells.count)
        }
        return Array(cells.prefix(columnCount))
    }
}

// MARK: - File references

/// A `Path/To/File.swift:63` mention inside a review, so the reader can jump to it in the diff
struct ReviewFileReference: Equatable, Sendable {
    var path: String
    var line: Int?
}

extension ReviewFileReference {
    /// Extensions that make a bare `Name.ext` a file rather than a member expression. Agents write
    /// both `README.md` and `self.value` inside code spans, and nothing about their shape tells
    /// them apart, so a name without a path separator has to be recognised by its extension.
    private static let fileExtensions: Set<String> = [
        "swift", "m", "mm", "h", "hpp", "c", "cc", "cpp", "kt", "kts", "java", "objc",
        "js", "jsx", "ts", "tsx", "py", "rb", "go", "rs", "php", "cs", "scala", "sh", "bash", "zsh",
        "json", "yml", "yaml", "toml", "ini", "cfg", "env", "plist", "xcconfig", "pbxproj",
        "resolved", "lock", "gradle", "podspec", "entitlements", "modulemap",
        "md", "markdown", "txt", "rst", "html", "css", "scss", "xml", "svg", "sql", "proto",
        "storyboard", "xib", "strings", "stringsdict", "xcstrings"
    ]

    /// The whole string must be one reference, which is how it appears inside inline code.
    /// A path needs a file extension of letters, so prose like `foo:12` or `TODO` is not a link.
    static func parse(_ raw: String) -> ReviewFileReference? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !text.contains(" ") else { return nil }

        var path = text
        var line: Int?
        // Trailing ":123" or ":123-130": the first number is where to scroll
        if let colon = text.lastIndex(of: ":") {
            let tail = text[text.index(after: colon)...]
            let firstNumber = tail.prefix { $0.isNumber }
            if !firstNumber.isEmpty, tail.dropFirst(firstNumber.count).allSatisfy({ $0 == "-" || $0.isNumber }) {
                path = String(text[text.startIndex..<colon])
                line = Int(firstNumber)
            }
        }
        guard let dot = path.lastIndex(of: "."), dot != path.startIndex else { return nil }
        let ext = path[path.index(after: dot)...]
        guard !ext.isEmpty, ext.count <= 12, ext.allSatisfy(\.isLetter) else { return nil }
        guard !path.hasSuffix("/"), !path.hasPrefix(".") else { return nil }
        // A path separator says "file" on its own; without one the extension has to
        guard path.contains("/") || Self.fileExtensions.contains(ext.lowercased()) else { return nil }
        return ReviewFileReference(path: path, line: line)
    }
}

extension ReviewFileReference {
    /// Links inside review prose use a private scheme, so tapping one is handled in the app
    /// instead of opening a browser
    static let scheme = "verdi-file"

    var url: URL? {
        var components = URLComponents()
        components.scheme = Self.scheme
        // The path goes in the host-less path component; a leading slash keeps relative paths valid
        components.path = path.hasPrefix("/") ? path : "/" + path
        if let line { components.queryItems = [URLQueryItem(name: "line", value: String(line))] }
        return components.url
    }

    /// The reference a link URL points at, or nil for any other URL
    init?(url: URL) {
        guard url.scheme == Self.scheme else { return nil }
        let raw = url.path
        guard !raw.isEmpty, raw != "/" else { return nil }
        path = String(raw.dropFirst())
        line = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "line" }
            .flatMap { $0.value }
            .flatMap(Int.init)
    }
}

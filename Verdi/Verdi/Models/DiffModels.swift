import Foundation

/// Type of diff line
enum DiffLineType: Codable, Hashable {
    case context      // Unchanged line (no prefix or space prefix)
    case addition     // Added line (+ prefix)
    case deletion     // Deleted line (- prefix)
    case header       // Hunk header (@@ ... @@)
}

/// A single line in a diff
struct DiffLine: Identifiable, Hashable {
    let id: UUID
    let type: DiffLineType
    let content: String           // Line content (without prefix)
    let oldLineNumber: Int?       // Line number in old file (nil for additions)
    let newLineNumber: Int?       // Line number in new file (nil for deletions)

    init(
        type: DiffLineType,
        content: String,
        oldLineNumber: Int? = nil,
        newLineNumber: Int? = nil
    ) {
        self.id = UUID()
        self.type = type
        self.content = content
        self.oldLineNumber = oldLineNumber
        self.newLineNumber = newLineNumber
    }
}

/// A hunk (section) of changes in a diff
struct DiffHunk: Identifiable, Hashable {
    let id: UUID
    let header: String            // The @@ -10,5 +10,6 @@ line
    let oldStart: Int             // Starting line in old file
    let oldCount: Int             // Number of lines from old file
    let newStart: Int             // Starting line in new file
    let newCount: Int             // Number of lines in new file
    let lines: [DiffLine]

    init(
        header: String,
        oldStart: Int,
        oldCount: Int,
        newStart: Int,
        newCount: Int,
        lines: [DiffLine]
    ) {
        self.id = UUID()
        self.header = header
        self.oldStart = oldStart
        self.oldCount = oldCount
        self.newStart = newStart
        self.newCount = newCount
        self.lines = lines
    }

    /// Context text from the hunk header (e.g., function name)
    var contextText: String? {
        // Extract text after the @@ markers, e.g., "@@ -10,5 +15,6 @@ func example()"
        let pattern = #"@@.*?@@\s*(.*)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: header, range: NSRange(header.startIndex..., in: header)),
              let range = Range(match.range(at: 1), in: header) else {
            return nil
        }
        let text = String(header[range]).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }
}

/// Changes to a single file
struct FileDiff: Identifiable, Hashable {
    let id: UUID
    let oldPath: String?          // Path in old version (nil for new files)
    let newPath: String?          // Path in new version (nil for deleted files)
    let hunks: [DiffHunk]
    let isBinary: Bool            // Whether this is a binary file
    let isRenamed: Bool           // Whether the file was renamed
    let additions: Int            // Total lines added
    let deletions: Int            // Total lines deleted

    init(
        oldPath: String? = nil,
        newPath: String? = nil,
        hunks: [DiffHunk] = [],
        isBinary: Bool = false,
        isRenamed: Bool = false
    ) {
        self.id = UUID()
        self.oldPath = oldPath
        self.newPath = newPath
        self.hunks = hunks
        self.isBinary = isBinary
        self.isRenamed = isRenamed

        // Calculate additions and deletions
        var adds = 0
        var dels = 0
        for hunk in hunks {
            for line in hunk.lines {
                switch line.type {
                case .addition: adds += 1
                case .deletion: dels += 1
                default: break
                }
            }
        }
        self.additions = adds
        self.deletions = dels
    }

    /// Display path (prefer new path, fall back to old)
    var displayPath: String {
        newPath ?? oldPath ?? "unknown"
    }

    /// File name without directory
    var fileName: String {
        (displayPath as NSString).lastPathComponent
    }

    /// Directory path without file name
    var directory: String {
        let path = (displayPath as NSString).deletingLastPathComponent
        return path.isEmpty ? "" : path
    }

    /// File status indicator
    var statusIndicator: String {
        if oldPath == nil {
            return "A" // Added
        } else if newPath == nil {
            return "D" // Deleted
        } else if isRenamed {
            return "R" // Renamed
        } else {
            return "M" // Modified
        }
    }

    /// Whether this file has any changes
    var hasChanges: Bool {
        !hunks.isEmpty || isBinary
    }
}

/// Complete PR diff containing all file changes
struct PRDiff {
    let files: [FileDiff]

    /// Position of each display path in the diff. A path can appear twice (a type change is a
    /// delete plus an add, and unparsable headers all read "unknown"); the first one wins.
    var fileOrder: [String: Int] {
        Dictionary(files.enumerated().map { ($0.element.displayPath, $0.offset) },
                   uniquingKeysWith: { first, _ in first })
    }

    /// Total lines added across all files
    var totalAdditions: Int {
        files.reduce(0) { $0 + $1.additions }
    }

    /// Total lines deleted across all files
    var totalDeletions: Int {
        files.reduce(0) { $0 + $1.deletions }
    }

    /// Number of files changed
    var filesChanged: Int {
        files.count
    }

    /// Stats summary string
    var statsSummary: String {
        "+\(totalAdditions) -\(totalDeletions) (\(filesChanged) files)"
    }
}

/// View mode for displaying diff
enum DiffViewMode: String, CaseIterable, Identifiable {
    case split = "Split"
    case unified = "Unified"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .split: return "rectangle.split.2x1"
        case .unified: return "rectangle.stack"
        }
    }
}

// MARK: - Segment Types for Inline Comments

/// A segment of consecutive diff lines (code between comment positions)
struct DiffSegment: Identifiable, Hashable {
    /// The first line's id. Segments are rebuilt on every render; a fresh id each time made
    /// `ForEach` replace every code block on any checkbox click or progress event.
    let id: UUID
    let lines: [DiffLine]
    let endLineNumber: Int?

    init(lines: [DiffLine]) {
        self.id = lines.first?.id ?? UUID()
        self.lines = lines
        self.endLineNumber = lines.last?.newLineNumber
    }
}

/// A segment of consecutive line pairs for split view (code between comment positions)
struct SplitDiffSegment: Identifiable, Hashable {
    /// The first pair's line id, stable across renders for the same reason as `DiffSegment.id`
    let id: UUID
    let pairs: [LinePair]
    let endLineNumber: Int?

    init(pairs: [LinePair]) {
        self.id = pairs.first.flatMap { $0.old?.id ?? $0.new?.id } ?? UUID()
        self.pairs = pairs
        self.endLineNumber = pairs.last?.new?.newLineNumber ?? pairs.last?.old?.oldLineNumber
    }
}

/// Pair of lines for split view display
struct LinePair: Hashable {
    var old: DiffLine?
    var new: DiffLine?
}

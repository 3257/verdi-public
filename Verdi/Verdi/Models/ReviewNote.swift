import Foundation

// MARK: - Note

/// One thing learned about reviewing a repository: a rule, a convention, a thing not to flag again.
/// Notes are the app's own knowledge, kept as JSON and optionally mirrored into a git repository so
/// they outlive the app and can be read, edited and argued with by anyone.
struct ReviewNote: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: UUID = UUID()
    /// `owner/repo` this note belongs to; nil applies it everywhere
    var repoPath: String?
    /// Path globs the note applies to, e.g. `Packages/Networking/**`. Empty covers the whole repository.
    var covers: [String] = []
    /// The rule itself, as it would read in a prompt
    var text: String
    var origin: ReviewNoteOrigin = .handWritten
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    /// When a finding that cited this note was last posted; nil means it has never earned its keep
    var lastUsefulAt: Date?
    /// Off keeps the note without feeding it to a review
    var isEnabled: Bool = true
    /// Set instead of removing the entry, so a sync cannot resurrect a deleted note
    var deletedAt: Date?

    var isDeleted: Bool { deletedAt != nil }

    /// Whether the note applies to a review of these files. No globs means the whole repository.
    func applies(toRepo repo: String, changedFiles: [String]) -> Bool {
        guard !isDeleted, isEnabled else { return false }
        if let repoPath, repoPath.caseInsensitiveCompare(repo) != .orderedSame { return false }
        guard !covers.isEmpty else { return true }
        return changedFiles.contains { file in covers.contains { GlobPattern.matches($0, path: file) } }
    }

    /// One line for a prompt, with the paths it is about when it is not repository-wide
    var promptLine: String {
        covers.isEmpty ? "- \(text)" : "- \(text) (\(covers.joined(separator: ", ")))"
    }
}

/// Where a note came from, so a reader can judge it
enum ReviewNoteOrigin: Codable, Equatable, Hashable, Sendable {
    /// Typed by the person
    case handWritten
    /// Proposed by the app after a review and accepted
    case learned(prNumber: String, reviewId: UUID?)
    /// Read back from the synced git repository
    case imported(source: String)

    var label: String {
        switch self {
        case .handWritten: "written by hand"
        case .learned(let prNumber, _): "learned from #\(prNumber)"
        case .imported(let source): "imported from \(source)"
        }
    }
}

// MARK: - Globs

/// The subset of glob syntax notes need: `*` within a path segment, `**` across segments, `?` for
/// one character. Written out rather than using `fnmatch`, which has no `**`.
enum GlobPattern {
    static func matches(_ pattern: String, path: String) -> Bool {
        let trimmed = pattern.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        guard let regex = try? NSRegularExpression(pattern: "^" + expression(for: trimmed) + "$", options: [.caseInsensitive]) else {
            return false
        }
        let range = NSRange(path.startIndex..<path.endIndex, in: path)
        return regex.firstMatch(in: path, options: [], range: range) != nil
    }

    /// Translates the glob to a regular expression, escaping everything else
    static func expression(for pattern: String) -> String {
        var out = ""
        var characters = Array(pattern)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            switch character {
            case "*":
                if index + 1 < characters.count, characters[index + 1] == "*" {
                    // `**/` crosses directories and also matches zero of them
                    if index + 2 < characters.count, characters[index + 2] == "/" {
                        out += "(?:.*/)?"
                        index += 3
                        continue
                    }
                    out += ".*"
                    index += 2
                    continue
                }
                out += "[^/]*"
            case "?":
                out += "[^/]"
            default:
                out += NSRegularExpression.escapedPattern(for: String(character))
            }
            index += 1
        }
        return out
    }
}

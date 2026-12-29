import Foundation

extension PRRecommendation {
    /// Whether GitHub can take this finding as an inline comment on `fileDiff`, and so whether the
    /// diff draws it on its line. Posting and the diff view both ask this, so a finding shown on a
    /// line is one that posts there.
    ///
    /// Every line it names (its own, plus a suggestion's range) must be an added or context line
    /// on the new-file side of a hunk, and Verdi must not have found its quoted line missing.
    func isPlaceable(in fileDiff: FileDiff) -> Bool {
        unplacedReason(in: fileDiff) == nil
    }

    /// Why this finding has no line in `fileDiff`, for the card that lists it under the file;
    /// nil when it is placeable
    func unplacedReason(in fileDiff: FileDiff) -> String? {
        guard file == fileDiff.displayPath else { return "It belongs to another file." }
        return unplacedReason(commentableLines: Self.commentableLines(in: fileDiff))
    }

    /// The same answer from the file's precomputed commentable lines, for lists that ask per row
    func unplacedReason(commentableLines commentable: Set<Int>) -> String? {
        guard let line else { return "It names the file but no line." }
        if lineCheck?.allowsInlinePlacement == false {
            return "The code it quotes is not in this file, so line \(line) cannot be trusted."
        }
        // Posting anchors a suggestion's comment on the lines it replaces, so those are the ones checked
        if let block = postableSuggestion {
            let start = block.startLine ?? line
            let end = start + block.lineCount - 1
            guard start <= end, (start...end).allSatisfy(commentable.contains) else {
                return "Its suggestion covers lines outside the diff."
            }
            return nil
        }
        guard commentable.contains(line) else {
            return "Line \(line) is not in the diff. GitHub takes inline comments only on lines a hunk shows."
        }
        return nil
    }

    /// New-side lines GitHub accepts an inline comment on: added and context lines in a hunk
    static func commentableLines(in fileDiff: FileDiff) -> Set<Int> {
        Set(fileDiff.hunks.flatMap(\.lines)
            .filter { $0.type == .addition || $0.type == .context }
            .compactMap(\.newLineNumber))
    }
}

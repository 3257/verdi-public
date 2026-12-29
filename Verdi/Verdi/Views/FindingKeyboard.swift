import Foundation

/// Which finding the keyboard moves to. Pure index arithmetic, kept out of the view so the
/// awkward cases — an empty review, a finding that was deleted under the cursor, both ends of
/// the list — are answered by a test rather than by a running app.
enum FindingKeyboard {
    /// The finding `step` positions away from `current`, clamped at both ends.
    ///
    /// Clamping rather than wrapping: a reviewer reads a list top to bottom, and a ring that
    /// jumps from the last finding back to the first reads as a lost place, not as a move.
    /// With no current finding, or one no longer in the list, a downward step starts at the
    /// first finding and an upward step at the last.
    static func nextId(from current: UUID?, in ids: [UUID], step: Int) -> UUID? {
        guard !ids.isEmpty else { return nil }
        guard let current, let index = ids.firstIndex(of: current) else {
            return step < 0 ? ids.last : ids.first
        }
        return ids[min(max(index + step, 0), ids.count - 1)]
    }

    /// Whether a finding-list key press should act.
    ///
    /// An open comment editor owns the keyboard: while one is editing, Return adds a line, Space
    /// is a space and the letter keys are text, so none of them may move, select or open a finding.
    /// A command with nothing to act on is likewise left to whatever else wants the key.
    static func shouldHandle(isEditing: Bool, isAvailable: Bool) -> Bool {
        !isEditing && isAvailable
    }
}

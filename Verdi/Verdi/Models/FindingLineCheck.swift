import Foundation

/// What Verdi found when it looked for a finding's quoted line in the file at the reviewed commit.
/// The model reports a line number and quotes that line (`anchor`); the number alone is a claim,
/// the quote is checkable. `nil` on a finding means no check ran: an older review, a finding the
/// user wrote on a line they picked, or a file Verdi could not read.
enum FindingLineCheck: String, Codable, Sendable, Hashable {
    /// The quoted text is on the reported line.
    case verified
    /// The quoted text is on another line; the finding now points there and keeps the reported
    /// line in `reportedLine`.
    case corrected
    /// The quoted text is not in the file, or too short to tell its lines apart. The reported
    /// line cannot be trusted, so the finding is never posted on it.
    case unconfirmed
    /// The model quoted nothing, so the reported line stands unchecked.
    case noAnchor

    /// Whether posting may place the finding on its line
    var allowsInlinePlacement: Bool { self != .unconfirmed }
}

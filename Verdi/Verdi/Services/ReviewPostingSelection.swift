import Foundation

/// Which findings a "post" sends, and what a posted outcome does to the list.
///
/// Kept out of the view so the two rules the reviewer depends on are answered by a test: only
/// chosen findings that are not already posted are sent, and after the attempt exactly the ids the
/// coordinator reported posted become applied. A failure reports no ids, so nothing loses its
/// selection and the same set can be retried unchanged.
enum ReviewPostingSelection {
    /// Findings the Post action may send: chosen by the reviewer and not already posted.
    static func eligible(_ findings: [PRRecommendation]) -> [PRRecommendation] {
        findings.filter { $0.isApproved && !$0.isApplied }
    }

    /// Apply the ids the coordinator actually posted. Only those become applied and lose their
    /// selection; every other finding — including one whose post failed — is left exactly as it
    /// was, so its selection survives for a retry.
    static func applying(postedIds: [UUID], to findings: [PRRecommendation]) -> [PRRecommendation] {
        let posted = Set(postedIds)
        guard !posted.isEmpty else { return findings }
        return findings.map { finding in
            guard posted.contains(finding.id) else { return finding }
            var updated = finding
            updated.isApplied = true
            updated.isApproved = false
            return updated
        }
    }
}

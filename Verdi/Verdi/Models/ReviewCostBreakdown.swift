import Foundation

/// What a review has cost: the review itself, then the finding checks (confirm or refute) and
/// the follow-up chats about findings, which spend on top of it.
struct ReviewCostBreakdown: Equatable {
    var review: ReviewUsage?
    var checks: ReviewUsage?
    /// Verification runs, each one provider invocation, re-runs included
    var checkRuns = 0
    var chats: ReviewUsage?
    var chatAnswers = 0

    var total: ReviewUsage? { Self.sum([review, checks, chats].compactMap { $0 }) }

    /// Whether anything was spent after the review itself
    var hasFollowUpCost: Bool { (checks?.costUSD ?? 0) > 0 || (chats?.costUSD ?? 0) > 0 }

    /// Checks come from the verification runs, which keep every run's usage, re-runs included.
    /// An investigation with no run record, saved before runs were recorded, adds its own usage.
    static func make(review: ReviewUsage?, verificationRuns: [VerificationRunRecord],
                     investigations: [FindingInvestigation], chats: [FindingChat]) -> Self {
        let covered = Set(verificationRuns.flatMap(\.findingIDs))
        let unrecorded = investigations.filter { !covered.contains($0.recommendationId) }.compactMap(\.usage)
        let runUsages = verificationRuns.compactMap(\.usage)
        return Self(
            review: review,
            checks: sum(runUsages + unrecorded),
            checkRuns: verificationRuns.count + unrecorded.count,
            chats: sum(chats.compactMap(\.usage)),
            chatAnswers: chats.reduce(0) { $0 + $1.answeredCount }
        )
    }

    private static func sum(_ usages: [ReviewUsage]) -> ReviewUsage? {
        guard let first = usages.first else { return nil }
        return usages.dropFirst().reduce(first, +)
    }
}

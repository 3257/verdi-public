import Foundation

/// The compact, shareable part of a completed review. It deliberately omits markdown, findings,
/// diffs, and investigation evidence so the ledger contains only review metadata and totals.
struct ReviewLedgerEntry: Codable, Identifiable, Sendable, Equatable {
    let id: UUID
    let prNumber: String
    let prTitle: String
    let repoPath: String
    let reviewedAt: Date
    let updatedAt: Date
    let tier: String?
    let providerType: PRReviewProviderType?
    let models: [String]
    let usage: ReviewUsage?
    let findingCount: Int
    let postedCount: Int
    let rejectedCount: Int
    let carriedCount: Int
    let verdict: String?
    let commitSha: String?

    /// Pure projection used by the mirror and tests; findingCount comes from parsing the local
    /// review file before writing, and only that integer crosses the mirror boundary.
    init(review: ReviewedPR, findingCount: Int, tier: String? = nil, providerType: PRReviewProviderType? = nil) {
        id = review.id
        prNumber = review.prNumber
        prTitle = review.prTitle
        repoPath = review.repoPath
        reviewedAt = review.reviewedAt
        updatedAt = review.lastUpdatedAt ?? review.reviewedAt
        self.tier = tier ?? review.reviewTier ?? review.effort?.configuredEffort
        self.providerType = providerType ?? review.providerType
        usage = review.usage
        models = review.usage?.models ?? Array(Set(review.effort?.agents.compactMap { $0.usage?.models }.flatMap { $0 } ?? [])).sorted()
        self.findingCount = max(0, findingCount)
        postedCount = review.postedRecommendationIds.count
        rejectedCount = review.rejectedRecommendationIds?.count ?? 0
        carriedCount = review.carriedRecommendationIds?.count ?? 0
        verdict = review.postedVerdict
        commitSha = review.commitSha
    }
}

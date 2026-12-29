import Foundation

/// A recommendation that was rejected by the user, stored for AI feedback
struct RejectedRecommendation: Codable, Identifiable, Sendable {
    let id: UUID
    let originalRecommendation: PRRecommendation
    let reason: String?           // Optional user explanation
    let rejectedAt: Date
    let prURL: String?            // Context for which PR
    var repoPath: String?         // Repository, when known; older entries have none
    /// The review the finding came from; older entries have none
    var reviewId: UUID?
    var deletedAt: Date?

    init(recommendation: PRRecommendation, reason: String? = nil, prURL: String? = nil, repoPath: String? = nil,
         reviewId: UUID? = nil) {
        self.id = UUID()
        self.originalRecommendation = recommendation
        self.reason = reason
        self.rejectedAt = Date()
        self.prURL = prURL
        self.repoPath = repoPath
        self.reviewId = reviewId
    }
}

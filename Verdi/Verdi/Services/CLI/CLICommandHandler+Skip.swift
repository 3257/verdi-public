import Foundation

/// What `verdi skip` records, through the path the review screen uses for a skipped finding
@MainActor
enum CLISkip {
    /// The reason review memory shows when `--reason` is not given
    static let defaultReason = "Skipped from the command line"

    /// Writes the rejection to the feedback history and to the review, as `SkipReason.record` does
    /// after a post, and deselects the finding in the review's open window so a later post skips it.
    static func record(_ finding: PRRecommendation, reason: String, review: ReviewedPR, store: ReviewedPRStore,
                       feedbackStore: FeedbackStore = .shared) {
        FindingDeletionHandler.recordRejection(
            finding, reason: reason,
            target: RejectionTarget(repoPath: review.repoPath, review: review, reviewStore: store),
            feedbackStore: feedbackStore)
        guard let workspace = ReviewWorkspaceRegistry.shared.loadedWorkspace(for: review.id),
              let index = workspace.findingState.recommendations.firstIndex(where: { $0.id == finding.id })
        else { return }
        workspace.findingState.recommendations[index].isApproved = false
    }
}

extension CLICommandHandler {
    /// `skip`: local only, so it needs neither the Settings switch nor `--confirm`; the review
    /// screen's Skip asks for neither. Every id is checked before the first finding is changed.
    func skip(_ request: CLIRequest) async -> CLIResponse {
        guard case .success(let names) = links(request), names.count == 1, let link = names.first else {
            if case .failure(let error) = links(request) { return .failure(error.message) }
            return .failure("Name one pull request")
        }
        guard let review = reviews(of: link).first else {
            return .failure("\(Self.name(link)) has no review in Verdi")
        }
        let chosen: [PRRecommendation]
        switch skippable(request.findingIds ?? [], from: await dependencies.findings(review), review: review) {
        case .success(let value): chosen = value
        case .failure(let error): return .failure(error.message)
        }
        let reason = request.reason.map { "Skipped: \($0)" } ?? CLISkip.defaultReason
        let before = Set(review.rejectedRecommendationIds ?? [])
        let (already, fresh) = (chosen.filter { before.contains($0.id.uuidString) },
                                chosen.filter { !before.contains($0.id.uuidString) })
        for finding in fresh { dependencies.posting.skipFinding(review, finding, reason) }
        var sentences: [String] = []
        if !fresh.isEmpty { sentences.append("Skipped \(Self.ids(fresh)) on \(Self.name(link)).") }
        if !already.isEmpty { sentences.append("Already skipped, nothing changed: \(Self.ids(already)).") }
        return CLIResponse(succeeded: true, message: sentences.joined(separator: " "))
    }

    /// The named findings, each once, or the first problem: an unknown or ambiguous id, or a posted finding
    private func skippable(_ ids: [String], from all: [PRRecommendation],
                           review: ReviewedPR) -> Result<[PRRecommendation], CLIResponseError> {
        let posted = Set(review.postedRecommendationIds)
        var chosen: [PRRecommendation] = []
        for id in ids {
            let found = all.filter { Self.matches($0, id: id) }
            guard found.count == 1, let finding = found.first else {
                return .failure(.init(found.isEmpty
                    ? "No finding '\(id)' in the latest review. Findings: \(all.isEmpty ? "none" : Self.ids(all))."
                    : "'\(id)' names more than one finding; give more characters."))
            }
            guard !(finding.isApplied || posted.contains(finding.id.uuidString)) else {
                return .failure(.init("Finding \(Self.shortId(finding.id)) was posted already and cannot be skipped"))
            }
            if !chosen.contains(where: { $0.id == finding.id }) { chosen.append(finding) }
        }
        return .success(chosen)
    }

    private static func ids(_ findings: [PRRecommendation]) -> String {
        findings.map { shortId($0.id) }.joined(separator: ", ")
    }
}

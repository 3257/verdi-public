import Foundation

/// ViewModel for adding new comments in the diff view
@MainActor
@Observable
final class DiffCommentViewModel {
    var isAddingComment = false
    var commentTargetLine: Int?
    var commentTargetFile: String?
    var draftCommentTitle = ""
    var draftCommentText = ""
    var draftCommentSeverity: RecommendationSeverity = .suggestion

    func startAddingComment(file: String, line: Int) {
        commentTargetFile = file
        commentTargetLine = line
        draftCommentTitle = ""
        draftCommentText = ""
        draftCommentSeverity = .suggestion
        isAddingComment = true
    }

    func cancelAddingComment() {
        isAddingComment = false
        commentTargetFile = nil
        commentTargetLine = nil
    }

    func createRecommendation() -> PRRecommendation? {
        guard let file = commentTargetFile,
              let line = commentTargetLine,
              !draftCommentTitle.isEmpty,
              !draftCommentText.isEmpty else { return nil }

        return PRRecommendation(
            file: file,
            line: line,
            type: .general,
            severity: draftCommentSeverity,
            confidence: .high,
            title: draftCommentTitle,
            comment: draftCommentText,
            isApproved: true,  // Auto-approve user's own comments
            isApplied: false
        )
    }
}

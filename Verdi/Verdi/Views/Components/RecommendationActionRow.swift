import SwiftUI

/// Edit, Save, Cancel and Delete for one finding, shared by the recommendation list and the
/// inline comments in the diff so the two views cannot drift apart again.
///
/// The host owns `isEditing` and `editedComment` because it decides where the editor is drawn;
/// this row owns the delete confirmation, which is the same question wherever it is asked.
struct RecommendationActionRow: View {
    let recommendation: PRRecommendation
    @Binding var isEditing: Bool
    @Binding var editedComment: String
    /// Commits the edited text. Editing is offered only when this is set.
    var onUpdateComment: ((String) -> Void)?
    /// Removes the finding, with the optional reason that feeds review memory.
    var onDelete: ((String?) -> Void)?
    /// Raised by the host to open the same confirmation the Delete button opens, so a keyboard
    /// delete and a clicked one ask the identical question. Lowered again as soon as it is read.
    var deleteRequest: Binding<Bool> = .constant(false)
    /// Off when the host draws its own Edit and Delete; Save, Cancel and the confirmation remain
    var showsIdleButtons = true

    @State private var showDeleteConfirmation = false
    @State private var deleteReason = ""

    private var canEdit: Bool { recommendation.canEditComment(hasEditHandler: onUpdateComment != nil) }
    private var canDelete: Bool { recommendation.canBeDeleted(hasDeleteHandler: onDelete != nil) }

    var body: some View {
        if canEdit || canDelete {
            HStack(spacing: 8) {
                if !isEditing && !showsIdleButtons {
                    // Holds the delete confirmation when nothing else is drawn
                    Color.clear.frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                } else if isEditing {
                    Button("Save") {
                        onUpdateComment?(editedComment)
                        isEditing = false
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("recommendation-save-\(recommendation.id.uuidString)")

                    Button("Cancel") {
                        isEditing = false
                        editedComment = recommendation.comment
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("recommendation-cancel-\(recommendation.id.uuidString)")
                } else if canEdit {
                    Button("Edit", systemImage: "pencil") {
                        editedComment = recommendation.comment
                        isEditing = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Edit the comment before posting")
                    .accessibilityIdentifier("recommendation-edit-\(recommendation.id.uuidString)")
                }

                Spacer(minLength: 0)

                if canDelete && (showsIdleButtons || isEditing) {
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        showDeleteConfirmation = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("recommendation-delete-\(recommendation.id.uuidString)")
                }
            }
            .font(AppTypography.font(.caption))
            .alert("Delete Recommendation", isPresented: $showDeleteConfirmation) {
                TextField("Why was this wrong? (optional)", text: $deleteReason)
                Button("Delete", role: .destructive) {
                    onDelete?(deleteReason.isEmpty ? nil : deleteReason)
                    deleteReason = ""
                }
                Button("Cancel", role: .cancel) { deleteReason = "" }
            } message: {
                Text("This feedback helps improve future AI reviews.")
            }
            .onChange(of: deleteRequest.wrappedValue) { _, requested in
                guard requested else { return }
                deleteRequest.wrappedValue = false
                if canDelete { showDeleteConfirmation = true }
            }
        }
    }
}

/// The comment editor used while a finding is being edited, in the list and in the diff.
struct RecommendationCommentEditor: View {
    let recommendation: PRRecommendation
    @Binding var text: String

    var body: some View {
        TextEditor(text: $text)
            .font(AppTypography.font(.caption))
            .frame(minHeight: 80)
            .scrollContentBackground(.hidden)
            .background(Color.secondary.opacity(0.1))
            .clipShape(.rect(cornerRadius: AppCornerRadius.compact))
            .overlay(
                RoundedRectangle(cornerRadius: AppCornerRadius.compact, style: .continuous)
                    .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
            )
            .accessibilityLabel("Edit comment: \(recommendation.title)")
            .accessibilityIdentifier("recommendation-editor-\(recommendation.id.uuidString)")
    }
}

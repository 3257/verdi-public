import SwiftUI

/// Compact form for adding a new comment in the diff view
struct CommentEntryView: View {
    @Environment(\.severityScheme) private var severityScheme
    @Bindable var viewModel: DiffCommentViewModel
    var onSave: (PRRecommendation) -> Void
    var onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack {
                Image(systemName: "plus.bubble.fill")
                    .foregroundStyle(Color.appPrimary)
                Text("Add Comment")
                    .font(AppTypography.font(.callout))
                    .fontWeight(.medium)
                Spacer()
                if let line = viewModel.commentTargetLine {
                    Text("Line \(line)")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(.secondary)
                }
            }

            // Title field
            TextField("Title", text: $viewModel.draftCommentTitle)
                .textFieldStyle(.roundedBorder)

            // Comment body
            TextEditor(text: $viewModel.draftCommentText)
                .font(AppTypography.font(.callout))
                .frame(minHeight: 60, maxHeight: 120)
                .clipShape(.rect(cornerRadius: AppCornerRadius.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous)
                        .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
                )

            // Severity picker and buttons
            HStack {
                Picker("Severity", selection: $viewModel.draftCommentSeverity) {
                    ForEach(severityScheme.levels, id: \.self) { severity in
                        Label(severityScheme.label(for: severity).capitalized, systemImage: severity.icon)
                            .tag(severity)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 180)
                .accessibilityIdentifier("diff-comment-severity-picker")

                Spacer()

                Button("Cancel") {
                    onCancel()
                }
                .buttonStyle(.bordered)

                Button("Add") {
                    if let recommendation = viewModel.createRecommendation() {
                        onSave(recommendation)
                    }
                }
                .buttonStyle(.consistentPrimary)
                .disabled(viewModel.draftCommentTitle.isEmpty || viewModel.draftCommentText.isEmpty)
            }
        }
        .padding(12)
        .background(Color.appPrimary.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                .stroke(Color.appPrimary.opacity(0.3), lineWidth: 1)
        )
        .padding(.vertical, 4)
        .padding(.trailing, 12)
    }
}

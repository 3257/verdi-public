import AppKit
import SwiftUI

/// Inline comment view for displaying recommendations in the diff view
struct InlineCommentView: View {
    let recommendation: PRRecommendation
    /// The repository's word for each severity, as the findings list and posted comments use it
    @Environment(\.severityScheme) private var severityScheme
    /// Optional callback to toggle approval state. When nil, the view is read-only.
    var onToggleApproval: ((Bool) -> Void)?
    /// Optional callback to update comment text
    var onUpdateComment: ((String) -> Void)?
    /// Optional callback to delete the recommendation (with optional reason for AI feedback)
    var onDelete: ((String?) -> Void)?
    /// When true, always shows full content without collapse controls (for popover use)
    var alwaysExpanded: Bool = false
    /// The compact diff layout: title, type and actions on one line, the comment below
    var isCompact = false

    // Investigation, so a finding offers the same actions here as in the recommendation list.
    /// The saved verdict for this finding, when it has been investigated
    var investigation: FindingInvestigation?
    /// Live progress while an investigation runs
    var progress: InvestigationProgress?
    /// Whether the original reviewer's session can be resumed
    var canResume: Bool = false
    /// Starts an investigation; `true` resumes the reviewer's session. Nil hides the controls.
    var onInvestigate: ((Bool) -> Void)?
    var onStopInvestigation: (() -> Void)?
    var onApplySuggestion: ((DiffSuggestion) -> Void)?
    var onAppendToComment: ((String) -> Void)?
    /// Opens the follow-up chat about this finding; nil hides Ask
    var onAsk: (() -> Void)?

    @AppStorage(LayoutOptions.findingActionsKey) private var actionsLayout = FindingActionsLayout.classic
    @State private var isExpanded = true
    @State private var isEditing = false
    @State private var deleteRequested = false

    /// Editing is possible until the comment is posted, when a handler is wired
    private var canEdit: Bool { recommendation.canEditComment(hasEditHandler: onUpdateComment != nil) }

    private func beginEditing() {
        guard canEdit else { return }
        editedComment = recommendation.comment
        isEditing = true
    }
    @State private var editedComment = ""

    /// Whether this view allows selection (checkbox shown)
    private var isSelectable: Bool { onToggleApproval != nil }

    var body: some View {
        // A layout built from the action catalog draws the same card in either diff layout
        if isCompact || actionsLayout != .classic {
            compactBody
        } else {
            classicBody
        }
    }

    private var compactBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if isSelectable {
                    Button {
                        if !recommendation.isApplied {
                            onToggleApproval?(!recommendation.isApproved)
                        }
                    } label: {
                        Image(systemName: checkboxImage)
                            .foregroundStyle(checkboxColor)
                            .font(AppTypography.font(.callout))
                    }
                    .buttonStyle(.plain)
                    .disabled(recommendation.isApplied)
                    .accessibilityLabel(recommendation.isApproved ? "Deselect finding" : "Select finding")
                }
                Image(systemName: recommendation.severity.icon)
                    .foregroundStyle(severityColor)
                    .font(AppTypography.font(.callout))
                    .accessibilityHidden(true)
                severityWord
                Text(recommendation.title)
                    .font(AppTypography.font(.callout))
                    .fontWeight(.medium)
                    .textSelection(.enabled)
                Text(recommendation.type.rawValue.capitalized)
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if recommendation.isApplied {
                    Label("Posted", systemImage: "checkmark.circle.fill")
                        .font(AppTypography.font(.caption2))
                        .foregroundStyle(Color.appSuccess)
                }
                headerActions
            }

            if isEditing && !recommendation.isApplied {
                RecommendationCommentEditor(recommendation: recommendation, text: $editedComment)
            } else {
                commentText
            }

            if actionsLayout == .bar, !isEditing {
                FindingActionBar(set: actionSet, actions: [.investigate, .ask, .edit, .delete])
            }

            if onInvestigate != nil {
                InvestigationPanel(
                    findingTitle: recommendation.title,
                    investigation: investigation,
                    progress: progress,
                    canResume: canResume,
                    hasSuggestion: recommendation.postableSuggestion != nil,
                    isAttached: recommendation.comment.contains("**Investigation ("),
                    showsStartButtons: false,
                    onInvestigate: onInvestigate,
                    onStop: onStopInvestigation,
                    onApplySuggestion: onApplySuggestion,
                    onAppendToComment: onAppendToComment
                )
            }

            // Save and Cancel while editing, and the delete confirmation the header's Delete opens
            RecommendationActionRow(
                recommendation: recommendation,
                isEditing: $isEditing,
                editedComment: $editedComment,
                onUpdateComment: onUpdateComment,
                onDelete: onDelete,
                deleteRequest: $deleteRequested,
                showsIdleButtons: false
            )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(severityColor.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                .stroke(severityColor.opacity(0.3), lineWidth: 1)
        )
        .padding(.vertical, 4)
        .padding(.trailing, 12)
    }

    /// What this finding can do here; Open in Diff is left out, since the diff is where it is
    private var actionSet: FindingActionSet {
        var set = FindingActionSet(hasInvestigation: investigation != nil)
        if let onInvestigate, progress?.isRunning != true {
            if investigation == nil || actionsLayout == .agentMenu { set[.investigate] = { onInvestigate(false) } }
            if canResume { set[.resumeReviewer] = { onInvestigate(true) } }
        }
        if let onAsk { set[.ask] = onAsk }
        if canEdit { set[.edit] = { beginEditing() } }
        if recommendation.canBeDeleted(hasDeleteHandler: onDelete != nil) {
            set[.delete] = { deleteRequested = true }
        }
        return set
    }

    @ViewBuilder
    private var headerActions: some View {
        switch actionsLayout {
        case .classic: compactActions
        case .bar: EmptyView()
        case .strip: FindingActionStrip(set: isEditing ? FindingActionSet() : actionSet)
        case .agentMenu: FindingAgentMenuStrip(set: isEditing ? FindingActionSet() : actionSet)
        }
    }

    private var compactActions: some View {
        HStack(spacing: 4) {
            if let onInvestigate, investigation == nil, progress?.isRunning != true {
                ExpandableIconButton("Investigate (cheaper)", systemImage: "magnifyingglass",
                                     accessibilityIdentifier: "inline-investigate-\(recommendation.id.uuidString)") {
                    onInvestigate(false)
                }
                .help("Fresh agent with the saved review context and the checkout. Typically well under a dollar.")
                if canResume {
                    ExpandableIconButton("Resume reviewer (more expensive)", systemImage: "arrow.uturn.backward") {
                        onInvestigate(true)
                    }
                    .help("Continues the original reviewer's session, which re-sends the whole review transcript.")
                }
            }
            if let onAsk, !isEditing {
                ExpandableIconButton(FindingAction.ask.title, systemImage: FindingAction.ask.systemImage,
                                     accessibilityIdentifier: "inline-ask-\(recommendation.id.uuidString)",
                                     action: onAsk)
                    .help(FindingAction.ask.help)
            }
            if canEdit && !isEditing {
                ExpandableIconButton("Edit", systemImage: "pencil",
                                     accessibilityIdentifier: "recommendation-edit-\(recommendation.id.uuidString)") {
                    beginEditing()
                }
            }
            if recommendation.canBeDeleted(hasDeleteHandler: onDelete != nil) && !isEditing {
                ExpandableIconButton("Delete", systemImage: "trash", role: .destructive,
                                     accessibilityIdentifier: "recommendation-delete-\(recommendation.id.uuidString)") {
                    deleteRequested = true
                }
            }
        }
        .fixedSize()
    }

    private var commentText: some View {
        Text(recommendation.comment)
            .font(AppTypography.font(.callout))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
            .contextMenu {
                if canEdit {
                    Button("Edit comment", systemImage: "pencil") { beginEditing() }
                }
                Button("Copy comment", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(recommendation.comment, forType: .string)
                }
            }
    }

    private var classicBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Comment header with severity indicator
            HStack(spacing: 8) {
                // Checkbox (only when selectable)
                if isSelectable {
                    Button {
                        if !recommendation.isApplied {
                            onToggleApproval?(!recommendation.isApproved)
                        }
                    } label: {
                        Image(systemName: checkboxImage)
                            .foregroundStyle(checkboxColor)
                            .font(AppTypography.font(.callout))
                    }
                    .buttonStyle(.plain)
                    .disabled(recommendation.isApplied)
                }

                // Header content - collapsible or always expanded
                if alwaysExpanded {
                    // Always expanded mode: full content visible, no collapse controls
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            // Severity icon and word
                            Image(systemName: recommendation.severity.icon)
                                .foregroundStyle(severityColor)
                                .font(AppTypography.font(.callout))
                                .accessibilityHidden(true)
                            severityWord

                            // Type badge
                            Text(recommendation.type.rawValue.capitalized)
                                .font(AppTypography.font(.caption2))
                                .fontWeight(.medium)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(severityColor.opacity(0.15))
                                .foregroundStyle(severityColor)
                                .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.compact, style: .continuous))

                            Spacer()

                            // Applied badge
                            if recommendation.isApplied {
                                Label("Posted", systemImage: "checkmark.circle.fill")
                                    .font(AppTypography.font(.caption2))
                                    .foregroundStyle(Color.appSuccess)
                            }
                        }

                        // Title on its own line for full visibility
                        Text(recommendation.title)
                            .font(AppTypography.font(.callout))
                            .fontWeight(.medium)
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                    }
                } else {
                    // Collapsible mode with expand/collapse button
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 8) {
                            // Severity icon and word
                            Image(systemName: recommendation.severity.icon)
                                .foregroundStyle(severityColor)
                                .font(AppTypography.font(.callout))
                                .accessibilityHidden(true)
                            severityWord

                            // Type badge
                            Text(recommendation.type.rawValue.capitalized)
                                .font(AppTypography.font(.caption2))
                                .fontWeight(.medium)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(severityColor.opacity(0.15))
                                .foregroundStyle(severityColor)
                                .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.compact, style: .continuous))

                            // Title
                            Text(recommendation.title)
                                .font(AppTypography.font(.callout))
                                .fontWeight(.medium)
                                .foregroundStyle(.primary)
                                .lineLimit(isExpanded ? nil : 1)
                                .textSelection(.enabled)

                            Spacer()

                            // Expand/collapse indicator
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(AppTypography.font(.caption))
                                .foregroundStyle(.secondary)

                            // Applied badge
                            if recommendation.isApplied {
                                Label("Posted", systemImage: "checkmark.circle.fill")
                                    .font(AppTypography.font(.caption2))
                                    .foregroundStyle(Color.appSuccess)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            // Expanded content
            if alwaysExpanded || isExpanded {
                Divider()
                    .padding(.horizontal, 12)

                if isEditing && !recommendation.isApplied {
                    RecommendationCommentEditor(recommendation: recommendation, text: $editedComment)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                } else {
                    Text(recommendation.comment)
                        .font(AppTypography.font(.callout))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .contentShape(.rect)
                        // Double-tap competes with text selection; kept for habit, the button and menu below are reliable
                        .onTapGesture(count: 2) { beginEditing() }
                        .contextMenu {
                            if canEdit {
                                Button("Edit comment", systemImage: "pencil") { beginEditing() }
                            }
                            Button("Copy comment", systemImage: "doc.on.doc") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(recommendation.comment, forType: .string)
                            }
                        }
                }

                // Investigate, progress and verdict, the same panel the recommendation list shows
                if onInvestigate != nil {
                    InvestigationPanel(
                        findingTitle: recommendation.title,
                        investigation: investigation,
                        progress: progress,
                        canResume: canResume,
                        hasSuggestion: recommendation.postableSuggestion != nil,
                        isAttached: recommendation.comment.contains("**Investigation ("),
                        onInvestigate: onInvestigate,
                        onStop: onStopInvestigation,
                        onApplySuggestion: onApplySuggestion,
                        onAppendToComment: onAppendToComment
                    )
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
                }

                RecommendationActionRow(
                    recommendation: recommendation,
                    isEditing: $isEditing,
                    editedComment: $editedComment,
                    onUpdateComment: onUpdateComment,
                    onDelete: onDelete
                )
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
        }
        .background(severityColor.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
                .stroke(severityColor.opacity(0.3), lineWidth: 1)
        )
        .padding(.vertical, 4)
        .padding(.trailing, 12)
    }

    /// The severity in the repository's words; the icon alone said it only by colour and shape
    private var severityWord: some View {
        Text(severityScheme.heading(for: recommendation.severity))
            .font(AppTypography.font(.caption).weight(.semibold))
            .foregroundStyle(severityColor)
            .accessibilityLabel("Severity \(severityScheme.heading(for: recommendation.severity))")
    }

    private var severityColor: Color {
        switch recommendation.severity {
        case .critical: return Color.appError
        case .warning: return Color.appAccent
        case .suggestion: return .appPrimary
        case .nitpick: return .gray
        }
    }

    private var checkboxImage: String {
        if recommendation.isApplied {
            return "checkmark.circle.fill"
        } else if recommendation.isApproved {
            return "checkmark.square.fill"
        } else {
            return "square"
        }
    }

    private var checkboxColor: Color {
        if recommendation.isApplied {
            return Color.appSuccess
        } else if recommendation.isApproved {
            return Color.appAction
        } else {
            return .secondary
        }
    }
}

/// Compact inline comment badge (for minimal display)
struct InlineCommentBadge: View {
    let recommendation: PRRecommendation

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: recommendation.severity.icon)
                .font(AppTypography.font(.caption2))
            Text(recommendation.title)
                .font(AppTypography.font(.caption2))
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(severityColor.opacity(0.15))
        .foregroundStyle(severityColor)
        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.compact, style: .continuous))
    }

    private var severityColor: Color {
        switch recommendation.severity {
        case .critical: return Color.appError
        case .warning: return Color.appAccent
        case .suggestion: return .appPrimary
        case .nitpick: return .gray
        }
    }
}

// MARK: - Review repository in the environment

private struct ReviewRepoPathKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    /// Repository of the review being shown, so rejections made deep in the diff view know where they belong
    var reviewRepoPath: String? {
        get { self[ReviewRepoPathKey.self] }
        set { self[ReviewRepoPathKey.self] = newValue }
    }

    /// Severity words of the repository being shown (chips, pickers, posted comments)
    var severityScheme: SeverityScheme {
        get { self[SeveritySchemeKey.self] }
        set { self[SeveritySchemeKey.self] = newValue }
    }
}

private struct SeveritySchemeKey: EnvironmentKey {
    static let defaultValue: SeverityScheme = .standard
}

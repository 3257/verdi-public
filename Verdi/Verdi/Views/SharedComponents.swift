import SwiftUI
import AppKit
import SessionReplayKit

/// A quiet placeholder that occupies the available panel without a separate card background.
struct AppEmptyState: View {
    let title: String
    let systemImage: String
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(AppTypography.font(.largeTitle))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title)
                .font(AppTypography.font(.title3).weight(.semibold))
                .foregroundStyle(Color.appText)
            Text(message)
                .font(AppTypography.font(.callout))
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        // A bounded width, not a maximum: AppKit measures a split-view column at zero width,
        // and text allowed to grow vertically there reports over a thousand points, which the
        // split view then enforces as the column's minimum height and the window clips.
        .frame(width: 360)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// A noninteractive loading state, shared by expanded and collapsed query controls.
struct AppLoadingStatus: View {
    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("Loading…")
                .font(AppTypography.font(.callout))
        }
        .foregroundStyle(Color.appAction)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.appQuietFill, in: .rect(cornerRadius: AppCornerRadius.control, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading pull requests")
        .accessibilityIdentifier("loading-status")
    }
}

// MARK: - Consistent Button Style

/// Button content wrapper that tracks hover state
struct HoverableButtonContent<Label: View>: View {
    @Environment(\.isEnabled) private var isEnabled
    let label: Label
    let isPrimary: Bool
    let isPressed: Bool

    @State private var isHovered = false

    var body: some View {
        label
            .font(AppTypography.font(.callout).weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(backgroundColor)
            .foregroundStyle(foregroundColor)
            .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous)
                    .stroke(borderColor, lineWidth: 1)
            )
            .onHover { hovering in
                withAnimation(.easeInOut(duration: 0.15)) {
                    isHovered = hovering
                }
            }
            .scaleEffect(isPressed ? 0.98 : 1.0)
            .animation(.easeInOut(duration: 0.1), value: isPressed)
            .opacity(isEnabled || isPrimary ? 1 : 0.45)
    }

    private var backgroundColor: Color {
        // A dimmed primary button put a pale label on a pale fill, which could not be read in
        // light mode. Disabled, it takes the quiet look and keeps a legible label.
        if isPrimary && !isEnabled { return .appQuietHoverFill }
        if isPrimary {
            return isPressed ? Color.appAction.opacity(0.72) : (isHovered ? Color.appAction.opacity(0.86) : Color.appAction)
        } else {
            return isPressed ? Color.secondary.opacity(0.25) : (isHovered ? .appQuietHoverFill : .appQuietFill)
        }
    }

    private var foregroundColor: Color {
        if isPrimary && !isEnabled { return .secondary }
        return isPrimary ? AppPalette.current.onAction : .primary
    }

    private var borderColor: Color {
        if isPrimary {
            return .clear
        } else {
            return isPressed ? Color.secondary.opacity(0.4) : (isHovered ? Color.secondary.opacity(0.35) : Color.secondary.opacity(0.15))
        }
    }
}

/// Button style with shared control radius, height, and hover effects
struct ConsistentButtonStyle: ButtonStyle {
    var isPrimary: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        HoverableButtonContent(
            label: configuration.label,
            isPrimary: isPrimary,
            isPressed: configuration.isPressed
        )
    }
}

extension ButtonStyle where Self == ConsistentButtonStyle {
    static var consistent: ConsistentButtonStyle { ConsistentButtonStyle() }
    static var consistentPrimary: ConsistentButtonStyle { ConsistentButtonStyle(isPrimary: true) }
}

// MARK: - Semantic status treatment

/// Meanings shared by badges, filters and notices. Screens choose a meaning, not a local colour.
@MainActor
enum AppStatusTone {
    case action, progress, success, warning, destructive, neutral
    /// GitHub discussion: comments from people, never Verdi's findings
    case discussion

    var foreground: Color {
        switch self {
        case .action: Color.appAction
        // Work that runs is not a warning. In the warning colour, which is coral in the
        // original palette, "Cloning…" read as a failure beside the real error badge.
        case .progress: .primary
        case .warning: Color.appWarning
        case .success: Color.appSuccess
        case .destructive: Color.appError
        case .neutral: .secondary
        case .discussion: Color.appRepository
        }
    }

    var fill: Color {
        switch self {
        case .action: .appActionFill
        case .progress: .appQuietHoverFill
        case .warning: .appWarningFill
        case .success: .appSuccessFill
        case .destructive: .appDestructiveFill
        case .neutral: .appQuietFill
        case .discussion: Color.appRepository.opacity(0.12)
        }
    }
}

/// A compact semantic label for states that need to be scanned in a dense list.
struct AppStatusBadge: View {
    let label: String
    var systemImage: String? = nil
    var tone: AppStatusTone = .neutral
    var monospaced = false
    /// Fills part of a variable symbol, such as the bars of a confidence level
    var symbolLevel: Double?

    /// Increased on a selected list row. The selection colour is the system's, not the palette's,
    /// so a tone's own colours can vanish on it; white on a white tint stays readable on any.
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage, variableValue: symbolLevel)
            }
            Text(label)
        }
        .font(monospaced ? .appCodeMetadata.weight(.semibold) : .appFinePrint.weight(.medium))
        .foregroundStyle(prominence == .increased ? AnyShapeStyle(.white) : AnyShapeStyle(tone.foreground))
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(prominence == .increased ? AnyShapeStyle(.white.opacity(0.22)) : AnyShapeStyle(tone.fill))
        .clipShape(.rect(cornerRadius: AppCornerRadius.compact, style: .continuous))
    }
}

/// A compact selectable filter. The selected state is carried by the semantic tone; unselected
/// filters remain deliberately quiet so the active constraints are obvious at a glance.
struct AppFilterToggleChip: View {
    let label: String
    var systemImage: String? = nil
    var tone: AppStatusTone = .neutral
    let isSelected: Bool
    var accessibilityIdentifier: String? = nil
    let action: () -> Void

    @ViewBuilder
    var body: some View {
        let button = Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                }
                Text(label)
                    .lineLimit(1)
            }
            .font(.appMetadata.weight(.medium))
            .fixedSize(horizontal: true, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(isSelected ? tone.fill : Color.appQuietFill)
            .foregroundStyle(isSelected ? tone.foreground : .secondary)
            .clipShape(.rect(cornerRadius: AppCornerRadius.compact, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppCornerRadius.compact, style: .continuous)
                    // A faint outline left the selected chip hard to tell from the others
                    .stroke(isSelected ? tone.foreground.opacity(0.6) : .clear, lineWidth: 1)
            )
        }
        if let accessibilityIdentifier {
            button
                .buttonStyle(.plain)
                .accessibilityIdentifier(accessibilityIdentifier)
                .accessibilityValue(isSelected ? "Selected" : "Not selected")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
        } else {
            button
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }
}

/// Equal-width segmented selection used for compact, frequently changed filters.
/// Native segmented controls size segments by label, which makes the control jump when the
/// selected label changes; this keeps the hit targets and overall frame stable.
struct AppSegmentedControl<Option: Hashable & Identifiable>: View {
    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String
    /// Names each segment for automation, as "<prefix>-segment-<label>". Without it the segments
    /// inherit whatever identifier an ancestor carries, which makes them indistinguishable.
    var accessibilityPrefix: String? = nil

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options) { option in
                Button {
                    selection = option
                } label: {
                    Text(label(option))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(option == selection ? AppPalette.current.onAction : .primary)
                .background(option == selection ? Color.appAction : Color.appQuietFill)
                .accessibilityAddTraits(option == selection ? .isSelected : [])
                // Each segment carries its own name and state. A label applied by the caller to
                // the whole control otherwise propagates down and replaces every segment label.
                .accessibilityLabel(label(option))
                .accessibilityValue(option == selection ? "Selected" : "Not selected")
                .accessibilityIdentifier(segmentIdentifier(for: option))
            }
        }
        // Keep the container a grouping element so the segments stay individually addressable.
        .accessibilityElement(children: .contain)
        .clipShape(.rect(cornerRadius: AppCornerRadius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous)
                .stroke(Color.secondary.opacity(0.12), lineWidth: 1)
        }
    }

    /// Stable per-segment identifier, or an empty string when the caller named no prefix.
    private func segmentIdentifier(for option: Option) -> String {
        guard let accessibilityPrefix else { return "" }
        return "\(accessibilityPrefix)-segment-\(label(option))"
    }
}

/// A width-safe outcome notice. Failure detail sits below actions, so long command text cannot
/// force a three-column review window wider than the display.
struct AppNotice: View {
    let title: String
    var message: String? = nil
    let tone: AppStatusTone
    var onCopy: (() -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    private var icon: String {
        switch tone {
        case .action: "info.circle.fill"
        case .progress: "clock.fill"
        case .success: "checkmark.circle.fill"
        case .warning, .destructive: "exclamationmark.triangle.fill"
        case .neutral: "info.circle"
        case .discussion: "bubble.left.and.text.bubble.right"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: icon)
                    .foregroundStyle(tone.foreground)
                Text(title)
                    .font(.appMetadata.bold())
                    .foregroundStyle(tone.foreground)
                Spacer(minLength: 0)
                if let onCopy {
                    Button("Copy details", action: onCopy)
                        .font(.appMetadata)
                }
                if let onDismiss {
                    Button("Dismiss", action: onDismiss)
                        .font(.appMetadata)
                }
            }
            if let message, !message.isEmpty {
                Text(message)
                    .font(.appMetadata)
                    .foregroundStyle(tone.foreground)
                    .textSelection(.enabled)
                    .lineLimit(8)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(tone.fill)
        .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous))
    }
}

// MARK: - Reviewed Button Style

/// Button style for "Reviewed" button that matches the ReviewedBadge styling (green background with hover)
struct ReviewedButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ReviewedButtonContent(
            label: configuration.label,
            isPressed: configuration.isPressed
        )
    }
}

/// Content wrapper for reviewed button with hover tracking
private struct ReviewedButtonContent<Label: View>: View {
    let label: Label
    let isPressed: Bool

    @State private var isHovered = false

    var body: some View {
        label
            .font(AppTypography.font(.callout).weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(backgroundColor)
            .foregroundStyle(Color.appSuccess)
            .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous))
            .onHover { hovering in
                withAnimation(.easeInOut(duration: 0.15)) {
                    isHovered = hovering
                }
            }
            .scaleEffect(isPressed ? 0.98 : 1.0)
            .animation(.easeInOut(duration: 0.1), value: isPressed)
    }

    private var backgroundColor: Color {
        isPressed ? Color.appSuccess.opacity(0.32) : (isHovered ? Color.appSuccess.opacity(0.26) : .appSuccessFill)
    }
}

// MARK: - Expandable Icon Button

/// The look every expandable control shares: an icon that grows its label on hover, in a quiet,
/// prominent or destructive capsule. A button and a menu that both start a review must look the
/// same, so the chrome lives here rather than in either of them.
struct ExpandableControlLabel: View {
    let icon: String
    let label: String
    var isHovered = false
    var isPressed = false
    var isPrimary = false
    var isDestructive = false
    /// Drawn after the label when the control opens a menu rather than acting at once
    var showsMenuIndicator = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(AppTypography.font(.callout).weight(.medium))
                .frame(width: 18, height: 18)

            if isHovered {
                Text(label)
                    .font(AppTypography.font(.callout).weight(.medium))
                    .lineLimit(1)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .move(edge: .leading)),
                        removal: .opacity
                    ))
            }

            if showsMenuIndicator {
                Image(systemName: "chevron.down")
                    .font(AppTypography.font(.caption2).weight(.semibold))
                    .opacity(0.7)
            }
        }
        .padding(.horizontal, isHovered ? 12 : 10)
        .padding(.vertical, 6)
        .background(backgroundColor)
        .foregroundStyle(foregroundColor)
        .clipShape(.rect(cornerRadius: AppCornerRadius.control, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous)
                .stroke(borderColor, lineWidth: 1)
        )
    }

    private var backgroundColor: Color {
        if isPrimary {
            isPressed ? Color.appAction.opacity(0.72) : (isHovered ? Color.appAction.opacity(0.86) : Color.appAction)
        } else if isDestructive {
            isPressed ? Color.appError.opacity(0.25) : (isHovered ? Color.appError.opacity(0.18) : .appDestructiveFill)
        } else {
            isPressed ? Color.secondary.opacity(0.25) : (isHovered ? .appQuietHoverFill : .appQuietFill)
        }
    }

    private var foregroundColor: Color {
        if isPrimary {
            AppPalette.current.onAction
        } else if isDestructive {
            Color.appError
        } else {
            .primary
        }
    }

    private var borderColor: Color {
        if isPrimary {
            .clear
        } else if isDestructive {
            isPressed ? Color.appError.opacity(0.4) : (isHovered ? Color.appError.opacity(0.35) : Color.appError.opacity(0.15))
        } else {
            isPressed ? Color.secondary.opacity(0.4) : (isHovered ? Color.secondary.opacity(0.35) : Color.secondary.opacity(0.15))
        }
    }
}

/// A button that shows only an icon, expanding to show text on hover
struct ExpandableIconButton: View {
    let icon: String
    let label: String
    let isPrimary: Bool
    let isDestructive: Bool
    let accessibilityIdentifier: String?
    /// Shows the label without a hover, for a place with room where the icon alone does not
    /// say what the button does
    let showsLabel: Bool
    let action: () -> Void

    @State private var isHovered = false
    @State private var isPressed = false

    init(
        _ label: String,
        systemImage: String,
        isPrimary: Bool = false,
        role: ButtonRole? = nil,
        accessibilityIdentifier: String? = nil,
        showsLabel: Bool = false,
        action: @escaping () -> Void
    ) {
        self.label = label
        self.showsLabel = showsLabel
        self.icon = systemImage
        self.isPrimary = isPrimary
        self.isDestructive = role == .destructive
        self.accessibilityIdentifier = accessibilityIdentifier
        self.action = action
    }

    @ViewBuilder
    var body: some View {
        if let accessibilityIdentifier {
            button.accessibilityIdentifier(accessibilityIdentifier)
        } else {
            button
        }
    }

    private var button: some View {
        Button(action: action) {
            ExpandableControlLabel(icon: icon, label: label, isHovered: isHovered || showsLabel, isPressed: isPressed,
                                   isPrimary: isPrimary, isDestructive: isDestructive)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.2)) {
                isHovered = hovering
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in isPressed = true }
                .onEnded { _ in isPressed = false }
        )
        .scaleEffect(isPressed ? 0.98 : 1.0)
        .animation(.easeInOut(duration: 0.1), value: isPressed)
    }

}

/// Expandable icon button with green "reviewed" styling
struct ExpandableReviewedButton: View {
    let icon: String
    let label: String
    let action: () -> Void

    @State private var isHovered = false
    @State private var isPressed = false

    init(_ label: String, systemImage: String, action: @escaping () -> Void) {
        self.label = label
        self.icon = systemImage
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(AppTypography.font(.callout).weight(.medium))

                if isHovered {
                    Text(label)
                        .font(AppTypography.font(.callout).weight(.medium))
                        .lineLimit(1)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .move(edge: .leading)),
                            removal: .opacity
                        ))
                }
            }
            .padding(.horizontal, isHovered ? 12 : 10)
            .padding(.vertical, 6)
            .background(backgroundColor)
            .foregroundStyle(Color.appSuccess)
            .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.2)) {
                isHovered = hovering
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in isPressed = true }
                .onEnded { _ in isPressed = false }
        )
        .scaleEffect(isPressed ? 0.98 : 1.0)
        .animation(.easeInOut(duration: 0.1), value: isPressed)
    }

    private var backgroundColor: Color {
        isPressed ? Color.appSuccess.opacity(0.32) : (isHovered ? Color.appSuccess.opacity(0.26) : .appSuccessFill)
    }
}

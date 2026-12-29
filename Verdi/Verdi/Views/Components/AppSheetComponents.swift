import SwiftUI

enum AppSpacing {
    static let compact: CGFloat = 4
    static let control: CGFloat = 8
    static let section: CGFloat = 12
    static let pane: CGFloat = 16
}

/// Non-scrolling header. Actions stay reachable above long content.
struct AppSheetHeader<Actions: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(alignment: .top, spacing: AppSpacing.section) {
            VStack(alignment: .leading, spacing: AppSpacing.compact) {
                Text(title).font(AppTypography.font(.headline)).accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle).font(AppTypography.font(.caption)).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: AppSpacing.control)
            HStack(spacing: AppSpacing.control, content: actions).fixedSize()
        }
        .padding(AppSpacing.pane)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.appControlBackground)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet-header")
    }
}

struct AppSheetBody<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppSpacing.section, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(AppSpacing.pane)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("sheet-scroll-content")
    }
}

struct AppSheetFooter<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.control, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(AppSpacing.pane)
            .background(Color.appControlBackground)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("sheet-footer")
    }
}

struct AppMessageBanner: View {
    let message: String
    var tone: AppStatusTone = .warning
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.control) {
            Label {
                SettingsSearchableText(message).foregroundStyle(.primary)
            } icon: {
                Image(systemName: tone == .destructive ? "exclamationmark.triangle.fill" : "info.circle")
                    .foregroundStyle(tone.foreground)
            }
                .font(AppTypography.font(.callout))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(.bordered).controlSize(.small)
            }
        }
        .padding(AppSpacing.section)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tone.fill)
        .clipShape(.rect(cornerRadius: AppCornerRadius.card))
        .accessibilityIdentifier("operation-message")
    }
}

enum AppOperationState: Equatable, Sendable {
    case running(String), completed(String), failed(String), cancelled
    var label: String {
        switch self {
        case .running(let label), .completed(let label), .failed(let label): label
        case .cancelled: "Stopped"
        }
    }
    var isRunning: Bool { if case .running = self { true } else { false } }
    var symbol: String {
        switch self {
        case .running: "hourglass"
        case .completed: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .cancelled: "stop.circle"
        }
    }
    @MainActor var tone: AppStatusTone {
        switch self {
        case .running: .progress
        case .completed: .success
        case .failed: .destructive
        case .cancelled: .neutral
        }
    }
}

struct AppOperationStatusView: View {
    let state: AppOperationState
    var body: some View {
        HStack(spacing: AppSpacing.control) {
            if state.isRunning { ProgressView().controlSize(.small) }
            AppStatusBadge(label: state.label, systemImage: state.isRunning ? nil : state.symbol, tone: state.tone)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("operation-status")
    }
}

struct AppLoadingStateView: View {
    let label: String
    var body: some View {
        ProgressView(label)
            .font(AppTypography.font(.callout))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("content-loading")
    }
}

@MainActor extension ReviewInProgress {
    var operationState: AppOperationState {
        if wasStopped { return .cancelled }
        if error != nil { return .failed("Failed") }
        return isComplete ? .completed("Complete") : .running("Reviewing")
    }
}

@MainActor extension InvestigationProgress {
    var operationState: AppOperationState {
        if wasStopped { return .cancelled }
        if let error { return .failed(error) }
        return isRunning ? .running(status) : .completed(status)
    }
}

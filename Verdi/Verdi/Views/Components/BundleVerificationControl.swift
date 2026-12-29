import SwiftUI

/// Keep the same native button mounted when starting a bundle. Removing an active
/// gesture-bearing control during its action can destabilize the surrounding split view.
struct BundleVerificationControl: View {
    var progress: InvestigationProgress?
    let selectedCount: Int
    let hasOtherVerification: Bool
    let isPosting: Bool
    let onVerify: () -> Void
    let onOpenProgress: (InvestigationProgress) -> Void

    var isRunning: Bool { progress?.isRunning == true }
    var isEnabled: Bool { isRunning || (selectedCount > 0 && !hasOtherVerification && !isPosting) }

    var body: some View {
        Button {
            if let progress, progress.isRunning { onOpenProgress(progress) }
            else { onVerify() }
        } label: {
            HStack(spacing: 6) {
                if let progress, progress.isRunning {
                    ProgressView().controlSize(.mini)
                    Text("Verifying \(progress.findingTitles.count)")
                } else {
                    Label("Verify Selected (\(selectedCount))", systemImage: "magnifyingglass")
                        .labelStyle(.iconOnly)
                }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(!isEnabled)
        .accessibilityLabel(isRunning
            ? "Verifying \(progress?.findingTitles.count ?? 0)" : "Verify Selected (\(selectedCount))")
        .help(isRunning ? "Open shared verification activity, usage and Stop controls"
            : "One focused session for selected claims; six tool calls per finding, capped at thirty total. Each finding receives its own verdict; nothing is posted.")
        .accessibilityIdentifier(isRunning ? "bundle-verification-progress" : "verify-selected-findings")
    }
}

import SwiftUI

/// A deck action with the key that does the same thing, so the keys are learnt by looking
struct DeckKeyButton: View {
    let title: String
    let key: String
    let systemImage: String
    var showsTitle = true
    var isEmphasized = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(key)
                    .font(AppTypography.font(.caption2).weight(.semibold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.5), lineWidth: 1))
                    .accessibilityHidden(true)
                if showsTitle {
                    Label(title, systemImage: systemImage)
                } else {
                    Image(systemName: systemImage)
                }
            }
            .fixedSize()
        }
        .buttonStyle(.bordered)
        .fixedSize()
        .tint(isEmphasized ? Color.appAction : nil)
        .accessibilityLabel(title)
        .help("\(title) (\(key))")
    }
}

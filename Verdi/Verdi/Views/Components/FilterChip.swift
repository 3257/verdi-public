import SwiftUI

/// A dismissible chip showing an active filter selection
struct FilterChip: View {
    let label: String
    let onRemove: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 4) {
            Text(label)
                .font(AppTypography.font(.subheadline))
            Button {
                onRemove()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(AppTypography.font(.caption))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(backgroundColor)
        .foregroundStyle(.secondary)
        .clipShape(.rect(cornerRadius: AppCornerRadius.compact, style: .continuous))
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovered = hovering
            }
        }
    }

    private var backgroundColor: Color {
        isHovered ? Color.secondary.opacity(0.25) : Color.secondary.opacity(0.15)
    }
}

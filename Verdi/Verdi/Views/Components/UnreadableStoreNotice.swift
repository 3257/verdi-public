import SwiftUI

/// A saved list this version could not read. Its store keeps the file and saves nothing over it,
/// so changes made meanwhile live only in memory until the reader retries or starts a new list.
/// Bounded to a few lines, so it cannot set a navigation column's minimum height.
struct UnreadableStoreNotice: View {
    /// "Saved reviews", "Saved repositories"
    let what: String
    let onRetry: () -> Void
    let onStartNew: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.appWarning)
            VStack(alignment: .leading, spacing: 6) {
                Text("\(what) could not be read, so changes are not saved. A newer Verdi may have written "
                     + "the file, or it is damaged; a copy is kept beside it.")
                    .font(AppTypography.font(.callout))
                    .lineLimit(4)
                HStack(spacing: 8) {
                    Button("Try Again", action: onRetry)
                    Button("Start New List", action: onStartNew)
                        .help("Save from now on, starting with the changes made since. "
                              + "The unreadable file stays beside it.")
                }
                .controlSize(.small)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Color.appWarningFill, in: .rect(cornerRadius: AppCornerRadius.control))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("unreadable-store-notice")
    }
}

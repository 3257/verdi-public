import SwiftUI

/// Previous and next through the list the detail column was opened from, with the place in it.
///
/// It lives in the detail column rather than in one of the views it sits above, so stepping works
/// the same whether the right-hand side holds a review, a pull request or a running review.
struct DetailNavigationBar: View {
    /// One-based place in the list
    let position: Int
    let total: Int
    let goPrevious: () -> Void
    let goNext: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ControlGroup {
                Button(action: goPrevious) {
                    Image(systemName: "chevron.left").frame(width: 24)
                }
                .disabled(position <= 1)
                .help("Show the previous one (⌥←)")
                .accessibilityLabel("Previous")
                .accessibilityIdentifier("detail-previous")

                Button(action: goNext) {
                    Image(systemName: "chevron.right").frame(width: 24)
                }
                .disabled(position >= total)
                .help("Show the next one (⌥→)")
                .accessibilityLabel("Next")
                .accessibilityIdentifier("detail-next")
            }
            .controlGroupStyle(.navigation)
            .fixedSize()

            Text("\(position) of \(total)")
                .font(.appFinePrint)
                .foregroundStyle(.secondary)
                .fixedSize()
                .accessibilityIdentifier("detail-position")

            Spacer()
        }
        .padding(.horizontal)
        .padding(.bottom, 6)
    }
}

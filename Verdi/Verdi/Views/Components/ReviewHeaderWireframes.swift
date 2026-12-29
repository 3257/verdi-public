import SwiftUI

// Settings → Layout pictures of each review header layout, drawn from the shapes in
// LayoutWireframes.swift.

/// A review header: the given buttons over the title, the metadata line, and a few findings
private struct WireReviewHeader<Buttons: View>: View {
    /// The PR number is the link to GitHub
    var linksNumber = false
    @ViewBuilder var buttons: Buttons

    var body: some View {
        WireWindow {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 3) {
                    Spacer()
                    buttons
                }
                WireLine(110, strong: true)
                HStack(spacing: 4) {
                    WireLine(16, strong: true, tint: linksNumber ? Color.appLink : nil)
                    WireLine(40)
                    WirePill(width: 18)
                }
                Rectangle().fill(Color.secondary.opacity(0.2)).frame(height: 0.75)
                ForEach([Color.appError, .appAccent], id: \.self) { color in
                    HStack(spacing: 4) { WireDot(color: color); WireLine(90, strong: true) }
                }
                Spacer(minLength: 0)
            }
            .padding(8)
        }
    }
}

private struct WireGroupLine: View {
    var body: some View { Rectangle().fill(Color.secondary.opacity(0.35)).frame(width: 0.75, height: 9) }
}

/// The labelled Open Diff button every newer header ends with
private struct WireOpenDiff: View {
    var body: some View { WirePill(width: 26, height: 9, tint: Color.appAction.opacity(0.3)) }
}

struct WireReviewHeaderClassic: View {
    var body: some View {
        WireReviewHeader { WireIcons(count: 5) }
    }
}

struct WireReviewHeaderGrouped: View {
    var body: some View {
        WireReviewHeader {
            WireIcons(count: 1)
            WireGroupLine()
            WireIcons(count: 1)
            WireGroupLine()
            WirePill(width: 22, height: 9, outlined: true)
            WirePill(width: 18, height: 9, outlined: true)
            WireGroupLine()
            WireOpenDiff()
        }
    }
}

struct WireReviewHeaderMerged: View {
    var body: some View {
        WireReviewHeader(linksNumber: true) {
            WireIcons(count: 1)
            WirePill(width: 26, height: 9, outlined: true)
            WireOpenDiff()
        }
    }
}

struct WireReviewHeaderMenu: View {
    var body: some View {
        WireReviewHeader(linksNumber: true) {
            WirePill(width: 22, height: 9, outlined: true)
            WireOpenDiff()
        }
    }
}

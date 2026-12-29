import SwiftUI

// Settings → Layout pictures of each finding-actions layout, drawn from the shapes in
// LayoutWireframes.swift.

/// One finding card with the given controls on its title line, and a bar under it
private struct WireFindingActions<Header: View, Bar: View>: View {
    @ViewBuilder var header: Header
    @ViewBuilder var bar: Bar

    var body: some View {
        WireWindow {
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 3) {
                        WireCheckbox(); WireDot(color: .appError); WireLine(70, strong: true)
                        Spacer(minLength: 4)
                        header
                    }
                    WireLine(40)
                    WireLine(150)
                    WireLine(110)
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.appPrimary, lineWidth: 1))
                bar
                Spacer(minLength: 0)
            }
            .padding(8)
        }
    }
}

/// The deck's Skip, Keep and arrows, the same in every finding layout
private struct WireDecisions: View {
    var body: some View {
        HStack(spacing: 3) {
            WirePill(width: 10, outlined: true)
            WirePill(width: 22, tint: Color.appAction.opacity(0.55))
            WirePill(width: 10, outlined: true)
        }
    }
}

private struct WireRedIcon: View {
    var body: some View { WirePill(width: 8, height: 8, tint: Color.appError.opacity(0.5)) }
}

struct WireFindingActionsClassic: View {
    var body: some View {
        WireFindingActions {
            WireIcons(count: 4)
        } bar: {
            HStack(spacing: 3) {
                ForEach(0..<5, id: \.self) { _ in WirePill(width: 14, outlined: true) }
                Spacer()
                WireDecisions()
            }
        }
    }
}

struct WireFindingActionsBar: View {
    var body: some View {
        WireFindingActions {
            EmptyView()
        } bar: {
            HStack(spacing: 3) {
                WirePill(width: 18); WirePill(width: 12)
                Rectangle().fill(Color.secondary.opacity(0.3)).frame(width: 0.75, height: 8)
                WirePill(width: 12); WirePill(width: 14, tint: Color.appError.opacity(0.3))
                Rectangle().fill(Color.secondary.opacity(0.3)).frame(width: 0.75, height: 8)
                WirePill(width: 12)
                Spacer()
                WireDecisions()
            }
        }
    }
}

struct WireFindingActionsStrip: View {
    var body: some View {
        WireFindingActions {
            HStack(spacing: 2) {
                WireIcons(count: 2)
                Rectangle().fill(Color.secondary.opacity(0.3)).frame(width: 0.75, height: 7)
                WireIcons(count: 1)
                WireRedIcon()
            }
        } bar: {
            HStack(spacing: 3) {
                WirePill(width: 14, outlined: true)
                WirePill(width: 14, outlined: true)
                Spacer()
                WireDecisions()
            }
        }
    }
}

struct WireFindingActionsMenu: View {
    var body: some View {
        WireFindingActions {
            HStack(spacing: 2) {
                WirePill(width: 20)
                Rectangle().fill(Color.secondary.opacity(0.3)).frame(width: 0.75, height: 7)
                WireIcons(count: 1)
                WireRedIcon()
            }
        } bar: {
            HStack(spacing: 3) {
                WirePill(width: 14, outlined: true)
                Spacer()
                WireDecisions()
            }
        }
    }
}

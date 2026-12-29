import SwiftUI

// Rough wireframes of each layout for Settings → Layout. They are drawn from shapes in the
// palette's colours, so they follow light, dark and every palette without image assets.

/// A small window with traffic lights, holding one layout's wireframe
struct WireWindow<Content: View>: View {
    var dimmed = false
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { _ in
                    Circle().fill(Color.secondary.opacity(0.35)).frame(width: 5, height: 5)
                }
                Spacer()
            }
            .padding(.horizontal, 6)
            .frame(height: 12)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .opacity(dimmed ? 0.45 : 1)
        }
        .frame(width: 220, height: 132)
        .background(Color.appCanvas)
        .clipShape(.rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.3), lineWidth: 1))
        .accessibilityHidden(true)
    }
}

/// A line of text
struct WireLine: View {
    let width: CGFloat
    var strong = false
    var tint: Color?

    init(_ width: CGFloat, strong: Bool = false, tint: Color? = nil) {
        self.width = width
        self.strong = strong
        self.tint = tint
    }

    var body: some View {
        Capsule()
            .fill(tint ?? Color.secondary.opacity(strong ? 0.6 : 0.3))
            .frame(width: width, height: strong ? 4 : 3)
    }
}

/// A button, chip or key cap
struct WirePill: View {
    let width: CGFloat
    var height: CGFloat = 8
    var tint: Color?
    var outlined = false

    var body: some View {
        RoundedRectangle(cornerRadius: 2.5)
            .fill(tint ?? Color.secondary.opacity(outlined ? 0 : 0.18))
            .overlay(RoundedRectangle(cornerRadius: 2.5).stroke(Color.secondary.opacity(outlined ? 0.45 : 0), lineWidth: 0.75))
            .frame(width: width, height: height)
    }
}

struct WireCheckbox: View {
    var isOn = false
    var body: some View {
        RoundedRectangle(cornerRadius: 1.5)
            .fill(isOn ? Color.appAction : .clear)
            .overlay(RoundedRectangle(cornerRadius: 1.5).stroke(Color.secondary.opacity(0.5), lineWidth: 0.75))
            .frame(width: 6, height: 6)
    }
}

struct WireDot: View {
    let color: Color
    var body: some View { Circle().fill(color).frame(width: 5, height: 5) }
}

/// A run of small square icon buttons
struct WireIcons: View {
    let count: Int
    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<count, id: \.self) { _ in WirePill(width: 8, height: 8) }
        }
    }
}

/// The list column of reviewed PRs
private struct WirePRList: View {
    var rows = 4
    var linesPerRow = 2

    private func rowFill(_ index: Int) -> Color {
        index == 0 ? Color.appAction.opacity(0.22) : Color.clear
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(0..<rows, id: \.self) { index in
                VStack(alignment: .leading, spacing: 2.5) {
                    WireLine(index == 0 ? 52 : 46, strong: true)
                    ForEach(1..<linesPerRow, id: \.self) { _ in WireLine(32) }
                }
                .padding(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(rowFill(index), in: .rect(cornerRadius: 2))
            }
            Spacer(minLength: 0)
        }
        .padding(4)
    }
}

/// The review column: a title and a few findings
private struct WireReviewDetail: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            WireLine(70, strong: true)
            WireLine(48)
            ForEach([Color.appError, .appAccent, .gray], id: \.self) { color in
                HStack(spacing: 4) {
                    WireDot(color: color)
                    WireLine(60, strong: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(6)
    }
}

// MARK: - Main window

struct WireThreeColumns: View {
    var body: some View {
        WireWindow {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 5) {
                    WireLine(26)
                    WireLine(32)
                    WireLine(28, tint: Color.appAction)
                    WireLine(30)
                    WireLine(24)
                    Spacer(minLength: 0)
                }
                .padding(6)
                .frame(width: 46)
                .frame(maxHeight: .infinity)
                .background(Color.secondary.opacity(0.08))
                Divider()
                WirePRList().frame(width: 68)
                Divider()
                WireReviewDetail()
            }
        }
    }
}

struct WireTwoColumns: View {
    var body: some View {
        WireWindow {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 3) {
                        WireLine(26, strong: true)
                        Image(systemName: "chevron.down").font(.system(size: 5, weight: .bold)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 5)
                    .frame(height: 11)
                    .background(Color.secondary.opacity(0.18), in: .rect(cornerRadius: 3))
                    .padding([.top, .horizontal], 4)
                    WirePRList()
                }
                .frame(width: 80)
                Divider()
                WireReviewDetail()
            }
        }
    }
}

// MARK: - Review screen

struct WireReviewClassic: View {
    var body: some View {
        WireWindow {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    WireDot(color: .appSuccess)
                    WireLine(80, strong: true)
                }
                HStack {
                    WireLine(70)
                    Spacer()
                    WireIcons(count: 4)
                }
                HStack(spacing: 3) {
                    WirePill(width: 14, tint: Color.appAction.opacity(0.35))
                    WirePill(width: 26)
                    WirePill(width: 26)
                    WirePill(width: 26)
                }
                ForEach([Color.appError, .appAccent], id: \.self) { color in
                    HStack(alignment: .top, spacing: 4) {
                        WireCheckbox()
                        VStack(alignment: .leading, spacing: 2.5) {
                            HStack(spacing: 3) { WireDot(color: color); WireLine(64, strong: true) }
                            WireLine(40)
                            WireLine(90)
                            RoundedRectangle(cornerRadius: 2).fill(Color.secondary.opacity(0.14)).frame(width: 150, height: 7)
                        }
                    }
                }
            }
            .padding(8)
        }
    }
}

struct WireReviewTidy: View {
    var body: some View {
        WireWindow {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 3) {
                    Spacer()
                    WireIcons(count: 3)
                    WirePill(width: 26, outlined: true)
                }
                HStack(spacing: 4) {
                    WireDot(color: .appSuccess)
                    WireLine(96, strong: true)
                }
                WireLine(80)
                HStack(spacing: 4) {
                    HStack(spacing: 1) {
                        WirePill(width: 18, tint: Color.secondary.opacity(0.4))
                        WirePill(width: 18)
                        WirePill(width: 18)
                    }
                    WirePill(width: 30)
                }
                VStack(alignment: .leading, spacing: 3) {
                    tidyRow(.appError, focused: true)
                    tidyRow(.appError)
                    tidyRow(.appAccent)
                }
            }
            .padding(8)
        }
    }

    private func tidyRow(_ color: Color, focused: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 4) {
            WireCheckbox(isOn: focused)
            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 3) {
                    WireDot(color: color)
                    WireLine(70, strong: true)
                    if focused { Spacer(minLength: 0); WireIcons(count: 3) }
                }
                HStack(spacing: 3) { WireLine(26); WirePill(width: 14, height: 4); WireLine(60) }
                if focused { WireLine(120) }
            }
        }
        .padding(2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay {
            if focused { RoundedRectangle(cornerRadius: 3).stroke(Color.appPrimary, lineWidth: 1) }
        }
    }
}

// MARK: - Findings

struct WireFindingsList: View {
    var body: some View {
        WireWindow {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array([Color.appError, .appError, .appAccent, .gray].enumerated()), id: \.offset) { _, color in
                    HStack(alignment: .top, spacing: 4) {
                        WireCheckbox()
                        VStack(alignment: .leading, spacing: 2.5) {
                            HStack(spacing: 3) { WireDot(color: color); WireLine(70, strong: true) }
                            WireLine(110)
                        }
                    }
                }
                Spacer(minLength: 0)
                HStack {
                    WireLine(30)
                    Spacer()
                    WirePill(width: 40, tint: Color.appAction)
                }
            }
            .padding(8)
        }
    }
}

struct WireFindingsDeck: View {
    var body: some View {
        WireWindow {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    WireLine(34, strong: true)
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.secondary.opacity(0.2)).frame(width: 60, height: 3)
                        Capsule().fill(Color.appAction).frame(width: 24, height: 3)
                    }
                    Spacer()
                    WirePill(width: 24)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 3) { WireCheckbox(); WireDot(color: .appError); WireLine(80, strong: true) }
                    WireLine(40)
                    WireLine(150)
                    WireLine(120)
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.appPrimary, lineWidth: 1))
                HStack(spacing: 3) {
                    WirePill(width: 16, outlined: true)
                    WirePill(width: 16, outlined: true)
                    WirePill(width: 16, outlined: true)
                    Spacer()
                    WirePill(width: 10, outlined: true)
                    WirePill(width: 22, tint: Color.appAction.opacity(0.55))
                    WirePill(width: 10, outlined: true)
                }
                WireLine(50)
            }
            .padding(8)
        }
    }
}

// MARK: - Diff toolbar

/// A few lines of diff, the middle ones added
private struct WireCode: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            WireLine(70)
            WireLine(90, tint: Color.appSuccess.opacity(0.6))
            WireLine(110, tint: Color.appSuccess.opacity(0.6))
        }
    }
}

struct WireDiffClassic: View {
    var body: some View {
        WireWindow {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 3) {
                    WireLine(34, strong: true)
                    Spacer()
                    HStack(spacing: 1) { WirePill(width: 14); WirePill(width: 14, tint: Color.secondary.opacity(0.4)) }
                    HStack(spacing: 1) { WirePill(width: 14, tint: Color.secondary.opacity(0.4)); WirePill(width: 18) }
                    WirePill(width: 18)
                    WireIcons(count: 3)
                }
                WireCode()
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 3) { WireCheckbox(); WireDot(color: .appAccent); WirePill(width: 16, height: 5) }
                    WireLine(70, strong: true)
                    Divider()
                    WireLine(100)
                    WirePill(width: 34, height: 6)
                    HStack { WirePill(width: 18, height: 6); Spacer(); WirePill(width: 20, height: 6) }
                }
                .padding(5)
                .background(Color.appAccent.opacity(0.1), in: .rect(cornerRadius: 3))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.appAccent.opacity(0.35), lineWidth: 0.75))
            }
            .padding(8)
        }
    }
}

struct WireDiffCompact: View {
    var body: some View {
        WireWindow {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 3) {
                    WireLine(34, strong: true)
                    WireLine(12)
                    Spacer()
                    HStack(spacing: 2) {
                        WireLine(28, strong: true)
                        Image(systemName: "chevron.down").font(.system(size: 5, weight: .bold)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 3)
                    .frame(height: 9)
                    .background(Color.secondary.opacity(0.18), in: .rect(cornerRadius: 2.5))
                    WireIcons(count: 3)
                }
                WireCode()
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 3) {
                        WireCheckbox()
                        WireDot(color: .appAccent)
                        WireLine(60, strong: true)
                        WireLine(16)
                        Spacer()
                        WireIcons(count: 3)
                    }
                    WireLine(100)
                }
                .padding(5)
                .background(Color.appAccent.opacity(0.1), in: .rect(cornerRadius: 3))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.appAccent.opacity(0.35), lineWidth: 0.75))
                WireCode()
            }
            .padding(8)
        }
    }
}

// MARK: - Quick actions

struct WireQuickActionsOff: View {
    var body: some View {
        WireThreeColumns()
    }
}

struct WireQuickActionsOn: View {
    var body: some View {
        ZStack(alignment: .top) {
            WireWindow(dimmed: true) {
                HStack(spacing: 0) {
                    WirePRList().frame(width: 80)
                    Divider()
                    WireReviewDetail()
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 3) {
                    Image(systemName: "magnifyingglass").font(.system(size: 6)).foregroundStyle(.secondary)
                    WireLine(30, strong: true)
                }
                Divider()
                WireLine(30)
                HStack(spacing: 3) {
                    WireLine(60, tint: AppPalette.current.onAction)
                    Spacer()
                    WireLine(10, tint: AppPalette.current.onAction.opacity(0.7))
                }
                .padding(3)
                .background(Color.appAction, in: .rect(cornerRadius: 2))
                WireLine(70)
                WireLine(54)
                WireLine(30)
                WireLine(64)
            }
            .padding(6)
            .frame(width: 130)
            .background(Color.appCanvas, in: .rect(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.35), lineWidth: 0.75))
            .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
            .padding(.top, 22)
        }
        .frame(width: 220, height: 132)
        .accessibilityHidden(true)
    }
}

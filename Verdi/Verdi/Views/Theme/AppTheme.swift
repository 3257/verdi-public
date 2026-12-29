import AppKit
import SwiftUI

/// Restrained corners for dense layouts: badges 3 pt, controls 4 pt, cards 6 pt.
enum AppCornerRadius {
    static let compact: CGFloat = 3
    static let control: CGFloat = 4
    static let card: CGFloat = 6
}

/// Outline widths. The focus ring is twice the hairline so it still reads over the thin outline
/// a selected card already draws, in every palette.
enum AppStroke {
    static let hairline: CGFloat = 1
    static let focusRing: CGFloat = 2
}

/// Persisted semantic palettes. Community colours are adapted for readable light-mode controls.
/// Attribution and MIT notices are bundled in PaletteLicenses.txt.
enum AppPalette: String, CaseIterable, Identifiable {
    case original
    case highContrast
    case dracula
    case catppuccin
    case nord

    static let storageKey = "appearance.palette"
    var id: String { rawValue }

    var name: String {
        switch self {
        case .original: "Original"
        case .highContrast: "High Contrast"
        case .dracula: "Dracula"
        case .catppuccin: "Catppuccin"
        case .nord: "Nord"
        }
    }

    var summary: String {
        switch self {
        case .original: "The cyan and coral colours the app has used to date."
        case .highContrast: "Deeper blue actions, punchier coral-red warnings, and stronger status separation."
        case .dracula: "Vivid purple and pink. Dracula in dark mode, Alucard colours in light mode."
        case .catppuccin: "Warm, colourful pastels. Mocha in dark mode and Latte in light mode."
        case .nord: "Arctic blues and slate surfaces, with deeper accents for light mode."
        }
    }

    @MainActor static var current: AppPalette { AppAppearanceSettings.shared.palette }

    var primary: Color {
        switch self {
        case .original: Color(hex: "#00D4FF")
        case .highContrast: Color(hex: "#007AFF")
        case .dracula: Color(light: "#644AC9", dark: "#BD93F9")
        case .catppuccin: Color(light: "#8839EF", dark: "#CBA6F7")
        case .nord: Color(light: "#42658C", dark: "#88C0D0")
        }
    }

    var primaryLight: Color {
        switch self {
        case .original: Color(hex: "#4DE8FF")
        case .highContrast: Color(hex: "#5AC8FA")
        case .dracula: Color(light: "#036A96", dark: "#8BE9FD")
        case .catppuccin: Color(light: "#1E66F5", dark: "#89B4FA")
        case .nord: Color(light: "#42658C", dark: "#8FBCBB")
        }
    }

    var primaryDark: Color {
        switch self {
        case .original: Color(hex: "#00A8CC")
        case .highContrast: Color(hex: "#0051D5")
        case .dracula: Color(light: "#644AC9", dark: "#BD93F9")
        case .catppuccin: Color(light: "#8839EF", dark: "#CBA6F7")
        case .nord: Color(light: "#42658C", dark: "#81A1C1")
        }
    }

    var accent: Color {
        switch self {
        case .original: Color(hex: "#FF6B4A")
        case .highContrast: Color(hex: "#FF375F")
        case .dracula: Color(light: "#A3144D", dark: "#FF79C6")
        case .catppuccin: Color(light: "#D20F39", dark: "#F5C2E7")
        case .nord: Color(light: "#805579", dark: "#B48EAD")
        }
    }

    var accentLight: Color {
        switch self {
        case .original: Color(hex: "#FF8A70")
        case .highContrast: Color(hex: "#FF6482")
        case .dracula: Color(light: "#A34D14", dark: "#FFB86C")
        case .catppuccin: Color(light: "#FE640B", dark: "#FAB387")
        case .nord: Color(light: "#965E49", dark: "#D08770")
        }
    }

    var backgroundDark: Color {
        switch self {
        case .original: Color(hex: "#0D1B2A")
        case .highContrast: Color(hex: "#070B1A")
        case .dracula: Color(light: "#FFFBEB", dark: "#282A36")
        case .catppuccin: Color(light: "#EFF1F5", dark: "#1E1E2E")
        case .nord: Color(light: "#ECEFF4", dark: "#2E3440")
        }
    }

    var backgroundMedium: Color {
        switch self {
        case .original: Color(hex: "#1A2744")
        case .highContrast: Color(hex: "#101A35")
        case .dracula: Color(light: "#EFEBDC", dark: "#282A36")
        case .catppuccin: Color(light: "#E6E9EF", dark: "#181825")
        case .nord: Color(light: "#E5E9F0", dark: "#3B4252")
        }
    }

    var backgroundLight: Color {
        switch self {
        case .original: Color(hex: "#243B53")
        case .highContrast: Color(hex: "#1C2A4A")
        case .dracula: Color(light: "#CFCFDE", dark: "#44475A")
        case .catppuccin: Color(light: "#CCD0DA", dark: "#313244")
        case .nord: Color(light: "#D8DEE9", dark: "#434C5E")
        }
    }

    var success: Color {
        switch self {
        case .original: .green
        case .highContrast: Color(hex: "#30D158")
        case .dracula: Color(light: "#14710A", dark: "#50FA7B")
        case .catppuccin: Color(light: "#2F771F", dark: "#A6E3A1")
        case .nord: Color(light: "#4F6B38", dark: "#A3BE8C")
        }
    }

    var error: Color {
        switch self {
        case .original: .red
        case .highContrast: Color(hex: "#FF453A")
        case .dracula: Color(light: "#CB3A2A", dark: "#FF5555")
        case .catppuccin: Color(light: "#D20F39", dark: "#F38BA8")
        case .nord: Color(light: "#A13D47", dark: "#E8959D")
        }
    }

    var warning: Color {
        switch self {
        case .original: accent
        // Yellow on a light background could not be read; the dark amber keeps the hue.
        case .highContrast: Color(light: "#8A5A00", dark: "#FFD60A")
        case .dracula: Color(light: "#846E15", dark: "#F1FA8C")
        case .catppuccin: Color(light: "#92600D", dark: "#F9E2AF")
        case .nord: Color(light: "#856018", dark: "#EBCB8B")
        }
    }

    var isCommunity: Bool { self == .dracula || self == .catppuccin || self == .nord }

    var canvas: Color { isCommunity ? backgroundDark : Color(nsColor: .windowBackgroundColor) }

    var text: Color {
        switch self {
        case .original, .highContrast: .primary
        case .dracula: Color(light: "#1F1F1F", dark: "#F8F8F2")
        case .catppuccin: Color(light: "#4C4F69", dark: "#CDD6F4")
        case .nord: Color(light: "#2E3440", dark: "#ECEFF4")
        }
    }

    var onAction: Color {
        isCommunity ? Color(light: "#FFFFFF", dark: "#1E1E2E") : .white
    }
}

/// The live appearance source for every scene. UserDefaults persists the choice, while this
/// observable value makes palette changes invalidate views immediately.
@MainActor
@Observable
final class AppAppearanceSettings {
    static let shared = AppAppearanceSettings()

    var textSize: AppTextSize {
        didSet { defaults.set(textSize.rawValue, forKey: AppTextSize.storageKey) }
    }

    var palette: AppPalette {
        didSet { defaults.set(palette.rawValue, forKey: AppPalette.storageKey) }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        textSize = defaults.string(forKey: AppTextSize.storageKey).flatMap(AppTextSize.init(rawValue:)) ?? .comfortable
        palette = defaults.string(forKey: AppPalette.storageKey).flatMap(AppPalette.init(rawValue:)) ?? .original
    }
}

/// Apply at each split-view column so native scrolling surfaces reveal the palette canvas.
struct AppPaletteSurface: ViewModifier {
    func body(content: Content) -> some View {
        let palette = AppPalette.current
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .scrollContentBackground(palette.isCommunity ? .hidden : .automatic)
            .background(palette.canvas)
            .foregroundStyle(palette.text)
    }
}

// MARK: - App Color Palette
// Colors matching the app icon for brand consistency

@MainActor
extension Color {

    // MARK: - Primary Colors (Cyan/Electric Blue from icon)

    /// Primary brand color - cyan/electric blue
    static var appPrimary: Color { AppPalette.current.primary }

    /// Lighter variant for glows and highlights
    static var appPrimaryLight: Color { AppPalette.current.primaryLight }

    /// Darker variant for pressed states
    static var appPrimaryDark: Color { AppPalette.current.primaryDark }

    // MARK: - Accent Colors (Coral/Orange-red from icon)

    /// Accent color - coral/orange-red for important actions
    static var appAccent: Color { AppPalette.current.accent }

    static var appRepository: Color { AppPalette.current.isCommunity ? appAccent : .purple }

    static var appText: Color { AppPalette.current.text }
    static var appCanvas: Color { AppPalette.current.canvas }
    static var appControlBackground: Color {
        AppPalette.current.isCommunity ? AppPalette.current.backgroundMedium : Color(nsColor: .controlBackgroundColor)
    }
    static var appEditorBackground: Color {
        AppPalette.current.isCommunity ? appCanvas : Color(nsColor: .textBackgroundColor)
    }
    static var appSeparator: Color {
        AppPalette.current.isCommunity ? appText.opacity(0.18) : Color(nsColor: .separatorColor)
    }

    /// Lighter variant for backgrounds
    static var appAccentLight: Color { AppPalette.current.accentLight }

    // MARK: - Background Colors (Navy gradient from icon)

    /// Dark navy background
    static var appBackgroundDark: Color { AppPalette.current.backgroundDark }

    /// Lighter navy for gradients
    static var appBackgroundMedium: Color { AppPalette.current.backgroundMedium }

    /// Lighter variant for cards on dark background
    static var appBackgroundLight: Color { AppPalette.current.backgroundLight }

    // MARK: - Semantic Colors

    /// Selection highlight color
    static var appSelection: Color { appPrimary }

    /// Link color
    static var appLink: Color { appPrimary }

    /// Modified/changed indicator
    static var appModified: Color { appAccent }

    /// In-progress state
    static var appInProgress: Color { appAccent }

    // MARK: - Status Colors (keep system colors for universal meaning)

    /// Error/critical - system red
    static var appError: Color { AppPalette.current.error }

    /// Success - system green
    static var appSuccess: Color { AppPalette.current.success }

    /// Warning - use accent coral instead of system orange
    static var appWarning: Color { AppPalette.current.warning }

    // MARK: - Semantic interface colors

    /// The one colour used to invite a user to move forward in a workflow.
    static var appAction: Color { appPrimary }

    /// A quiet surface for selected rows, active filters and informational callouts.
    static var appActionFill: Color { appPrimary.opacity(0.14) }

    /// Work that is actively running. This differs from the cyan action colour
    /// so a ready action and an in-progress operation are never confused.
    static var appProgress: Color { appWarning }

    /// Reusable low-emphasis surfaces for badges and grouped controls.
    static var appQuietFill: Color { Color.secondary.opacity(0.09) }
    static var appQuietHoverFill: Color { Color.secondary.opacity(0.17) }
    static var appSuccessFill: Color { appSuccess.opacity(0.16) }
    static var appWarningFill: Color { appWarning.opacity(0.16) }
    static var appDestructiveFill: Color { appError.opacity(0.12) }
}

// MARK: - Type roles

enum AppTextSize: String, CaseIterable, Identifiable {
    case original, comfortable, large, extraLarge
    static let storageKey = "appearance.textSize"
    var id: String { rawValue }
    var scale: CGFloat {
        switch self {
        case .original: 1
        case .comfortable: 1.1
        case .large: 1.25
        case .extraLarge: 1.4
        }
    }
    var name: String {
        switch self {
        case .original: "Original (100%)"
        case .comfortable: "Comfortable (110%)"
        case .large: "Large (125%)"
        case .extraLarge: "Extra Large (140%)"
        }
    }
}

@MainActor
enum AppTypography {
    static func pointSize(_ style: Font.TextStyle) -> CGFloat {
        let nativeStyle: NSFont.TextStyle
        switch style {
        case .largeTitle: nativeStyle = .largeTitle
        case .title: nativeStyle = .title1
        case .title2: nativeStyle = .title2
        case .title3: nativeStyle = .title3
        case .headline: nativeStyle = .headline
        case .subheadline: nativeStyle = .subheadline
        case .callout: nativeStyle = .callout
        case .footnote: nativeStyle = .footnote
        case .caption: nativeStyle = .caption1
        case .caption2: nativeStyle = .caption2
        default: nativeStyle = .body
        }
        return NSFont.preferredFont(forTextStyle: nativeStyle, options: [:]).pointSize
            * AppAppearanceSettings.shared.textSize.scale
    }

    static func font(_ style: Font.TextStyle, design: Font.Design = .default) -> Font {
        .system(size: pointSize(style), weight: style == .headline ? .bold : .regular, design: design)
    }
}

@MainActor
extension Font {
    static var appSectionTitle: Font { AppTypography.font(.headline) }
    static var appRowTitle: Font { AppTypography.font(.body) }
    static var appMetadata: Font { AppTypography.font(.caption) }
    static var appFinePrint: Font { AppTypography.font(.caption2) }
    static var appCode: Font { AppTypography.font(.callout, design: .monospaced) }
    static var appCodeMetadata: Font { AppTypography.font(.caption, design: .monospaced) }
}

// MARK: - Hex Color Initializer

extension Color {
    /// Resolve through AppKit so open windows also react to system light/dark changes.
    init(light: String, dark: String) {
        let lightColor = NSColor(Color(hex: light))
        let darkColor = NSColor(Color(hex: dark))
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? darkColor : lightColor
        })
    }

    /// Initialize a Color from a hex string
    /// - Parameter hex: Hex color string (e.g., "#FF6B4A" or "FF6B4A")
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)

        let a, r, g, b: UInt64
        switch hex.count {
        case 3: // RGB (12-bit)
            (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6: // RGB (24-bit)
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8: // ARGB (32-bit)
            (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (255, 0, 0, 0)
        }

        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue: Double(b) / 255,
            opacity: Double(a) / 255
        )
    }
}

// MARK: - App Gradients

@MainActor
extension LinearGradient {
    /// Background gradient matching app icon
    static var appBackground: LinearGradient {
        LinearGradient(
        colors: [Color.appBackgroundMedium, Color.appBackgroundDark],
        startPoint: .top,
        endPoint: .bottom
        )
    }

    /// Primary color gradient for buttons/highlights
    static var appPrimaryGradient: LinearGradient {
        LinearGradient(
        colors: [Color.appPrimaryLight, Color.appPrimary],
        startPoint: .top,
        endPoint: .bottom
        )
    }
}

import AppKit
import SwiftUI
import Testing
@testable import Verdi

/// Settings → Layout, hosted in-process: every choice with its picture, classic ones selected
@Suite("Layout settings, hosted", .serialized)
@MainActor
struct LayoutSettingsHostedTests {
    @Test("Each layout shows its picture, with the classic choices selected", arguments: [ColorScheme.light, .dark])
    func layoutPane(_ scheme: ColorScheme) throws {
        _ = NSApplication.shared
        for key in [LayoutOptions.windowKey, LayoutOptions.reviewScreenKey, LayoutOptions.findingsKey,
                    LayoutOptions.diffToolbarKey, LayoutOptions.commandPaletteKey, LayoutOptions.findingActionsKey,
                    LayoutOptions.reviewHeaderKey] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        let window = HostedWindow(NSHostingView(rootView: LayoutSettingsPane().hostedForSnapshot(scheme)),
                                  size: CGSize(width: 680, height: 2700), scheme: scheme)
        try ViewSnapshot.expectMatch("settings-layout-\(scheme)", window.render())
    }
}

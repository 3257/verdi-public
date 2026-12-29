import AppKit

/// Brings a main window back once every window has been closed.
///
/// The window group carries no id on purpose: an identified `WindowGroup` changes how the
/// sidebar list is exposed to accessibility (row labels land outside their rows), which breaks
/// screen readers and the UI tour alike. Reopening therefore goes through the standard reopen
/// request instead of `openWindow(id:)`: a Dock click sends one on its own, and the menu bar
/// item asks the workspace to send the same one.
@MainActor
final class VerdiAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Settings is a separate SwiftUI scene. On some macOS window-server paths it can replace
        // the hidden-title-bar main window instead of merely floating above it. Watch the close
        // notification at the AppKit boundary so we can restore the ordinary File > New Window
        // behaviour only when Settings was the last visible window.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(settingsWindowWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: nil
        )
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // Returning true lets SwiftUI create a window for the main group when none is open
        true
    }

    @objc private func settingsWindowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow)?.title == "Verdi Settings" else { return }

        // The closing window is still visible while its notification is delivered. Defer one
        // main-loop turn so the visibility check sees the state the person sees on screen.
        // A second pass covers the window-server race where SwiftUI accepts New Window, then
        // finishes tearing down Settings and drops that request with it.
        DispatchQueue.main.async { [weak self] in
            self?.restoreMainWindowAfterSettingsCloseIfNeeded()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.restoreMainWindowAfterSettingsCloseIfNeeded()
        }
    }

    private func restoreMainWindowAfterSettingsCloseIfNeeded() {
        guard !NSApp.windows.contains(where: { $0.isVisible && !$0.isMiniaturized }) else { return }
        if let fileMenu = NSApp.mainMenu?.item(withTitle: "File")?.submenu,
           let newWindow = fileMenu.item(withTitle: "New Window"),
           newWindow.isEnabled,
           fileMenu.index(of: newWindow) >= 0 {
            fileMenu.performActionForItem(at: fileMenu.index(of: newWindow))
            return
        }

        // SwiftUI may omit File > New Window while Settings is the only scene the window server
        // knows about. A workspace reopen reliably reaches applicationShouldHandleReopen, which
        // recreates the WindowGroup without depending on that menu item.
        Self.reopenMainWindow()
    }

    /// Asks the running app to reopen, which lands in `applicationShouldHandleReopen`.
    static func reopenMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
    }
}

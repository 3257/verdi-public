#if FIXTURE_RUNTIME
import SwiftUI
import AppKit

/// Entry point for the fixture test app.
/// Installs FixtureContext BEFORE any singleton initializes,
/// then launches the normal app body and runs the requested scenario.
@main
struct VerdiFixtureApp: App {
    @NSApplicationDelegateAdaptor(VerdiFixtureAppDelegate.self) private var appDelegate
    @AppStorage(PRWatchSettings.showInMenuBarKey) private var showWatcherInMenuBar = true
    
    init() {
        print("VerdiFixtureApp: init")
        guard FixtureContext.installFromArguments() else {
            print("ERROR: --ui-fixture <scenario> is required")
            exit(64)
        }
        // This executable has its own bundle identity. Reset only its disposable preferences.
        let arguments = ProcessInfo.processInfo.arguments
        let preservePreferences = arguments.contains("--ui-fixture-preserve-preferences")
        if !preservePreferences {
            if let identity = Bundle.main.bundleIdentifier {
                UserDefaults.standard.removePersistentDomain(forName: identity)
            }
            PRWatchSettings.enabled = false
        }
        if arguments.contains("--ui-fresh-install") {
            Self.clearSeededStores()
        }
        if arguments.contains("--ui-fixture-encrypted-archive") {
            do {
                try Self.installEncryptedArchiveFixture(
                    wrongPassword: arguments.contains("--ui-fixture-wrong-archive-password")
                )
            } catch {
                print("ERROR: could not prepare the disposable encrypted archive fixture")
                exit(70)
            }
        }
        CredentialStoreProvider.useProductionStore() // FIXTURE_RUNTIME selects fake credentials.
        // Golden captures pin the palette; tests keep the persisted/default palette when it is absent.
        if let palette = FixtureContext.shared?.palette, let resolved = AppPalette(rawValue: palette) {
            AppAppearanceSettings.shared.palette = resolved
        }
        // Golden captures pin the text size the same way.
        if let textSize = FixtureContext.shared?.textSize, let resolved = AppTextSize(rawValue: textSize) {
            AppAppearanceSettings.shared.textSize = resolved
        }
        // Relative ages ("2 yrs, 11 mths") follow the fixed clock, not the calendar.
        RelativeAgeClock.referenceDate = FixtureContext.shared?.clock
        // Saved discussion is rendered offline; semantic checks belong to provider tests.
        ReviewDedupSettings.useModelPass = false
        UserDefaults.standard.set(true, forKey: "fixtureMode")
        UITourScreenshotBridge.shared.start()
        // Only on request, and never on the production socket: a running Verdi owns that one.
        if let index = arguments.firstIndex(of: "--cli-socket"), index + 1 < arguments.count {
            CLICommandServer.shared.startForApp(socketPath: arguments[index + 1])
        }
        print("VerdiFixtureApp: FixtureContext installed")
    }
    
    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(\.localCloneReadiness, Self.fixtureReadiness())
                .font(AppTypography.font(.body))
                .tint(AppAppearanceSettings.shared.palette.primary)
                .preferredColorScheme(forcedColorScheme)
        }
        .windowStyle(.hiddenTitleBar)
        // Deterministic frame: UI tests and golden captures must not inherit a drifted window.
        .defaultSize(width: fixtureWindowSize.width, height: fixtureWindowSize.height)
        .defaultPosition(.center)
        .commands {
            CommandGroup(replacing: .appInfo) { FixtureAboutMenuItem() }
            FindingsCommands()
            CommandPaletteCommands()
            ClipboardReviewCommands()
        }
        
        ReviewDiffWindowScene(colorScheme: forcedColorScheme)

        Window("About Verdi", id: "about") {
            AboutView()
                .font(AppTypography.font(.body))
                .modifier(AppPaletteSurface())
                .frame(minWidth: 560, minHeight: 480)
                .tint(AppAppearanceSettings.shared.palette.primary)
                .preferredColorScheme(forcedColorScheme)
        }
        .defaultSize(width: 650, height: 640)

        Window("Get started with Verdi", id: FirstRunSetupWindow.windowID) {
            FirstRunSetupWindow(readiness: Self.fixtureReadiness())
                .font(AppTypography.font(.body))
                .modifier(AppPaletteSurface())
                .tint(AppAppearanceSettings.shared.palette.primary)
                .preferredColorScheme(forcedColorScheme)
        }
        .defaultSize(width: 860, height: 720)
        
        Settings {
            SettingsView()
                .font(AppTypography.font(.body))
                .modifier(AppPaletteSurface())
                .tint(AppAppearanceSettings.shared.palette.primary)
                .preferredColorScheme(forcedColorScheme)
        }
        .defaultSize(width: 1000, height: 800)
        
        MenuBarExtra("Verdi", systemImage: "eye", isInserted: menuBarPresence) {
            WatcherMenuContent()
        }
        .menuBarExtraStyle(.menu)
    }

    private var menuBarPresence: Binding<Bool> {
        Binding(
            get: { showWatcherInMenuBar },
            set: { newValue in
                guard newValue != showWatcherInMenuBar else { return }
                showWatcherInMenuBar = newValue
            }
        )
    }

    /// Golden captures pin the window size; UI tests keep the 1280×900 default when it is absent.
    private var fixtureWindowSize: CGSize {
        FixtureContext.shared?.windowSize ?? CGSize(width: 1280, height: 900)
    }

    /// Golden captures force light/dark; UI tests keep the system appearance when it is absent.
    private var forcedColorScheme: ColorScheme? {
        switch FixtureContext.shared?.appearance {
        case "dark": .dark
        case "light": .light
        default: nil
        }
    }

    /// A fresh-install walkthrough removes the seeded profile so ContentView presents onboarding.
    /// Only the disposable fixture stores are touched.
    private static func clearSeededStores() {
        guard let root = FixtureContext.shared?.fixtureRoot else { return }
        let store = root.appendingPathComponent("store").appendingPathComponent("Verdi")
        for name in ["repositories.json", "savedQueries.json", "reviewedPRs.json"] {
            try? FileManager.default.removeItem(at: store.appendingPathComponent(name))
        }
    }

    /// Creates an encrypted archive inside this UI test's disposable fixture root. This explicit
    /// fixture launch option exercises archive authentication without Keychain, a developer store,
    /// or a real Git repository.
    @MainActor
    private static func installEncryptedArchiveFixture(wrongPassword: Bool) throws {
        guard let root = FixtureContext.shared?.fixtureRoot else {
            throw CocoaError(.fileNoSuchFile)
        }
        let directory = root.appending(path: "encrypted-notes-archive")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let archivePassword = "disposable-ui-archive-passphrase"
        let header = try EncryptedGitArchive.newHeader()
        let key = try EncryptedGitArchive.key(password: archivePassword, header: header)
        let manifest = try EncryptedGitArchive.seal(EncryptedGitArchive.sentinel, header: header, key: key)
        try manifest.write(to: directory.appending(path: EncryptedGitArchive.manifestName), options: .atomic)
        let files = [
            EncryptedGitArchive.File(path: "documents/demo-repo/pr-3.md",
                                     data: Data("Fixture encrypted review note".utf8)),
            EncryptedGitArchive.File(path: "documents/demo-repo/pr-4.md",
                                     data: Data("Second fixture archive record".utf8)),
        ]
        for file in files {
            _ = try EncryptedGitArchive.write(file, directory: directory, header: header, key: key)
        }

        ReviewNotesSyncSettings.enabled = true
        ReviewNotesSyncSettings.mode = .dedicated
        ReviewNotesSyncSettings.dedicatedPath = directory.path
        ReviewNotesSyncSettings.encryptExports = true
        ExportEncryptionSession.shared.unlock(
            wrongPassword ? "incorrect-fixture-passphrase" : archivePassword
        )
    }

    /// `--setup-ready` presents every requirement as satisfied; otherwise nothing is available, so
    /// the missing-requirement and Skip paths can be exercised offline.
    private static func fixtureReadiness() -> FirstRunSetupReadiness {
        let ready = ProcessInfo.processInfo.arguments.contains("--setup-ready")
        let needsConfiguration = ProcessInfo.processInfo.arguments.contains("--setup-provider-needs-configuration")
        let providerMissing = ProcessInfo.processInfo.arguments.contains("--setup-provider-missing")
        return FirstRunSetupReadiness(
            ghInstalled: { ready || needsConfiguration || providerMissing },
            loggedInAccount: { ready || needsConfiguration || providerMissing ? "fixture-user" : nil },
            hasGitHubToken: { ready || needsConfiguration || providerMissing },
            providerSetupStatus: { _ in
                if ready { return .ready("Fixture provider is ready.") }
                if needsConfiguration { return .needsConfiguration("Fixture provider requires sign-in.") }
                if providerMissing { return .unavailable("Fixture provider CLI was not found.") }
                return .unavailable("Fixture provider CLI was not found.")
            },
            verifyRepository: { repoPath in
                try await GitHubServiceFactory.make(
                    credentialStore: CredentialStoreProvider.shared,
                    repoPath: repoPath
                ).verifyRepository(repoPath)
            },
            chooseCloneDestination: { repoPath in
                let root = (FixtureContext.shared?.fixtureRoot ?? FileManager.default.temporaryDirectory)
                    .appending(path: "clones")
                try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                let destination = root.appending(path: repoPath.split(separator: "/").last.map(String.init) ?? "repo")
                try? FileManager.default.removeItem(at: destination)
                return destination
            },
            cloneRepository: { repoPath, destination in
                try await Task.sleep(for: .seconds(3))
                let git = destination.appending(path: ".git")
                try FileManager.default.createDirectory(at: git, withIntermediateDirectories: true)
                let remote = "https://github.com/\(repoPath).git"
                try "[remote \"origin\"]\n\turl = \(remote)\n\tfetch = +refs/heads/*:refs/remotes/origin/*\n"
                    .write(to: git.appending(path: "config"), atomically: true, encoding: .utf8)
                return destination
            }
        )
    }
}

private struct FixtureAboutMenuItem: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("About Verdi") { openWindow(id: "about") }
    }
}

/// Delegate that skips watcher auto-start in fixture mode and runs scenarios.
@MainActor
final class VerdiFixtureAppDelegate: NSObject, NSApplicationDelegate {
    private var scenarioToRun: String = ""
    private var didSeeMainWindow = false
    private let windowLifecycle = VerdiAppDelegate()
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        windowLifecycle.applicationDidFinishLaunching(notification)
        print("VerdiFixtureAppDelegate: applicationDidFinishLaunching")
        let arguments = ProcessInfo.processInfo.arguments
        // Sync FixtureEvidence with FixtureContext
        FixtureEvidence.syncFromContext()
        
        // Extract scenario name
        if let idx = arguments.firstIndex(of: "--ui-fixture"),
           idx + 1 < arguments.count {
            scenarioToRun = arguments[idx + 1]
        }
        
        // A WindowGroup normally opens its initial window on launch, but under the XCUITest launch
        // context the fixture app sometimes comes up with only its menu-bar window, leaving the
        // accessibility driver nothing to drive. Ask for the main window explicitly, once, before
        // any test can close it; after that the normal window lifecycle takes over. Fixture only.
        for delay in [1.0, 2.0, 3.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.ensureMainWindow()
            }
        }

        // Run scenario after a brief delay to let the window appear
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            print("VerdiFixtureAppDelegate: Running scenario \(scenarioToRun)")
            if !scenarioToRun.isEmpty {
                await FixtureScenarioRunner.shared.run(scenario: scenarioToRun)
                print("VerdiFixtureAppDelegate: Scenario completed")
            }
        }
    }

    /// Opens the main window when the window group did not. Uses the same standard reopen request
    /// the production delegate relies on, so the sidebar accessibility shape is unchanged. Runs at
    /// most once per launch so it never resurrects a window a test deliberately closed.
    private func ensureMainWindow() {
        if NSApp.windows.contains(where: { $0.canBecomeMain }) {
            didSeeMainWindow = true
            return
        }
        guard !didSeeMainWindow else { return }
        didSeeMainWindow = true
        NSApp.activate(ignoringOtherApps: true)
        if let fileMenu = NSApp.mainMenu?.item(withTitle: "File")?.submenu,
           let newWindow = fileMenu.item(withTitle: "New Window"),
           fileMenu.index(of: newWindow) >= 0 {
            fileMenu.performActionForItem(at: fileMenu.index(of: newWindow))
            // A window opened from the menu is not always made key, and the tests' ⌘W, ⌘N and typed
            // keys go to the key window. Perform the same ordering SwiftUI would.
            DispatchQueue.main.async {
                NSApp.windows.first(where: { $0.canBecomeMain })?.makeKeyAndOrderFront(nil)
            }
            return
        }
        VerdiAppDelegate.reopenMainWindow()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        windowLifecycle.applicationShouldHandleReopen(sender, hasVisibleWindows: hasVisibleWindows)
    }
}

/// Local copy of WatcherMenuContent since the original is private in VerdiApp
private struct WatcherMenuContent: View {
    @State private var watcher = PRWatcher.shared
    
    var body: some View {
        Text(WatcherMenuSummary.text(
            queued: watcher.queued.count,
            isPaused: watcher.isPaused,
            isChecking: watcher.isChecking,
            nextCheck: watcher.nextCheck
        ))
        Divider()
        Button(watcher.isPaused ? "Resume" : "Pause") {
            if watcher.isPaused { watcher.resume() } else { watcher.pause() }
        }
        Button("Check now") {
            Task { await watcher.check() }
        }
        .disabled(watcher.isChecking)
        if !watcher.queued.isEmpty {
            Button("Skip all (\(watcher.queued.count))") { watcher.skipAll() }
        }
        Divider()
        Button("Open Verdi") { VerdiAppDelegate.reopenMainWindow() }
        Button("Quit Verdi") { NSApplication.shared.terminate(nil) }
    }
}
#endif

import SwiftUI
import AppKit
import SessionReplayKit

#if !FIXTURE_RUNTIME
public struct VerdiApp: App {
    @NSApplicationDelegateAdaptor(VerdiAppDelegate.self) private var appDelegate
    @State private var appearance: AppAppearanceSettings
    @AppStorage(PRWatchSettings.showInMenuBarKey) private var showWatcherInMenuBar = true

    public init() {
        // Before any store or service starts: a second copy must not touch them
        SingleInstance.handOverIfAlreadyRunning()
        AppIdentity.migrateBeforeStorageInitialization()
        CredentialStoreProvider.useProductionStore()
        _appearance = State(initialValue: AppAppearanceSettings.shared)
#if DEBUG
        UITourScreenshotBridge.shared.start()
        ViewTreeDump.startIfRequested()
#endif
        // The provider reads its own configuration and starts only after opt-in.
        CrashReportingService.shared.configure()

        // The `verdi` command line tool reaches the app through this socket.
        CLICommandServer.shared.startForApp()

        // The Dock badge is set from the watcher, so it keeps working with no window open.
        Task { @MainActor in
            PRWatcher.shared.startDockBadgeUpdates()
        }

        // Credential migration runs when the main window begins its browsing workflow.

        // Automatic account routing only reads a snapshot of what each gh account reaches. Fill it
        // at launch so the watcher's calls are routed before anyone opens Settings or Health.
        // Bounded: one `gh auth status`; the router owns and cancels the membership fetch it starts.
        Task.detached(priority: .utility) {
            _ = await GitHubCLIAccounts.available()
        }

        // Set up session recorder lifecycle observers
        Task { @MainActor in
            setupSessionRecorderLifecycleObservers()
        }

        // Load configuration (no credential access needed)
        Task { @MainActor in
            ConfigurationStore.shared.load()
        }

        // Request notification permissions on first launch
        Task {
            _ = await NotificationManagerFactory.makeShared().requestAuthorization()
        }
    }

    public var body: some Scene {
        WindowGroup {
            ContentView()
                .font(AppTypography.font(.body))
                // Keep native controls aligned with the app's action colour.
                .tint(appearance.palette.primary)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 800, height: 600)
        .commands {
            // The stock About panel only shows the version; ours lists every feature
            CommandGroup(replacing: .appInfo) {
                AboutMenuItem()
            }
            FindingsCommands()
            CommandPaletteCommands()
            ClipboardReviewCommands()
        }

        ReviewDiffWindowScene()

        Window("About Verdi", id: AboutMenuItem.windowID) {
            AboutView()
                .font(AppTypography.font(.body))
                .modifier(AppPaletteSurface())
                .frame(minWidth: 560, minHeight: 480)
                .tint(appearance.palette.primary)
        }
        .defaultSize(width: 650, height: 640)

        Window("Get started with Verdi", id: FirstRunSetupWindow.windowID) {
            FirstRunSetupWindow()
                .font(AppTypography.font(.body))
                .modifier(AppPaletteSurface())
                .tint(appearance.palette.primary)
        }
        .defaultSize(width: 860, height: 720)

        Settings {
            SettingsView()
                .font(AppTypography.font(.body))
                .modifier(AppPaletteSurface())
                .tint(appearance.palette.primary)
        }

        MenuBarExtra("Verdi", systemImage: "eye", isInserted: menuBarPresence) {
            WatcherMenuContent()
        }
        .menuBarExtraStyle(.menu)
    }

    /// SwiftUI writes this binding back while it updates the scene. Writing the same value into
    /// `@AppStorage` still republishes it, which invalidates the whole app and updates the scene
    /// again: the launch then never finishes and no window appears. Only a real change is stored.
    private var menuBarPresence: Binding<Bool> {
        Binding(
            get: { showWatcherInMenuBar },
            set: { newValue in
                guard newValue != showWatcherInMenuBar else { return }
                showWatcherInMenuBar = newValue
            }
        )
    }
}

#endif

/// The watcher's menu bar item: what it is doing now, and the few controls worth having while
/// the main window is closed or buried.
private struct WatcherMenuContent: View {
    @State private var watcher = PRWatcher.shared

    var body: some View {
        Text(WatcherMenuSummary.text(
            queued: watcher.queued.count,
            isPaused: watcher.isPaused,
            isChecking: watcher.isChecking,
            nextCheck: watcher.nextCheck,
            problems: watcher.lastCheckProblems.count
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

#if DEBUG
/// Debug-only bridge used by the accessibility tour. Capturing from inside the app avoids
/// macOS exposing a Stage Manager thumbnail or unrelated desktop content to external tools.
@MainActor
final class UITourScreenshotBridge {
    static let shared = UITourScreenshotBridge()
    static let captureNotification = Notification.Name("com.verdi.app.uiTourCapture.v2")
    private var observer: NSObjectProtocol?

    func start() {
        guard observer == nil else { return }
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Self.captureNotification,
            object: nil,
            queue: .main
        ) { notification in
            guard let path = notification.userInfo?["path"] as? String,
                  let pid = notification.userInfo?["pid"] as? String,
                  pid == String(ProcessInfo.processInfo.processIdentifier),
                  let title = notification.userInfo?["title"] as? String else { return }
            Task { @MainActor in self.capture(to: URL(fileURLWithPath: path), title: title) }
        }
    }

    private func capture(to url: URL, title: String) {
        let windows = NSApp.windows.filter { $0.isVisible && $0.title == title }
        guard windows.count == 1, let view = windows.first?.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        let effects = view.subviews.compactMap { visualEffects(in: $0) }.flatMap { $0 }
        let previousStates = effects.map { $0.state }
        effects.forEach { $0.state = .inactive }
        view.needsDisplay = true
        view.displayIfNeeded()
        view.cacheDisplay(in: view.bounds, to: bitmap)
        for (effect, state) in zip(effects, previousStates) { effect.state = state }
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url, options: .atomic)
    }

    private func visualEffects(in view: NSView) -> [NSVisualEffectView] {
        let own = (view as? NSVisualEffectView).map { [$0] } ?? []
        return own + view.subviews.flatMap { visualEffects(in: $0) }
    }
}
#endif

/// "About Verdi" in the application menu; opens the About window instead of the system panel
private struct AboutMenuItem: View {
    static let windowID = "about"
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("About Verdi") { openWindow(id: Self.windowID) }
    }
}

#if DEBUG
/// Debug-only: `-dumpViews YES` prints the main window's AppKit view tree with frames to stdout a
/// few seconds after launch, so a layout that overflows the window can be traced to the view that
/// demands the size.
@MainActor
enum ViewTreeDump {
    static func startIfRequested() {
        guard UserDefaults.standard.bool(forKey: "dumpViews") else { return }
        Task { @MainActor in
            // Repeats so a dump can be read after the operator has changed what the window shows
            while true {
                try? await Task.sleep(for: .seconds(6))
                guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }), let root = window.contentView else {
                    print("VIEWDUMP no visible window"); continue
                }
                print("VIEWDUMP ---- \(Date()) window frame \(window.frame) contentLayoutRect \(window.contentLayoutRect)")
                dump(root, depth: 0)
            }
        }
    }

    private static func dump(_ view: NSView, depth: Int) {
        let f = view.frame
        let name = String(describing: type(of: view))
        let hugging = view.contentHuggingPriority(for: .vertical).rawValue
        let fitting = view.fittingSize
        print("VIEWDUMP \(String(repeating: "  ", count: depth))\(name) frame=(\(Int(f.origin.x)),\(Int(f.origin.y)) \(Int(f.width))x\(Int(f.height))) fitting=\(Int(fitting.width))x\(Int(fitting.height)) hug=\(Int(hugging))")
        guard depth < 12 else { return }
        for sub in view.subviews { dump(sub, depth: depth + 1) }
    }
}

#endif

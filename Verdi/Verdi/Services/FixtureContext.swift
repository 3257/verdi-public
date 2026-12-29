import Foundation
import CoreGraphics

/// DEBUG-only: Global fixture environment installed at launch.
/// Must be set BEFORE any singleton initializes.
@MainActor
final class FixtureContext {
    nonisolated(unsafe) static var shared: FixtureContext?
    /// Set on the main actor during fixture installation before app services start, then read-only
    /// for that process. The fixture identity is never refreshed from gh or changed after launch.
    nonisolated(unsafe) static var githubIdentityData: Data?

    nonisolated let isActive: Bool = true
    let fixtureRoot: URL
    /// A deterministic window size for golden capture, e.g. `--ui-window-size 960x760`.
    let windowSize: CGSize?
    /// A forced appearance for golden capture, e.g. `--ui-appearance dark`.
    let appearance: String?
    /// A forced palette for golden capture, e.g. `--ui-palette nord`.
    let palette: String?
    /// A forced text size for golden capture, e.g. `--ui-text-size extraLarge`.
    let textSize: String?
    nonisolated(unsafe) private var _clock: Date
    var evidenceLog: FileHandle?

    nonisolated var clock: Date {
        _clock
    }

    private init(scenario: String, root: URL, evidencePath: String?, fixedDate: String?,
                 windowSize: CGSize?, appearance: String?, palette: String?, textSize: String?) {
        fixtureRoot = root.appendingPathComponent(scenario)
        self.windowSize = windowSize
        self.appearance = appearance
        self.palette = palette
        self.textSize = textSize

        if let fixedDate, let date = ISO8601DateFormatter().date(from: fixedDate) {
            _clock = date
        } else {
            _clock = Date(timeIntervalSince1970: 1_700_000_000) // 2023-11-14T22:13:20Z
        }

        if let evidencePath {
            let url = URL(fileURLWithPath: evidencePath)
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            FileManager.default.createFile(atPath: evidencePath, contents: nil)
            evidenceLog = try? FileHandle(forWritingTo: url)
            // Immediately sync to FixtureEvidence so it's available for any early operations
            FixtureEvidence.logFile = evidenceLog
            FixtureEvidence.fixedClock = _clock
        }
    }

    /// Parse launch arguments and install the fixture context.
    /// Call this at the very top of the fixture app entry point.
    static func installFromArguments() -> Bool {
        let args = ProcessInfo.processInfo.arguments

        guard let scenarioIdx = args.firstIndex(of: "--ui-fixture"),
              scenarioIdx + 1 < args.count else { return false }
        let scenario = args[scenarioIdx + 1]

        let root: URL
        if let rootIdx = args.firstIndex(of: "--ui-fixture-root"),
           rootIdx + 1 < args.count {
            root = URL(fileURLWithPath: args[rootIdx + 1])
        } else {
            let appSupport = FileManager.default.urls(
                for: .applicationSupportDirectory, in: .userDomainMask
            ).first!
            root = appSupport.appendingPathComponent("Verdi.fixtures")
        }

        var evidencePath: String?
        if let evIdx = args.firstIndex(of: "--ui-evidence"),
           evIdx + 1 < args.count {
            evidencePath = args[evIdx + 1]
        } else {
            evidencePath = root.appendingPathComponent("operations.jsonl").path
        }

        var fixedDate: String?
        if let dateIdx = args.firstIndex(of: "--ui-fixed-date"),
           dateIdx + 1 < args.count {
            fixedDate = args[dateIdx + 1]
        }

        // Golden capture controls: a fixed window size and a forced light/dark appearance, so a
        // baseline is reproducible independent of the developer's window or system theme.
        var windowSize: CGSize?
        if let sizeIdx = args.firstIndex(of: "--ui-window-size"),
           sizeIdx + 1 < args.count {
            let parts = args[sizeIdx + 1].lowercased().split(separator: "x")
            if parts.count == 2, let width = Double(parts[0]), let height = Double(parts[1]),
               width > 0, height > 0 {
                windowSize = CGSize(width: width, height: height)
            }
        }

        var appearance: String?
        if let appearanceIdx = args.firstIndex(of: "--ui-appearance"),
           appearanceIdx + 1 < args.count {
            appearance = args[appearanceIdx + 1].lowercased()
        }

        var palette: String?
        if let paletteIdx = args.firstIndex(of: "--ui-palette"),
           paletteIdx + 1 < args.count {
            // Palette raw values are case-sensitive (e.g. `highContrast`), so do not lowercase.
            palette = args[paletteIdx + 1]
        }

        var textSize: String?
        if let textSizeIdx = args.firstIndex(of: "--ui-text-size"),
           textSizeIdx + 1 < args.count {
            // Text-size raw values are case-sensitive (e.g. `extraLarge`), so do not lowercase.
            textSize = args[textSizeIdx + 1]
        }

        shared = FixtureContext(
            scenario: scenario,
            root: root,
            evidencePath: evidencePath,
            fixedDate: fixedDate,
            windowSize: windowSize,
            appearance: appearance,
            palette: palette,
            textSize: textSize
        )

        try? FileManager.default.createDirectory(at: shared!.fixtureRoot, withIntermediateDirectories: true)

        // UI tests may opt into a synthetic identity through their disposable fixture root.
        // Never inherit a prior fixture's account or touch a real gh session.
        let identityURL = shared!.fixtureRoot.appendingPathComponent("github-identity.json")
        if let data = try? Data(contentsOf: identityURL),
           (try? JSONDecoder().decode(GitHubIdentity.self, from: data)) != nil {
            githubIdentityData = data
        } else {
            githubIdentityData = nil
        }

        return true
    }
}

/// Global accessor for the active fixture context.
/// Returns nil when not in fixture mode, so production code paths remain untouched.
nonisolated var fixtureContext: FixtureContext? { FixtureContext.shared }

import Foundation

/// Which Claude Code configuration (and therefore which account and bill) the app's Claude
/// processes use: reviews, the duplicate check and investigations alike.
///
/// Claude Code reads `CLAUDE_CONFIG_DIR`; without it the CLI uses `~/.claude` and keeps the account
/// file at `~/.claude.json`. With it set, everything including `.claude.json` lives in that folder.
/// The default choice therefore *removes* an inherited `CLAUDE_CONFIG_DIR` rather than setting one,
/// so the result never depends on the shell the app was launched from.
enum ClaudeConfigSettings {
    enum Choice: String, CaseIterable, Identifiable, Sendable, Codable, Hashable {
        /// The CLI's own default, `~/.claude`
        case cliDefault
        /// `~/.claude-personal`, the folder the `claude-personal` shell alias uses
        case personal
        /// Any folder
        case custom

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .cliDefault: "Default (~/.claude)"
            case .personal: "Personal (~/.claude-personal)"
            case .custom: "Custom folder"
            }
        }
    }

    /// What the account file says about who is signed in
    struct Account: Equatable, Sendable {
        let email: String?
        let organization: String?
        let displayName: String?

        var label: String {
            [email, organization.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        }
    }

    private static let choiceKey = "claude.config.choice"
    private static let customPathKey = "claude.config.customPath"
    static let personalDirectory = "~/.claude-personal"
    static let defaultDirectory = "~/.claude"

    static var choice: Choice {
        get { UserDefaults.standard.string(forKey: choiceKey).flatMap(Choice.init) ?? .cliDefault }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: choiceKey) }
    }

    /// Tilde-relative or absolute path for the custom choice
    static var customPath: String {
        get { UserDefaults.standard.string(forKey: customPathKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: customPathKey) }
    }

    // MARK: Resolution (pure)

    /// The config folder for a choice, tilde expanded; nil when custom has no path yet
    static func directory(for choice: Choice, customPath: String) -> String? {
        switch choice {
        case .cliDefault: return expand(defaultDirectory)
        case .personal: return expand(personalDirectory)
        case .custom:
            let trimmed = customPath.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty ? nil : expand(trimmed)
        }
    }

    /// Value for `CLAUDE_CONFIG_DIR`; nil means "leave the CLI to its default", which the default
    /// choice needs because the CLI keeps `.claude.json` beside `~/.claude`, not inside it
    static func environmentValue(for choice: Choice, customPath: String) -> String? {
        choice == .cliDefault ? nil : directory(for: choice, customPath: customPath)
    }

    /// Where the account file lives for that folder
    static func accountFile(for choice: Choice, customPath: String) -> String? {
        switch choice {
        case .cliDefault: return expand("~/.claude.json")
        default: return directory(for: choice, customPath: customPath).map { $0 + "/.claude.json" }
        }
    }

    /// The settings.json whose `env` entries are passed to Claude processes
    static func settingsFile(for choice: Choice, customPath: String) -> String? {
        directory(for: choice, customPath: customPath).map { $0 + "/settings.json" }
    }

    /// Variables that pick the account, provider or model; only the chosen configuration's
    /// settings.json may supply them, never the environment the app was launched with
    static func isProviderVariable(_ key: String) -> Bool {
        key.hasPrefix("AWS_") || key.hasPrefix("ANTHROPIC_") || key.hasPrefix("CLAUDE_CODE_USE_")
            || key == "CLAUDE_CODE_OAUTH_TOKEN"
    }

    /// Drops inherited provider variables, then applies the settings file's `env`, which wins.
    /// The app copies it because some scopes pass `--setting-sources ""`, where the CLI reads no
    /// settings file itself.
    static func applySettingsEnvironment(_ settingsEnv: [String: String], to env: inout [String: String]) {
        env = env.filter { !isProviderVariable($0.key) }
        env.merge(settingsEnv) { _, fromSettings in fromSettings }
    }

    /// Applies the choice to a process environment
    static func apply(choice: Choice, customPath: String, to env: inout [String: String]) {
        if let value = environmentValue(for: choice, customPath: customPath) {
            env["CLAUDE_CONFIG_DIR"] = value
        } else {
            env.removeValue(forKey: "CLAUDE_CONFIG_DIR")
        }
    }

    /// Parses the `oauthAccount` block of a `.claude.json`
    static func parseAccount(_ data: Data) -> Account? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let account = root["oauthAccount"] as? [String: Any] else { return nil }
        return Account(email: account["emailAddress"] as? String,
                       organization: account["organizationName"] as? String,
                       displayName: account["displayName"] as? String)
    }

    // MARK: Current state

    static var resolvedDirectory: String? { directory(for: choice, customPath: customPath) }

    static func apply(to env: inout [String: String]) {
        apply(choice: choice, customPath: customPath, to: &env)
    }

    /// The configuration a repository's reviews run under: its own when set, else the app default.
    static func resolved(forRepoPath repoPath: String?) -> (choice: Choice, customPath: String) {
        resolved(
            overrides: RepositoryOverrideIndex.overrides(forRepoPath: repoPath),
            appChoice: choice,
            appCustomPath: customPath
        )
    }

    /// Pure form, so the fallback can be tested without the app's saved settings.
    /// A repository that names a choice but no folder still borrows the app's folder, which is
    /// what someone means by picking "custom" without typing a new path.
    static func resolved(
        overrides: RepositoryOverrideIndex.Overrides,
        appChoice: Choice,
        appCustomPath: String
    ) -> (choice: Choice, customPath: String) {
        guard let own = overrides.claudeConfig else { return (appChoice, appCustomPath) }
        return (own, overrides.claudeConfigPath ?? appCustomPath)
    }

    /// Applies the repository's configuration, so reviews of different repositories can run
    /// under different Claude accounts.
    static func apply(forRepoPath repoPath: String?, to env: inout [String: String]) {
        let resolved = resolved(forRepoPath: repoPath)
        apply(choice: resolved.choice, customPath: resolved.customPath, to: &env)
    }

    /// "Personal (~/.claude-personal)" or "Default (~/.claude) · app default"
    static func summary(forRepoPath repoPath: String?) -> String {
        let resolved = resolved(forRepoPath: repoPath)
        let isOwn = RepositoryOverrideIndex.overrides(forRepoPath: repoPath).claudeConfig != nil
        return isOwn ? resolved.choice.displayName : "\(resolved.choice.displayName) · app default"
    }

    static var settingsFilePath: String? { settingsFile(for: choice, customPath: customPath) }

    /// Account signed in to the chosen configuration, read from disk each time (cheap, small file)
    static func account(for choice: Choice = choice, customPath: String = customPath) -> Account? {
        guard let path = accountFile(for: choice, customPath: customPath),
              let data = FileManager.default.contents(atPath: path) else { return nil }
        return parseAccount(data)
    }

    static func account(forRepoPath repoPath: String?) -> Account? {
        let resolved = resolved(forRepoPath: repoPath)
        return account(for: resolved.choice, customPath: resolved.customPath)
    }

    typealias AuthStatus = ProviderAuthenticationStatus

    /// Bounded, read-only CLI probe. Never returns or logs raw command output or credentials.
    static func authStatus(forRepoPath repoPath: String? = nil) async -> AuthStatus {
        guard let executable = ExecutableFinder.find("claude") else {
            return AuthStatus(loggedIn: nil, description: "Claude executable not found.")
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["auth", "status"]
        await ProviderAuthenticationProbe.configure(
            process, repoPath: repoPath, providerType: .claudeCode
        ) { environment in
            apply(forRepoPath: repoPath, to: &environment)
        }
        let unverified = AuthStatus(
            loggedIn: nil,
            description: "Could not verify authentication. Run claude auth status with this configuration."
        )
        let output: ProcessOutput
        do {
            output = try await AsyncProcessRunner.shared.run(process, timeout: ProviderAuthenticationProbe.timeout)
        } catch AsyncProcessRunner.Failure.timedOut {
            return unverified
        } catch {
            return AuthStatus(loggedIn: nil, description: "Could not launch Claude authentication check.")
        }
        guard let root = try? JSONSerialization.jsonObject(with: output.stdout) as? [String: Any],
              let loggedIn = root["loggedIn"] as? Bool,
              output.status == (loggedIn ? 0 : 1) else {
            return unverified
        }
        let provider = root["apiProvider"] as? String
        let label: String = switch provider {
        case "bedrock": "Authenticated via Amazon Bedrock"
        case "vertex": "Authenticated via Google Vertex AI"
        case "foundry": "Authenticated via Microsoft Foundry"
        default: "Authenticated with Claude"
        }
        return AuthStatus(
            loggedIn: loggedIn,
            description: loggedIn
                ? label
                : "Not authenticated. Run claude with this configuration to sign in or configure your provider."
        )
    }

    static func directoryExists(for choice: Choice = choice, customPath: String = customPath) -> Bool {
        guard let dir = directory(for: choice, customPath: customPath) else { return false }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: dir, isDirectory: &isDir) && isDir.boolValue
    }

    static func directoryExists(forRepoPath repoPath: String?) -> Bool {
        let resolved = resolved(forRepoPath: repoPath)
        return directoryExists(for: resolved.choice, customPath: resolved.customPath)
    }

    /// One line for logs and Health, e.g. "Personal (~/.claude-personal), you@example.com (Org)"
    static var summary: String {
        var text = choice.displayName
        if choice == .custom { text += customPath.isEmpty ? " (not set)" : " (\(customPath))" }
        if let account = account(), !account.label.isEmpty { text += ", \(account.label)" }
        return text
    }

    private static func expand(_ path: String) -> String { (path as NSString).expandingTildeInPath }
}

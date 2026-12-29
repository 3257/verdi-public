import Foundation

/// One account the gh CLI holds credentials for.
struct GitHubCLIAccount: Identifiable, Hashable, Sendable {
    /// Login, as gh reports it
    let login: String
    /// Host the account belongs to, normally github.com
    let host: String
    /// gh runs every command as the active account unless a token overrides it
    let isActive: Bool

    var id: String { "\(host)/\(login)" }
}

/// The accounts gh knows about, and the token for a named one.
///
/// gh keeps several accounts per host but only one is active at a time, and no pull request
/// command takes a per-call account. The only per-invocation override is `GH_TOKEN`, so running
/// a repository's calls as a chosen account means asking gh for that account's token and putting
/// it in the environment.
enum GitHubCLIAccounts {

    // MARK: - Reading what gh has

    /// Every account in `gh auth status`.
    /// Also drops any cached token, so re-authenticating in gh is picked up without a restart.
    /// What each account reaches is refreshed in the background; routing keeps answering from the
    /// previous snapshot until the new one is ready.
    static func available() async -> [GitHubCLIAccount] {
#if FIXTURE_RUNTIME
        // Do not ask gh for accounts in a fixture app: gh may read its Keychain credential helper.
        if FixtureContext.shared?.isActive == true {
            return [GitHubCLIAccount(login: "fixture-account", host: "github.com", isActive: true)]
        }
#endif
        cache.removeAll()
        // gh writes status to stdout when logged in and to stderr when not; read both
        guard let result = await runAsync(["auth", "status"], includeStderr: true) else { return [] }
        let accounts = parseAccounts(from: result.output)
        GitHubAccountRouter.refreshReaches(for: accounts)
        return accounts
    }

    /// Parses the account lines of `gh auth status`.
    ///
    /// gh prints one "Logged in to <host> account <login> (<source>)" line per account, each
    /// followed by its own "- Active account: true|false" line. Anything else is ignored, so a
    /// change to the surrounding detail lines cannot break this.
    static func parseAccounts(from output: String) -> [GitHubCLIAccount] {
        var accounts: [(login: String, host: String)] = []
        var activeFlags: [Bool] = []

        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)

            if line.contains("Logged in to"), let parsed = parseLoginLine(line) {
                accounts.append(parsed)
                // Assume inactive until its own flag line says otherwise, so the two arrays
                // stay in step even when gh omits the flag.
                activeFlags.append(false)
            } else if line.hasPrefix("- Active account:"), !activeFlags.isEmpty {
                activeFlags[activeFlags.count - 1] = line.hasSuffix("true")
            }
        }

        return accounts.enumerated().map { index, account in
            GitHubCLIAccount(login: account.login, host: account.host, isActive: activeFlags[index])
        }
    }

    /// "✓ Logged in to github.com account octocat (keyring)" → (octocat, github.com)
    private static func parseLoginLine(_ line: String) -> (login: String, host: String)? {
        guard let hostStart = line.range(of: "Logged in to ") else { return nil }
        let rest = line[hostStart.upperBound...]
        guard let accountMarker = rest.range(of: " account ") else { return nil }
        let host = String(rest[..<accountMarker.lowerBound]).trimmingCharacters(in: .whitespaces)
        var login = String(rest[accountMarker.upperBound...]).trimmingCharacters(in: .whitespaces)
        // Drop the credential source gh appends, e.g. "(keyring)"
        if let parenthesis = login.firstIndex(of: "(") {
            login = String(login[..<parenthesis]).trimmingCharacters(in: .whitespaces)
        }
        guard !host.isEmpty, !login.isEmpty else { return nil }
        return (login, host)
    }

    // MARK: - Tokens

    /// Tokens change only when someone re-authenticates, and every gh call would otherwise pay
    /// for a subprocess, so they are held for the life of the process.
    private static let cache = TokenCache()

    /// The token gh holds for `login`, or nil when gh has no such account.
    ///
    /// Blocking bridge for the synchronous command-environment setup, which cannot await. A cache
    /// miss blocks the calling thread on gh, so async code uses `fetchToken(forAccount:)`.
    /// No MainActor code reaches it, and the launch `available()` warms every gh account's token
    /// through `GitHubAccountRouter.refreshReaches`.
    static func token(forAccount login: String) -> String? {
        if let cached = cache.value(for: login) { return cached }
        guard let result = run(["auth", "token", "--user", login]), result.succeeded,
              let token = validToken(from: result.output) else { return nil }
        cache.store(token, for: login)
        return token
    }

    /// `token(forAccount:)` for async callers: gh runs on the subprocess runner's queue.
    static func fetchToken(forAccount login: String) async -> String? {
        if let cached = cache.value(for: login) { return cached }
        guard let result = await runAsync(["auth", "token", "--user", login], includeStderr: false), result.succeeded,
              let token = validToken(from: result.output) else { return nil }
        cache.store(token, for: login)
        return token
    }

    /// gh reports a missing account as prose on the same stream as a token, for example
    /// "no oauth token found for github.com account octo-work". Anything with whitespace in it is
    /// such a message, and putting it in `GH_TOKEN` would fail every call with a bad credential
    /// rather than the truth.
    static func validToken(from output: String) -> String? {
        let candidate = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty,
              !candidate.contains(where: \.isWhitespace) else { return nil }
        return candidate
    }

    private final class TokenCache: @unchecked Sendable {
        private var tokens: [String: String] = [:]
        private let lock = NSLock()

        func value(for login: String) -> String? {
            lock.lock(); defer { lock.unlock() }
            return tokens[login]
        }

        func store(_ token: String, for login: String) {
            lock.lock(); defer { lock.unlock() }
            tokens[login] = token
        }

        func removeAll() {
            lock.lock(); defer { lock.unlock() }
            tokens.removeAll()
        }
    }

    // MARK: - Running gh

    /// gh with the shell's own tokens stripped, so the stored sessions are what answers.
    private static func ghProcess(_ arguments: [String]) -> Process? {
        guard let ghPath = ExecutableFinder.find("gh") else { return nil }

        let process = Process()
        process.executableURL = ghPath
        process.arguments = arguments
        ExecutableFinder.configureEnvironment(for: process)
        var env = process.environment ?? [:]
        env.removeValue(forKey: "GH_TOKEN")
        env.removeValue(forKey: "GITHUB_TOKEN")
        process.environment = env
        return process
    }

    /// Blocking pipe reads stay on the runner's queue, off Swift's cooperative pool.
    private static func runAsync(_ arguments: [String],
                                 includeStderr: Bool) async -> (output: String, succeeded: Bool)? {
        guard let process = ghProcess(arguments),
              let result = try? await AsyncProcessRunner.shared.run(process) else { return nil }
        let data = includeStderr ? result.stdout + Data("\n".utf8) + result.stderr : result.stdout
        guard let output = String(bytes: data, encoding: .utf8) else { return nil }
        return (output, result.status == 0)
    }

    private static func run(_ arguments: [String]) -> (output: String, succeeded: Bool)? {
        guard let process = ghProcess(arguments) else { return nil }

        // gh writes status to stdout when logged in and to stderr when not; read both
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        do {
            try process.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard let output = String(data: data, encoding: .utf8) else { return nil }
        return (output, process.terminationStatus == 0)
    }
}

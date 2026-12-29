import Foundation
import Dispatch

/// Asks the gh CLI which account its stored session belongs to
enum GitHubCLISessionProbe {
    /// Async form for SwiftUI setup/status checks. The synchronous Process probe runs on a
    /// bounded utility queue rather than blocking the main actor or creating an untracked Task.
    static func loggedInAccount() async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: loggedInAccount())
            }
        }
    }

    /// Returns the account name from `gh auth status`, or nil when gh is missing or not logged in.
    /// Runs synchronously; call from a background task.
    static func loggedInAccount() -> String? {
#if FIXTURE_RUNTIME
        // The isolated UI app must not inspect the operator's gh session or its Keychain-backed
        // credential helper. Settings still needs a stable account label for layout coverage.
        if FixtureContext.shared?.isActive == true { return "fixture-account" }
#endif
        guard let ghPath = ExecutableFinder.find("gh") else { return nil }

        let process = Process()
        process.executableURL = ghPath
        process.arguments = ["auth", "status"]
        // Probe the stored session itself, so strip any token the shell exported
        ExecutableFinder.configureEnvironment(for: process)
        var env = process.environment ?? [:]
        env.removeValue(forKey: "GH_TOKEN")
        env.removeValue(forKey: "GITHUB_TOKEN")
        process.environment = env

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
        return parseAccount(from: output)
    }

    /// Extract the account from a line like "✓ Logged in to github.com account octocat (keyring)"
    static func parseAccount(from output: String) -> String? {
        for line in output.split(separator: "\n") {
            guard line.contains("Logged in to") else { continue }
            let words = line.split(separator: " ")
            if let index = words.firstIndex(of: "account"), index + 1 < words.count {
                return String(words[index + 1])
            }
        }
        return nil
    }
}

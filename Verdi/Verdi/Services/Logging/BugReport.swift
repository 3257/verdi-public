import AppKit
import Foundation
import SessionReplayKit

/// One text block a user can paste into an issue: versions, the settings that shape behaviour,
/// the Health results and the session log. Everything passes through `LogRedactor`; account
/// names and e-mails are never included.
enum BugReport {
    /// Gathers the live inputs and renders them
    @MainActor
    static func compose() async -> String {
        let settings = [
            "GitHub connection: \(GitHubAuthMode.current().rawValue)",
            "Review provider (app default): \(PRReviewProviderManager.shared.currentProvider.name)",
            "Claude configuration (app default): \(ClaudeConfigSettings.choice.displayName)",
            "Codex configuration (app default): \(CodexConfigSettings.homePath.isEmpty ? "CLI default" : CodexConfigSettings.homePath)",
            "Agent context: \(ReviewAgentContextSettings.summary)",
            "Severity words (default): \(SeveritySchemeSettings.appDefault.promptWordList)",
            "Watcher: \(PRWatchSettings.enabled ? "\(PRWatchSettings.paused ? "paused" : "on"), every \(PRWatchSettings.intervalMinutes) min, duty days \(PRWatchSettings.activeWeekdays.sorted()), auto-review \(PRWatchSettings.autoReview ? "on" : "off"), readiness gate \(PRWatchSettings.requireReady ? "on" : "off")" : "off")",
            "Worktrees: \(ReviewWorktreeSettings.useWorktrees ? "on" : "off"), inline files \(ReviewContextSettings.inlineChangedFiles ? "on" : "off")",
            "Repositories: \(ConfigurationStore.shared.repositories.map { "\($0.repoPath)\($0.isEnabled ? "" : " (disabled)")" }.joined(separator: ", "))"
        ]
        let repositories = ConfigurationStore.shared.repositories
        let manager = PRReviewProviderManager.shared
        let providers = HealthChecker.providersByRepoPath(repositories) { manager.provider(forRepoPath: $0) }
        let health = await HealthChecker.run(repositories: repositories, provider: manager.currentProvider, providersByRepoPath: providers)
        let sessionLog = await SessionRecorder.shared.exportReadable()
        return render(appVersion: "\(AppInfo.version) (\(AppInfo.build))",
                      osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                      settings: settings, health: health,
                      commands: Array(CommandLog.shared.records.suffix(60)), sessionLog: sessionLog,
                      redactWords: [GitHubIdentityStore.current()?.login].compactMap { $0 })
    }

    /// Pure rendering, so the scrubbing can be tested on realistic input
    static func render(appVersion: String, osVersion: String, settings: [String], health: [HealthCheckResult],
                       commands: [CommandRecord], sessionLog: String, redactWords: [String] = [], now: Date = Date()) -> String {
        var lines: [String] = []
        lines.append("Verdi bug report")
        lines.append("Generated: \(now.formatted(.iso8601))")
        lines.append("App: \(appVersion)")
        lines.append("macOS: \(osVersion)")
        lines.append("")
        lines.append("## Settings")
        lines.append(contentsOf: settings)
        lines.append("")
        lines.append("## Health")
        for result in health {
            lines.append("- [\(label(result.state))] \(result.title): \(result.detail)")
        }
        lines.append("")
        lines.append("## Recent commands")
        if commands.isEmpty { lines.append("(none this session)") }
        for record in commands {
            let status = record.status.map { $0 == 0 ? "ok" : "exit \($0)" } ?? "running"
            let duration = record.duration.map { String(format: "%.1fs", $0) } ?? ""
            lines.append("- \(record.startedAt.formatted(date: .omitted, time: .standard)) \(status) \(duration) \(record.shellLine)")
        }
        lines.append("")
        lines.append("## Session log")
        lines.append(sessionLog)
        // Second pass over everything: catches paths and addresses recorded before scrubbing existed,
        // then the signed-in GitHub login, which the redactor cannot recognise on its own
        var text = LogRedactor.scrub(lines.joined(separator: "\n"))
        for word in redactWords where word.count >= 3 {
            text = text.replacingOccurrences(of: word, with: "<login>", options: .caseInsensitive)
        }
        return text
    }

    private static func label(_ state: HealthState) -> String {
        switch state {
        case .ok: "ok"
        case .warning: "warning"
        case .error: "error"
        case .info: "info"
        }
    }
}

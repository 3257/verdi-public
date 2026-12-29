import Foundation
import Observation
import SessionReplayKit

/// One external command the app ran: gh, git, claude or another provider
struct CommandRecord: Identifiable, Equatable, Sendable {
    let id: UUID
    let startedAt: Date
    let executable: String
    /// Arguments with the prompt body and any secrets replaced
    let arguments: [String]
    var finishedAt: Date?
    var status: Int32?

    var isRunning: Bool { status == nil }
    var duration: TimeInterval? { finishedAt.map { $0.timeIntervalSince(startedAt) } }

    /// The command as you would type it in Terminal
    var shellLine: String { CommandLog.shellLine(executable: executable, arguments: arguments) }
}

/// Presentation policy shared by the Debug command list and its focused tests.
enum RecentCommandSelection {
    static func shown(_ records: [CommandRecord], onlyFailures: Bool, limit: Int = 40) -> [CommandRecord] {
        let newestFirst = records.reversed()
        let filtered = onlyFailures
            ? newestFirst.filter { ($0.status ?? 0) != 0 && !$0.isRunning }
            : Array(newestFirst)
        return Array(filtered.prefix(max(0, limit)))
    }
}

/// Ring buffer of the commands the app launched, for the Debug pane and for error details.
/// Filled from `ExecutableFinder.configureEnvironment`, which every launch passes through.
@MainActor @Observable
final class CommandLog {
    static let shared = CommandLog()
    static let capacity = 200

    private(set) var records: [CommandRecord] = []
    private var observers: [UUID: ObserverToken] = [:]
    /// Processes that terminated before their record landed on the main actor (a fast command
    /// can exit while the install hop is still queued); applied in `install`.
    private var pendingCompletions: [UUID: Int32] = [:]

    /// Remembers a process about to run and completes the record when it exits.
    /// Nonisolated so a process launch never blocks on the main run loop: the observer is
    /// registered synchronously on the calling thread and only the record bookkeeping is
    /// handed to the main actor, without waiting.
    nonisolated static func track(_ process: Process, redactAllArguments: Bool = false) {
        guard let executable = process.executableURL?.lastPathComponent else { return }
        let record = CommandRecord(id: UUID(), startedAt: Date(), executable: executable,
                                   arguments: redact(executable: executable, arguments: process.arguments ?? [], redactAllArguments: redactAllArguments))
        // Register now, on this thread, so even a sub-millisecond process cannot terminate
        // before the observer exists (the listener is delivered on the main queue).
        // Observes every name for this process: `didTerminateNotification`, or `notLaunched`
        // when `run()` failed and no termination will ever arrive.
        // The block takes the process from the notification and never captures it: a captured
        // process stayed alive, with its pipes open, until the observer went, and a command whose
        // termination was never delivered held two descriptors for the rest of the session.
        let token = NotificationCenter.default.addObserver(
            forName: nil, object: process, queue: .main
        ) { notification in
            let status: Int32
            switch notification.name {
            case Process.didTerminateNotification:
                guard let process = notification.object as? Process else { return }
                status = process.terminationStatus
            case notLaunchedNotification: status = notLaunchedStatus
            default: return
            }
            MainActor.assumeIsolated {
                shared.finish(record.id, status: status)
            }
        }
        // Hand the record to the main actor without waiting; if the process exits before this
        // lands, `finish` stashes the completion and `install` applies it.
        Task { @MainActor in
            shared.install(record, observer: ObserverToken(value: token))
        }
    }

    nonisolated static let notLaunchedNotification = Notification.Name("com.verdi.commandLog.notLaunched")
    /// Shown as "exit -1": no real process returns a negative status.
    nonisolated static let notLaunchedStatus: Int32 = -1

    /// Completes the record of a tracked process that never started, because `run()` threw
    /// or the launch was cancelled first. Without it the Debug pane shows it as running forever.
    nonisolated static func notLaunched(_ process: Process) {
        NotificationCenter.default.post(name: notLaunchedNotification, object: process)
    }

    @MainActor
    private func install(_ record: CommandRecord, observer: ObserverToken) {
        records.append(record)
        if let status = pendingCompletions.removeValue(forKey: record.id) {
            // The process already exited before this record landed; complete it now.
            NotificationCenter.default.removeObserver(observer.value)
            complete(record.id, status: status)
        } else {
            observers[record.id] = observer
        }
        if records.count > Self.capacity {
            let count = records.count - Self.capacity
            let evicted = records.prefix(count).map(\.id)
            records.removeFirst(count)
            removeObservers(for: evicted)
        }
    }

    @MainActor
    private func finish(_ id: UUID, status: Int32) {
        if records.contains(where: { $0.id == id }) {
            complete(id, status: status)
        } else {
            // Not installed yet (fast process beat the hop): apply when it lands.
            pendingCompletions[id] = status
        }
        if let observer = observers.removeValue(forKey: id) {
            NotificationCenter.default.removeObserver(observer.value)
        }
    }

    @MainActor
    private func complete(_ id: UUID, status: Int32) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        records[index].finishedAt = Date()
        records[index].status = status
        let record = records[index]
        // One line per command in the session log, scrubbed, so exported logs show what ran
        Task {
            await SessionRecorder.shared.recordNetworkResult(
                service: "cli", operation: record.executable, success: status == 0,
                summary: LogRedactor.scrub(record.shellLine), duration: record.duration,
                errorMessage: status == 0 ? nil : "exit \(status): \(LogRedactor.scrub(record.shellLine))"
            )
        }
    }

    /// Most recent command whose executable matches, finished or not
    func last(executable: String) -> CommandRecord? {
        records.last { $0.executable == executable }
    }

    func clear() {
        records.removeAll()
        pendingCompletions.removeAll()
        removeObservers(for: Array(observers.keys))
    }

    private func removeObservers(for ids: [UUID]) {
        for id in ids {
            if let observer = observers.removeValue(forKey: id) {
                NotificationCenter.default.removeObserver(observer.value)
            }
        }
    }

    /// NotificationCenter's block-observer token, boxed so it can pass through the coordinator
    /// hop without exposing the raw (non-Sendable) protocol.
    private struct ObserverToken: @unchecked Sendable {
        let value: NSObjectProtocol
    }

    // MARK: Pure helpers

    /// Drops what must not be copied around: the review prompt body and anything token-like
    nonisolated static func redact(executable: String, arguments: [String], redactAllArguments: Bool = false) -> [String] {
        if redactAllArguments { return ["<arguments redacted>"] }
        var out: [String] = []
        var skipNext = false
        for argument in arguments {
            if skipNext {
                out.append("<prompt, \(argument.count) chars>")
                skipNext = false
                continue
            }
            if argument == "-p" || argument == "--prompt" { out.append(argument); skipNext = true; continue }
            if argument.hasPrefix("--body=") { out.append("--body=<text>"); continue }
            if argument.range(of: #"gh[pousr]_[A-Za-z0-9]{20,}"#, options: .regularExpression) != nil { out.append("<token>"); continue }
            // Custom commands may name the prompt flag themselves. Review prompts are large
            // multi-line values; redact them even when the placeholder was expanded into an
            // otherwise unfamiliar argument position.
            if argument.count >= 200 || argument.contains("\n") {
                out.append("<text, \(argument.count) chars>")
                continue
            }
            out.append(argument)
        }
        // gh pr comment --body <text>: the value follows the flag
        if let index = out.firstIndex(of: "--body"), index + 1 < out.count { out[index + 1] = "<text>" }
        // `codex exec` receives its prompt as its final positional argument rather than after
        // `--prompt`. It contains PR code and instructions just like Claude's `-p` value.
        if executable == "codex", arguments.first == "exec", let index = out.indices.last {
            out[index] = "<prompt, \(arguments[index].count) chars>"
        }
        return out
    }

    /// Single-quotes anything with spaces or shell characters
    nonisolated static func shellLine(executable: String, arguments: [String]) -> String {
        ([executable] + arguments).map { part in
            if part.isEmpty { return "''" }
            let safe = part.allSatisfy { $0.isLetter || $0.isNumber || "-_./=:,@+#%".contains($0) }
            return safe ? part : "'" + part.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }.joined(separator: " ")
    }

    /// What a failure usually means and the command that confirms it
    nonisolated static func hint(stderr: String) -> String? {
        let text = stderr.lowercased()
        if text.contains("http 307") || text.contains("http 301") {
            return "The repository has moved or been renamed; GitHub redirects writes. Check with: gh repo view <owner/repo> --json nameWithOwner, then rename the entry in Settings → Repositories."
        }
        if text.contains("http 404") {
            return "Not found, or no access with this account. Check: gh repo view <owner/repo> and gh auth status."
        }
        if text.contains("http 401") || text.contains("http 403") || text.contains("not logged in") || text.contains("authentication") {
            return "Authentication or scope problem. Check: gh auth status; add scopes with gh auth refresh -s read:org,repo."
        }
        if text.contains("http 422") {
            return "GitHub rejected the request body: usually a comment on a line that is not part of the diff, or a stale commit. Open the PR and check the file and line."
        }
        if text.contains("rate limit") || text.contains("http 429") {
            return "Rate limited by GitHub. Wait a few minutes; check with: gh api rate_limit."
        }
        if text.contains("could not resolve host") || text.contains("network is unreachable") || text.contains("timed out") {
            return "Network problem reaching GitHub."
        }
        return nil
    }
}

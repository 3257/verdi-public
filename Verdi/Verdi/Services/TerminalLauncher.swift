import AppKit
import Foundation

/// A shell script that the user's default terminal app runs from a `.command` file.
///
/// The script never contains credentials: only directories, configuration folder paths,
/// session ids and the CLI arguments. A long opening prompt goes through a separate file, so
/// quotes and new lines in it need no shell escaping.
struct TerminalScript: Equatable, Sendable {
    /// Folder the CLI runs in
    var directory: String
    /// Absolute path of the CLI
    var executable: String
    var arguments: [String]
    /// Non-secret variables for the CLI, such as `CLAUDE_CONFIG_DIR`. Passed through `env`, so
    /// the login shell's profile cannot replace them.
    var environment: [String: String] = [:]
    /// File that holds the opening prompt; the script reads it, deletes it and appends it as
    /// the last CLI argument
    var promptFile: URL?
    /// Shell lines that run before the CLI. They must already be quoted.
    var setup: [String] = []
    /// Shell lines that run when the script exits, also when the window is closed. They must
    /// already be quoted.
    var cleanup: [String] = []
    /// Login shell that resolves the user's PATH for the CLI's own subprocesses
    var shell: String = TerminalScript.userShell

    static var userShell: String {
        // fish does not accept the POSIX `-c '"$@"'` form used below
        ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.hasSuffix("fish") ? nil : $0 } ?? "/bin/zsh"
    }

    /// Single-quotes every word, so no character in it has a shell meaning
    static func quote(_ word: String) -> String {
        "'" + word.replacing("'", with: "'\\''") + "'"
    }

    func render() -> String {
        var lines = ["#!/bin/zsh", "rm -f \"$0\""]
        if let promptFile {
            lines.append("prompt=\"$(cat \(Self.quote(promptFile.path)))\"")
            lines.append("rm -f \(Self.quote(promptFile.path))")
        }
        if !cleanup.isEmpty {
            lines.append("verdi_cleanup() {")
            lines += cleanup.map { "  " + $0 }
            lines.append("}")
            lines.append("trap verdi_cleanup EXIT")
            // `exit` runs the EXIT trap. INT gets a no-op handler instead of being ignored,
            // because an ignored signal stays ignored in the CLI and would break its Ctrl-C.
            lines.append("trap 'exit 129' HUP")
            lines.append("trap 'exit 143' TERM")
            lines.append("trap ':' INT")
        }
        lines.append("cd \(Self.quote(directory)) || { print -r -- \(Self.quote("Verdi: the folder is gone: \(directory)")); exit 1; }")
        lines += setup
        let environmentWords = environment.sorted { $0.key < $1.key }.map { Self.quote("\($0.key)=\($0.value)") }
        var command = ["/usr/bin/env"].map(Self.quote) + environmentWords + ([executable] + arguments).map(Self.quote)
        if promptFile != nil { command.append("\"$prompt\"") }
        // Not `exec`: the script must outlive the CLI so the cleanup trap runs.
        lines.append("\(Self.quote(shell)) -ilc '\"$@\"' verdi \(command.joined(separator: " "))")
        lines.append("")
        return lines.joined(separator: "\n")
    }
}

/// Opens a terminal session. Tests and the fixture app use a recording double.
@MainActor
protocol TerminalOpening {
    /// Starts the script in a terminal window; `prompt`, when present, is written to the
    /// script's `promptFile`
    func open(_ script: TerminalScript, prompt: String?) throws
}

/// Opens a `.command` file with the user's default terminal app. This needs no Automation
/// permission, and the terminal app is whichever one the user set for `.command` files.
struct SystemTerminalOpener: TerminalOpening {
    nonisolated static let folderName = "Verdi-Terminal"

    nonisolated static var folder: URL {
        FileManager.default.temporaryDirectory.appending(path: folderName)
    }

    /// A new, unused prompt file location for a script
    nonisolated static func newPromptFile() -> URL {
        folder.appending(path: "\(UUID().uuidString).txt")
    }

    func open(_ script: TerminalScript, prompt: String?) throws {
        let folder = Self.folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        if let prompt, let promptFile = script.promptFile {
            try Data(prompt.utf8).write(to: promptFile, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: promptFile.path)
        }
        let commandFile = folder.appending(path: "\(UUID().uuidString).command")
        try Data(script.render().utf8).write(to: commandFile, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: commandFile.path)
        guard NSWorkspace.shared.open(commandFile) else {
            try? FileManager.default.removeItem(at: commandFile)
            if let promptFile = script.promptFile { try? FileManager.default.removeItem(at: promptFile) }
            throw TerminalLaunchError.couldNotOpen
        }
    }
}

/// Asks a `ReviewTerminalInstructionPrompt` as a sheet on the app's window
@MainActor
enum ReviewTerminalInstructionAlert {
    static func present(_ prompt: ReviewTerminalInstructionPrompt) async -> ReviewTerminalInstructionPrompt.Choice {
        // Without a window there is nowhere to ask, and the session must not open unasked
        guard let window = NSApp.mainWindow ?? NSApp.keyWindow
            ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else { return .cancel }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = prompt.title
        alert.informativeText = prompt.message
        for choice in prompt.choices {
            let button = alert.addButton(withTitle: choice.title)
            // AppKit gives Return to the first button whatever it does
            if choice != .cancel { button.keyEquivalent = choice == prompt.defaultChoice ? "\r" : "" }
        }
        let response = await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return prompt.choices.indices.contains(index) ? prompt.choices[index] : .cancel
    }
}

enum TerminalLaunchError: LocalizedError, Equatable {
    case couldNotOpen

    var errorDescription: String? {
        switch self {
        case .couldNotOpen:
            "macOS could not open a terminal window. Check which app opens .command files in Finder's Get Info."
        }
    }
}

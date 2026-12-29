import Foundation

// MARK: - Custom Provider

/// PR review provider using a custom user-defined command
struct CustomProvider: CLIReviewProvider {
    let type: PRReviewProviderType = .custom
    let name = "Custom Command"
    let icon = "command"
    let description = "User-defined command for PR review"

    var capabilities: ReviewProviderCapabilities { [] }
    /// The command is the user's own tool and may call gh for a repository on another account
    var receivesGitHubToken: Bool { true }

    let customCommand: String
    let customArguments: String
    let configuration: PRReviewProviderConfiguration

    init(
        customCommand: String,
        customArguments: String,
        configuration: PRReviewProviderConfiguration = .empty
    ) {
        self.customCommand = customCommand
        self.customArguments = customArguments
        self.configuration = configuration
    }

    var executableName: String {
        // Extract executable from custom command (first word)
        customCommand.split(separator: " ").first.map(String.init) ?? customCommand
    }

    var isAvailable: Bool {
        guard !customCommand.isEmpty else { return false }
        return ExecutableFinder.find(executableName) != nil
    }

    var setupGuide: ReviewProviderSetupGuide {
        ReviewProviderSetupGuide(
            configureHint: "Set a command and arguments in Settings → Review, then choose Custom Command here."
        )
    }

    func buildArguments(prURL: URL, prompt: String) -> [String] {
        // Tokenize the template before substitution so spaces in the prompt remain in one argv
        // element. Handle shell-style quotes and escapes without invoking a shell.
        var args = Self.tokenize(customArguments).map {
            $0.replacingOccurrences(of: "{url}", with: prURL.absoluteString)
                .replacingOccurrences(of: "{prompt}", with: prompt)
        }

        // If no arguments specified, use a simple prompt argument
        if args.isEmpty {
            args = [prompt]
        }

        return args
    }

    private static func tokenize(_ template: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quote: Character?
        var escaping = false
        var tokenStarted = false
        for character in template {
            if escaping {
                current.append(character)
                escaping = false
                tokenStarted = true
            } else if character == "\\", quote != "'" {
                escaping = true
                tokenStarted = true
            } else if let activeQuote = quote {
                if character == activeQuote { quote = nil } else { current.append(character) }
                tokenStarted = true
            } else if character == "'" || character == "\"" {
                quote = character
                tokenStarted = true
            } else if character.isWhitespace {
                if tokenStarted {
                    result.append(current)
                    current = ""
                    tokenStarted = false
                }
            } else {
                current.append(character)
                tokenStarted = true
            }
        }
        if escaping { current.append("\\") }
        if tokenStarted { result.append(current) }
        return result
    }
}

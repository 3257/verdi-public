import Foundation

/// Turns the `verdi` command line into a request. Pure, so the app's unit tests cover it.
enum CLIArguments {
    enum Parsed: Equatable {
        case request(CLIRequest, json: Bool)
        case help(String)
        case usageError(String)
    }

    /// - Parameters:
    ///   - standardInput: reads all of standard input; called only when the text comes from there
    ///   - standardInputIsTerminal: whether standard input is an interactive terminal
    static func parse(_ arguments: [String], standardInputIsTerminal: Bool,
                      standardInput: () -> String) -> Parsed {
        var words = arguments[...]
        guard let command = words.popFirst(), !["help", "-h", "--help"].contains(command) else { return .help(usage) }
        let json = words.contains("--json")
        let rest = Array(words.filter { $0 != "--json" })

        switch command {
        case "version", "--version", "status", "doctor":
            let bare: [String: CLIRequest.Command] = ["version": .version, "--version": .version,
                                                      "status": .status, "doctor": .doctor]
            guard let kind = bare[command] else { return .usageError("Unknown command '\(command)'") }
            return rest.isEmpty ? .request(CLIRequest(command: kind), json: json)
                : .usageError("\(kind.rawValue) takes no arguments")
        case "review":
            return parseReview(rest, json: json, standardInputIsTerminal: standardInputIsTerminal,
                               standardInput: standardInput)
        case "prs":
            return parsePullRequests(rest, json: json)
        case "repos":
            return parseRepositories(rest, json: json)
        case "results", "wait", "stop", "open":
            return parsePullRequestCommand(command, rest, json: json)
        case "watcher":
            return parseWatcher(rest, json: json)
        case "post", "approve", "comment", "skip":
            return CLIWriteArguments.parse(command, rest, json: json, standardInput: standardInput)
        default:
            return .usageError("Unknown command '\(command)'. Run `verdi help`.")
        }
    }

    private static func parseReview(_ words: [String], json: Bool, standardInputIsTerminal: Bool,
                                    standardInput: () -> String) -> Parsed {
        var request = CLIRequest(command: .review)
        var texts: [String] = []
        var readsStandardInput = false
        var index = 0
        while index < words.count {
            let word = words[index]
            switch word {
            case "--again":
                request.again = true
            case "--preset":
                guard index + 1 < words.count else { return .usageError("--preset needs a preset name") }
                index += 1
                request.preset = words[index]
            case "-":
                readsStandardInput = true
            default:
                guard !word.hasPrefix("--") else { return .usageError("Unknown option '\(word)' for review") }
                texts.append(word)
            }
            index += 1
        }
        // `pbpaste | verdi review` works without the `-`
        if texts.isEmpty, !standardInputIsTerminal { readsStandardInput = true }
        if readsStandardInput { texts.append(standardInput()) }
        let text = texts.joined(separator: "\n")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .usageError("review needs pull request links, as arguments or on standard input (`-`)")
        }
        request.text = text
        return .request(request, json: json)
    }

    private static func parsePullRequests(_ words: [String], json: Bool) -> Parsed {
        var request = CLIRequest(command: .prs)
        var index = 0
        while index < words.count {
            switch words[index] {
            case "--repo":
                guard index + 1 < words.count else { return .usageError("--repo needs owner/repo") }
                index += 1
                request.repo = words[index]
            case "--all-open":
                request.allOpen = true
            default:
                return .usageError("Unknown argument '\(words[index])' for prs")
            }
            index += 1
        }
        return .request(request, json: json)
    }

    /// `results <pr> [--all]`, `wait <pr…> [--timeout S]`, `stop <pr…> | --queue`, `open <pr>`
    private static func parsePullRequestCommand(_ command: String, _ words: [String], json: Bool) -> Parsed {
        let kinds: [String: CLIRequest.Command] = ["results": .results, "wait": .wait, "stop": .stop, "open": .open]
        guard let kind = kinds[command] else { return .usageError("Unknown command '\(command)'") }
        var request = CLIRequest(command: kind)
        var names: [String] = []
        var index = 0
        while index < words.count {
            let word = words[index]
            switch (word, kind) {
            case ("--all", .results):
                request.all = true
            case ("--queue", .stop):
                request.queue = true
            case ("--timeout", .wait):
                guard index + 1 < words.count, let seconds = Int(words[index + 1]), seconds > 0 else {
                    return .usageError("--timeout needs a number of seconds")
                }
                index += 1
                request.timeoutSeconds = seconds
            default:
                guard !word.hasPrefix("--") else { return .usageError("Unknown option '\(word)' for \(command)") }
                names.append(word)
            }
            index += 1
        }
        return finishPullRequestCommand(request, names: names, json: json)
    }

    private static func finishPullRequestCommand(_ request: CLIRequest, names: [String], json: Bool) -> Parsed {
        let command = request.command.rawValue
        if request.queue == true {
            return names.isEmpty ? .request(request, json: json)
                : .usageError("stop --queue takes no pull requests")
        }
        guard !names.isEmpty else { return .usageError("\(command) needs a pull request: a URL or owner/repo#123") }
        if request.command == .results || request.command == .open, names.count > 1 {
            return .usageError("\(command) takes one pull request")
        }
        var request = request
        request.pullRequests = names
        return .request(request, json: json)
    }

    private static func parseWatcher(_ words: [String], json: Bool) -> Parsed {
        guard words.count <= 1 else { return .usageError("watcher takes one of status, pause, resume, check") }
        guard let word = words.first else { return .request(CLIRequest(command: .watcher), json: json) }
        guard let action = CLIRequest.WatcherAction(rawValue: word) else {
            return .usageError("Unknown watcher command '\(word)'. Use status, pause, resume or check.")
        }
        var request = CLIRequest(command: .watcher)
        request.watcherAction = action
        return .request(request, json: json)
    }

    private static func parseRepositories(_ words: [String], json: Bool) -> Parsed {
        guard let subcommand = words.first, subcommand != "list" else {
            return words.count <= 1 ? .request(CLIRequest(command: .reposList), json: json)
                : .usageError("repos list takes no arguments")
        }
        switch subcommand {
        case "add": return parseRepositoryAdd(words, json: json)
        case "remove", "enable", "disable", "watch", "unwatch", "set":
            return parseRepositoryChange(subcommand, Array(words.dropFirst()), json: json)
        default: return .usageError("Unknown repos command '\(subcommand)'")
        }
    }

    /// `repos remove|enable|disable|watch|unwatch|set OWNER/REPO …`
    private static func parseRepositoryChange(_ subcommand: String, _ words: [String], json: Bool) -> Parsed {
        var request = CLIRequest(command: subcommand == "remove" ? .reposRemove : .reposSet)
        let toggles: [String: (inout CLIRequest) -> Void] = [
            "enable": { $0.enabled = true }, "disable": { $0.enabled = false },
            "watch": { $0.watch = true }, "unwatch": { $0.watch = false }
        ]
        toggles[subcommand]?(&request)
        var index = 0
        while index < words.count {
            let word = words[index]
            switch (word, subcommand) {
            case ("--confirm", "remove"):
                request.confirm = true
            case ("--local-path", "set"), ("--preset", "set"), ("--previous-name", "set"):
                guard index + 1 < words.count else { return .usageError("\(word) needs a value") }
                index += 1
                switch word {
                case "--preset": request.preset = words[index]
                case "--previous-name": request.previousNames = (request.previousNames ?? []) + [words[index]]
                default: request.localPath = words[index]
                }
            default:
                guard !word.hasPrefix("--"), request.repo == nil else {
                    return .usageError("Unexpected argument '\(word)' for repos \(subcommand)")
                }
                request.repo = word
            }
            index += 1
        }
        return finishRepositoryChange(request, subcommand: subcommand, json: json)
    }

    private static func finishRepositoryChange(_ request: CLIRequest, subcommand: String, json: Bool) -> Parsed {
        guard request.repo != nil else { return .usageError("repos \(subcommand) needs owner/repo") }
        if subcommand == "set", request.localPath == nil, request.preset == nil, request.previousNames == nil {
            return .usageError("repos set needs --local-path PATH, --preset NAME or --previous-name OWNER/REPO")
        }
        return .request(request, json: json)
    }

    private static func parseRepositoryAdd(_ words: [String], json: Bool) -> Parsed {
        var request = CLIRequest(command: .reposAdd)
        var index = 1
        while index < words.count {
            let word = words[index]
            switch word {
            case "--local-path":
                guard index + 1 < words.count else { return .usageError("--local-path needs a folder") }
                index += 1
                request.localPath = words[index]
            case "--watch":
                request.watch = true
            default:
                guard !word.hasPrefix("--"), request.repo == nil else {
                    return .usageError("Unexpected argument '\(word)' for repos add")
                }
                request.repo = word
            }
            index += 1
        }
        guard request.repo != nil else { return .usageError("repos add needs owner/repo") }
        return .request(request, json: json)
    }
}

extension CLIArguments {
    static let usage = """
    verdi — drive the Verdi app from a terminal or an agent

    Usage:
      verdi review <links…> [--again] [--preset NAME]
                                Queue pull requests for review. Links can be URLs or owner/repo#123,
                                in any text; use - or a pipe to read standard input.
      verdi prs [--repo OWNER/REPO] [--all-open]
                                Open pull requests that need you, per enabled repository.
      verdi repos [list]        Configured repositories.
      verdi repos add OWNER/REPO [--local-path PATH] [--watch]
                                Add a repository after GitHub confirms access.
      verdi repos remove OWNER/REPO --confirm
      verdi repos enable|disable|watch|unwatch OWNER/REPO
      verdi repos set OWNER/REPO [--local-path PATH] [--preset NAME|default] [--previous-name OLD/REPO|none]…
                                Change a configured repository. --previous-name adds an earlier name,
                                so review memory recorded under it still counts (repeat it; none clears).
      verdi status              Running and queued reviews.
      verdi wait <pr…> [--timeout SECONDS]
                                Wait until those reviews end. Exit 1 if one failed, 4 on timeout.
      verdi results <pr> [--all]
                                The latest review's findings, with ids; --all lists every review.
      verdi skip <pr> --finding ID… [--reason TEXT]
                                Skip findings of the latest review, as Skip does in the app: they are
                                left out of the post and recorded in review memory. Nothing goes to GitHub.
      verdi stop <pr…>          Stop a running review or remove a waiting one.
      verdi stop --queue        Stop every review of the batch queue.
      verdi open <pr>           Show the pull request's review in Verdi.
      verdi doctor              Check gh, the GitHub account, providers and repositories.
      verdi watcher [status|pause|resume|check]
                                The watcher's state, or pause, resume, or check now.

    Posting to GitHub (needs Settings → Review → "Allow the verdi command line tool to post";
    without --confirm each command only shows what it would send):
      verdi post <pr> [--finding ID…] [--verdict comment|approve|request-changes]
                 [--summary TEXT|-] [--plan -] [--post-anyway ID…] [--allow-new-commits] [--confirm]
                                Post findings of the latest review as one GitHub review: the named
                                ones, or those selected in the app. --plan - reads JSON
                                {"findings":[{"id":"…","body":"…"}],"verdict":"…","summary":"…"}.
      verdi approve <pr> [--comment TEXT] [--allow-new-commits] [--confirm]
      verdi comment <pr> --body TEXT|- [--confirm]
                                A plain pull request comment, not a finding.
      verdi version             Versions of this tool and the app.

    A pull request <pr> is a URL or owner/repo#123.

    Add --json to any command for machine-readable output.
    The app starts in the background when it is not running.
    Exit codes: 0 done, 1 the command failed, 2 usage error, 3 the app did not answer, 4 wait timed out.
    """
}

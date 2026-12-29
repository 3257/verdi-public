import Foundation

/// The arguments of `post`, `approve` and `comment`, apart from the other commands' parser
enum CLIWriteArguments {
    /// The JSON `verdi post --plan -` reads: an agent's own wording per finding
    struct PlanFinding: Decodable {
        var id: String
        var body: String?
    }

    struct Plan: Decodable {
        var findings: [PlanFinding]
        var verdict: CLIRequest.Verdict?
        var summary: String?
    }

    /// `skip <pr> --finding ID… [--reason TEXT]`
    static func parseSkip(_ words: [String], json: Bool, standardInput: () -> String) -> CLIArguments.Parsed {
        var request = CLIRequest(command: .skip)
        var names: [String] = []
        var index = 0
        while index < words.count {
            let word = words[index]
            if word == "--finding" || word == "--reason" {
                guard index + 1 < words.count else { return .usageError("\(word) needs a value") }
                index += 1
                let value = words[index] == "-" && word == "--reason" ? standardInput() : words[index]
                if word == "--finding" {
                    request.findingIds = (request.findingIds ?? []) + [value]
                } else {
                    request.reason = value.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            } else if word.hasPrefix("--") {
                return .usageError("Unknown option '\(word)' for skip")
            } else {
                names.append(word)
            }
            index += 1
        }
        guard names.count == 1 else { return .usageError("skip needs one pull request: a URL or owner/repo#123") }
        guard request.findingIds?.isEmpty == false else {
            return .usageError("skip needs --finding ID, as `verdi results` prints it")
        }
        if request.reason?.isEmpty == true { request.reason = nil }
        request.pullRequests = names
        return .request(request, json: json)
    }

    static func parse(_ command: String, _ words: [String], json: Bool,
                      standardInput: () -> String) -> CLIArguments.Parsed {
        command == "skip" ? parseSkip(words, json: json, standardInput: standardInput)
            : parsePosting(command, words, json: json, standardInput: standardInput)
    }

    private static func parsePosting(_ command: String, _ words: [String], json: Bool,
                                     standardInput: () -> String) -> CLIArguments.Parsed {
        let kinds: [String: CLIRequest.Command] = ["post": .post, "approve": .approve, "comment": .comment]
        guard let kind = kinds[command] else { return .usageError("Unknown command '\(command)'") }
        var request = CLIRequest(command: kind)
        var names: [String] = []
        var index = 0
        while index < words.count {
            let word = words[index]
            if ["--confirm", "--allow-new-commits"].contains(word) {
                guard kind != .comment || word == "--confirm" else {
                    return .usageError("Unknown option '\(word)' for \(command)")
                }
                if word == "--confirm" { request.confirm = true } else { request.allowNewCommits = true }
            } else if word.hasPrefix("--") {
                guard index + 1 < words.count else { return .usageError("\(word) needs a value") }
                index += 1
                if let problem = apply(word, value: words[index], to: &request, standardInput: standardInput) {
                    return .usageError(problem)
                }
            } else {
                names.append(word)
            }
            index += 1
        }
        guard names.count == 1 else {
            return .usageError("\(command) needs one pull request: a URL or owner/repo#123")
        }
        request.pullRequests = names
        if kind == .comment, (request.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .usageError("comment needs --body TEXT, or --body - to read standard input")
        }
        return .request(request, json: json)
    }

    /// Nil when the option applied, else the usage error
    private static func apply(_ option: String, value: String, to request: inout CLIRequest,
                              standardInput: () -> String) -> String? {
        let text = value == "-" ? standardInput() : value
        switch (option, request.command) {
        case ("--finding", .post):
            request.findingIds = (request.findingIds ?? []) + [value]
        case ("--post-anyway", .post):
            request.postAnyway = (request.postAnyway ?? []) + [value]
        case ("--verdict", .post):
            guard let verdict = CLIRequest.Verdict(rawValue: value) else {
                return "--verdict is comment, approve or request-changes"
            }
            request.verdict = verdict
        case ("--summary", .post), ("--comment", .approve), ("--body", .comment):
            request.body = text
        case ("--plan", .post):
            return applyPlan(text, to: &request)
        default:
            return "Unknown option '\(option)' for \(request.command.rawValue)"
        }
        return nil
    }

    private static func applyPlan(_ text: String, to request: inout CLIRequest) -> String? {
        guard let plan = try? JSONDecoder().decode(Plan.self, from: Data(text.utf8)) else {
            return #"--plan needs JSON: {"findings":[{"id":"…","body":"…"}],"verdict":"…","summary":"…"}"#
        }
        guard !plan.findings.isEmpty else { return "--plan names no findings" }
        request.findingIds = (request.findingIds ?? []) + plan.findings.filter { $0.body == nil }.map(\.id)
        var bodies = request.findingBodies ?? [:]
        for finding in plan.findings {
            if let body = finding.body { bodies[finding.id] = body }
        }
        request.findingBodies = bodies.isEmpty ? nil : bodies
        if let verdict = plan.verdict { request.verdict = verdict }
        if let summary = plan.summary { request.body = summary }
        return nil
    }
}

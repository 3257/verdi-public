import Foundation

/// What `verdi` prints. `--json` prints the response itself; the text form is for people.
enum CLIOutput {
    static func json(_ response: CLIResponse) -> String {
        let encoder = CLIProtocol.makeEncoder()
        encoder.outputFormatting.insert(.prettyPrinted)
        guard let data = try? encoder.encode(response) else { return "{\"succeeded\":false}" }
        return String(bytes: data, encoding: .utf8) ?? "{\"succeeded\":false}"
    }

    static func text(_ response: CLIResponse, now: Date = Date()) -> String {
        guard response.succeeded else { return "Error: \(response.error ?? "the app gave no reason")" }
        // Only the payload of the command that ran is set
        let texts: [String?] = [
            response.app.map(appText), response.review.map(reviewText), response.pullRequests.map(pullRequestText),
            response.repositories.map(repositoryText), response.status.map { statusText($0, now: now) },
            response.results.map(resultsText), response.reviewStates.map(reviewStatesText),
            response.doctor.map(doctorText), response.watcher.map { watcherText($0, now: now) },
            response.post.map(postText)
        ]
        return texts.compactMap { $0 }.first ?? response.message ?? "Done."
    }

    private static func resultsText(_ results: CLIResults) -> String {
        var lines: [String] = []
        for review in results.reviews {
            let date = review.reviewedAt.formatted(date: .abbreviated, time: .shortened)
            let commit = review.commitSha.map { " at \($0.prefix(7))" } ?? ""
            let verdict = review.postedVerdict.map { ", posted \($0)" } ?? ""
            lines.append("\(results.pullRequest)  \(review.title) — reviewed \(date)\(commit)\(verdict)")
        }
        if let warning = results.warning { lines.append("Warning: \(warning)") }
        guard !results.findings.isEmpty else { return (lines + ["No findings."]).joined(separator: "\n") }
        for finding in results.findings {
            let location = finding.file.map { file in finding.line.map { "\(file):\($0)" } ?? file } ?? "general"
            lines.append("")
            lines.append("[\(finding.id)] \(finding.severity) · \(finding.state.rawValue) · \(location)")
            lines.append("  \(finding.title)")
            lines += finding.body.split(separator: "\n", omittingEmptySubsequences: false).map { "    \($0)" }
        }
        return lines.joined(separator: "\n")
    }

    static func reviewStatesText(_ states: [CLIReviewState]) -> String {
        states.map { state in
            let label = state.state.rawValue.padding(toLength: 10, withPad: " ", startingAt: 0)
            return "\(label) \(state.pullRequest)\(state.detail.map { "  (\($0))" } ?? "")"
        }.joined(separator: "\n")
    }

    private static func doctorText(_ checks: [CLIDoctorCheck]) -> String {
        checks.map { check in
            let mark = switch check.state {
            case .passed: "ok  "
            case .warning: "warn"
            case .failed: "FAIL"
            }
            return "\(mark)  \(check.name): \(check.detail)"
        }.joined(separator: "\n")
    }

    private static func postText(_ post: CLIPostResult) -> String {
        var lines: [String] = []
        let what = post.verdict.map { "\(post.pullRequest) — \($0.rawValue)" } ?? "\(post.pullRequest) — comment"
        lines.append((post.dryRun ? "Would post to " : "Posted to ") + what)
        if let account = post.account { lines.append("As: \(account)") }
        if let commit = post.commit { lines.append("Against commit: \(commit.prefix(7))") }
        if let warning = post.warning { lines.append("Warning: \(warning)") }
        if let body = post.body, !body.isEmpty {
            lines.append("Body:")
            lines += body.split(separator: "\n", omittingEmptySubsequences: false).map { "    \($0)" }
        }
        for finding in post.findings {
            let place = switch finding.placement {
            case .inline: "on its line"
            case .body: "in the review body (line not in the diff)"
            case .unknown: "placement decided when posted"
            }
            let state = post.dryRun ? "" : (finding.posted ? "posted · " : "NOT posted · ")
            lines.append("")
            lines.append("[\(finding.id)] \(state)\(finding.location ?? "general") · \(place)")
            lines.append("  \(finding.title)")
            lines += finding.body.split(separator: "\n", omittingEmptySubsequences: false).map { "    \($0)" }
        }
        lines += post.errors.map { "Error: \($0)" }
        if let notice = post.notice, !notice.isEmpty { lines.append(""); lines.append(notice) }
        return lines.joined(separator: "\n")
    }

    private static func watcherText(_ watcher: CLIWatcher, now: Date) -> String {
        var state = watcher.isRunning ? (watcher.isPaused ? "paused" : "on") : "off"
        if watcher.isChecking { state += ", checking now" }
        var lines = ["Watcher: \(state)"]
        if let last = watcher.lastCheck {
            lines.append("Last check: \(last.formatted(date: .abbreviated, time: .shortened))")
        }
        if let next = watcher.nextCheck, next > now {
            lines.append("Next check: in \(max(1, Int(next.timeIntervalSince(now) / 60))) min")
        }
        lines.append(watcher.queued.isEmpty ? "Nothing queued." : "Queued: \(watcher.queued.joined(separator: ", "))")
        lines += watcher.problems.map { "Problem: \($0)" }
        return lines.joined(separator: "\n")
    }

    private static func appText(_ app: CLIAppInfo) -> String {
        "\(app.name) \(app.version)\(app.isFixture ? " (offline fixture app)" : ""), protocol \(app.protocolVersion)"
    }

    private static func reviewText(_ result: CLIReviewResult) -> String {
        var lines = result.items.map { item in
            var line = "\(item.outcome.label.padding(toLength: 12, withPad: " ", startingAt: 0)) \(item.pullRequest)"
            if let title = item.title { line += "  \(title)" }
            if let detail = item.detail { line += "  (\(detail))" }
            return line
        }
        if result.ignoredLinkCount > 0 {
            lines.append("Ignored \(result.ignoredLinkCount) link(s) on hosts other than github.com.")
        }
        let queued = result.items.filter { $0.outcome == .queued }.count
        let skipped = result.items.contains { $0.outcome == .skippedReviewed || $0.outcome == .skippedUpToDate }
        lines.append(queued == 0 ? "Nothing queued." : "\(queued) queued. Follow them with `verdi status`.")
        if skipped { lines.append("Add --again to review the skipped ones again.") }
        return lines.joined(separator: "\n")
    }

    private static func pullRequestText(_ repositories: [CLIRepositoryPullRequests]) -> String {
        guard !repositories.isEmpty else {
            return "No enabled repositories. Add one with `verdi repos add OWNER/REPO`."
        }
        return repositories.map { repository in
            if let error = repository.error { return "\(repository.repo): could not list pull requests (\(error))" }
            guard !repository.pullRequests.isEmpty else { return "\(repository.repo): nothing to review" }
            let rows = repository.pullRequests.map { item in
                let draft = item.isDraft ? " [draft]" : ""
                return "  #\(item.number)  \(item.title) — \(item.author)\(draft)  [\(item.review.label)]"
            }
            return ([repository.repo] + rows).joined(separator: "\n")
        }.joined(separator: "\n")
    }

    private static func repositoryText(_ repositories: [CLIRepository]) -> String {
        guard !repositories.isEmpty else { return "No repositories configured." }
        return repositories.map { repository in
            var parts = [repository.repo, repository.isEnabled ? "enabled" : "disabled"]
            if repository.isWatched { parts.append("watched") }
            if let path = repository.localPath { parts.append("clone: \(path)") }
            if let names = repository.previousNames { parts.append("previously: \(names.joined(separator: ", "))") }
            if let preset = repository.defaultPreset { parts.append("preset: \(preset)") }
            if let provider = repository.provider { parts.append("provider: \(provider)") }
            return parts.joined(separator: "  ")
        }.joined(separator: "\n")
    }

    private static func statusText(_ status: CLIStatus, now: Date) -> String {
        var lines: [String] = []
        // A queued review counts as running before it reports progress: it is still preparing
        let shown = Set(status.running.map(\.pullRequest))
        let starting = status.queue.filter { $0.state == .running && !shown.contains($0.pullRequest) }
        if status.running.isEmpty, starting.isEmpty {
            lines.append("No reviews running.")
        } else {
            lines.append("Running:")
            for review in status.running {
                let minutes = max(0, Int(now.timeIntervalSince(review.startedAt) / 60))
                let progress = "\(review.phase), \(minutes) min, \(review.toolCalls) tool calls"
                lines.append("  \(review.pullRequest)  \(review.title)  — \(progress)")
            }
            lines += starting.map { "  \($0.pullRequest)  \($0.title)  — starting" }
        }
        let queue = status.queue.filter { $0.state == .waiting }
        if !queue.isEmpty {
            lines.append("Waiting:")
            lines += queue.map { "  \($0.pullRequest)  \($0.title)" }
        }
        let finished = status.queue.filter { $0.state != .waiting && $0.state != .running }
        if !finished.isEmpty {
            lines.append("Finished in this batch:")
            lines += finished.map { review in
                let state = review.state.rawValue.padding(toLength: 10, withPad: " ", startingAt: 0)
                return "  \(state) \(review.pullRequest)\(review.detail.map { "  (\($0))" } ?? "")"
            }
        }
        return lines.joined(separator: "\n")
    }
}

extension CLIReviewItem.Outcome {
    var label: String {
        switch self {
        case .queued: "queued"
        case .running: "running"
        case .waiting: "in queue"
        case .skippedReviewed: "reviewed"
        case .skippedUpToDate: "up to date"
        case .unavailable: "unavailable"
        }
    }
}

extension CLIPullRequest.ReviewState {
    var label: String {
        switch self {
        case .none: "not reviewed"
        case .reviewed: "reviewed"
        case .newCommits: "new commits since review"
        case .running: "review running"
        case .waiting: "in review queue"
        }
    }
}

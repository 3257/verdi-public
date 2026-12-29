import Foundation

// MARK: - Report

/// One reason a PR is not ready for review yet
struct PRReadinessIssue: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case draft
        case failingChecks
        case cancelledChecks
        case pendingChecks
        case conflicts
        case changesRequested
        case unresolvedThreads
    }

    let kind: Kind
    /// Human-readable, e.g. "2 checks failing: build, lint"
    let detail: String
}

/// A check that is failing, cancelled or still running but that the repository does not require
/// to merge. It is information for the review and the person, never a reason to hold the PR.
struct NonBlockingCheck: Equatable, Sendable {
    enum Kind: String, Sendable {
        case failing
        case cancelled
        case pending
    }

    let name: String
    let kind: Kind
    /// GitHub's own word for the outcome: FAILURE, TIMED_OUT, CANCELLED, IN_PROGRESS, PENDING
    let state: String
    let url: String?
    /// Failing tests or steps read from the CI provider, one line each. Empty when none were read.
    var failures: [String] = []
}

/// Whether a PR is at 100%: checks green, no conflicts, no open review threads, no changes requested
struct PRReadinessReport: Equatable, Sendable {
    let issues: [PRReadinessIssue]
    /// Optional checks that fail while a required one exists. Not in `issues`, so `isReady`,
    /// `summary` and `signature` ignore them.
    var nonBlockingChecks: [NonBlockingCheck] = []

    var isReady: Bool { issues.isEmpty }

    /// One line for logs and the journal note
    var summary: String { issues.map(\.detail).joined(separator: " · ") }

    /// Stable key for "same problems as last time", so the watcher notifies once per change
    var signature: String { issues.map { "\($0.kind.rawValue):\($0.detail)" }.sorted().joined(separator: "|") }

    /// A note the person can send to the PR author. Never posted by the app.
    static func ownerMessage(prNumber: String, prTitle: String, author: String?, prURL: URL, issues: [String]) -> String {
        var lines: [String] = []
        let greeting = author.map { "Hi @\($0), " } ?? "Hi, "
        lines.append("\(greeting)a quick heads-up on #\(prNumber) \"\(prTitle)\": the review is on hold until the PR is ready.")
        lines.append("")
        lines.append(contentsOf: issues.map { "- \($0)" })
        lines.append("")
        lines.append("I'll pick it up once these are sorted. \(prURL.absoluteString)")
        return lines.joined(separator: "\n")
    }
}

// MARK: - Checker

/// Reads the PR's checks, mergeability, review decision and review threads through gh and turns
/// them into a `PRReadinessReport`. Evaluation is pure so it can be tested with fixtures.
enum PRReadinessChecker {
    /// What `gh pr view --json isDraft,mergeable,reviewDecision,statusCheckRollup` returns
    struct ViewPayload: Decodable, Equatable, Sendable {
        struct Check: Decodable, Equatable, Sendable {
            /// "CheckRun" or "StatusContext"
            var __typename: String?
            /// CheckRun name
            var name: String?
            /// StatusContext name
            var context: String?
            /// CheckRun: QUEUED, IN_PROGRESS, COMPLETED
            var status: String?
            /// CheckRun: SUCCESS, FAILURE, NEUTRAL, CANCELLED, TIMED_OUT, ACTION_REQUIRED, SKIPPED, STALE, STARTUP_FAILURE
            var conclusion: String?
            /// StatusContext: SUCCESS, FAILURE, ERROR, PENDING, EXPECTED
            var state: String?
            var workflowName: String?
            var startedAt: String?
            /// CheckRun details URL or StatusContext target URL, when GitHub provides one.
            var detailsUrl: String? = nil
            var targetUrl: String? = nil
            /// Whether the base branch requires this check. `gh pr view` never reports it; it comes
            /// from the GraphQL answer, and nil means unknown, which counts as required.
            var isRequired: Bool? = nil

            var displayName: String { name ?? context ?? "check" }

            var displayURL: String? { detailsUrl ?? targetUrl }
        }

        var isDraft = false
        /// MERGEABLE, CONFLICTING, UNKNOWN
        var mergeable: String?
        /// APPROVED, CHANGES_REQUESTED, REVIEW_REQUIRED or empty
        var reviewDecision: String?
        var statusCheckRollup: [Check]? = []
        /// Each reviewer's latest review, so a decision can be traced to who made it
        var latestReviews: [LatestReview]?
    }

    /// One reviewer's latest review from `gh pr view --json latestReviews`
    struct LatestReview: Codable, Equatable, Sendable {
        var author: ReviewAuthor?
        /// APPROVED, CHANGES_REQUESTED, COMMENTED, DISMISSED, PENDING
        var state: String?
    }

    struct ReviewAuthor: Codable, Equatable, Sendable {
        var login: String?
    }

    /// One review thread from the GraphQL query
    struct Thread: Equatable, Sendable {
        var isResolved: Bool
        var isOutdated: Bool
        /// Login of the first comment's author, e.g. "copilot-pull-request-reviewer"
        var author: String?

        var isFromCopilot: Bool { author?.localizedCaseInsensitiveContains("copilot") ?? false }
    }

    // MARK: Fetch

    /// nil when gh could not answer; callers treat that as "unknown" rather than "not ready".
    /// `ignoringThreadsBy` is the signed-in login: your own findings waiting on the author are not
    /// a reason to refuse the PR, they are the reason to look at it again.
    static func fetch(repoPath: String, prNumber: String, ignoringThreadsBy login: String? = nil) async -> PRReadinessReport? {
#if FIXTURE_RUNTIME
        // Fixture binary only (compiled out of production).
        if let fake = FixtureReviewEngine.fakeReadiness(repoPath: repoPath, prNumber: prNumber) {
            return fake
        }
#endif
        guard let viewText = await GitHubIdentityStore.runGH([
            "pr", "view", prNumber, "-R", repoPath,
            "--json", "isDraft,mergeable,reviewDecision,statusCheckRollup,latestReviews"
        ]), let view = try? parseView(Data(viewText.utf8)) else { return nil }

        // Threads and the required flags of the checks come from one GraphQL call. A failure here
        // only loses the thread check, and every check keeps counting.
        var threads: [Thread] = []
        var annotatedView = view
        if let text = await runGraphQL(threadsAndChecksQuery, repoPath: repoPath, prNumber: prNumber) {
            threads = (try? parseThreads(Data(text.utf8))) ?? []
            annotatedView.statusCheckRollup = annotating(view.statusCheckRollup ?? [], with: parseCheckRequirements(Data(text.utf8)))
        } else if let text = await runGraphQL(threadsQuery, repoPath: repoPath, prNumber: prNumber) {
            threads = (try? parseThreads(Data(text.utf8))) ?? []
        }
        return evaluate(view: annotatedView, threads: threads, ignoringThreadsBy: login)
    }

    /// `rollup` with each check's `isRequired` filled in from a GraphQL call of its own, for a
    /// review that does not run the readiness check. Unchanged when the call fails.
    static func annotatingRequired(_ rollup: [ViewPayload.Check], repoPath: String, prNumber: String) async -> [ViewPayload.Check] {
        guard !rollup.isEmpty,
              let text = await runGraphQL(checksQuery, repoPath: repoPath, prNumber: prNumber) else { return rollup }
        return annotating(rollup, with: parseCheckRequirements(Data(text.utf8)))
    }

    private static func runGraphQL(_ query: String, repoPath: String, prNumber: String) async -> String? {
        let parts = repoPath.split(separator: "/")
        guard parts.count == 2, let number = Int(prNumber) else { return nil }
        return await GitHubIdentityStore.runGH([
            "api", "graphql",
            "-f", "owner=\(parts[0])", "-f", "name=\(parts[1])", "-F", "number=\(number)",
            "-f", "query=\(query)"
        ])
    }

    private static let threadsSelection = """
    reviewThreads(first: 100) { nodes { isResolved isOutdated comments(first: 1) { nodes { author { login } } } } }
    """

    /// The checks of the head commit, with the flag the REST-shaped `gh pr view` answer lacks
    private static let checksSelection = """
    commits(last: 1) { nodes { commit { statusCheckRollup { contexts(first: 100) { nodes { __typename \
    ... on CheckRun { name conclusion status isRequired(pullRequestNumber: $number) detailsUrl startedAt \
    checkSuite { workflowRun { workflow { name } } } } \
    ... on StatusContext { context state isRequired(pullRequestNumber: $number) targetUrl } } } } } } }
    """

    private static func query(_ selections: String...) -> String {
        "query($owner: String!, $name: String!, $number: Int!) { repository(owner: $owner, name: $name) { pullRequest(number: $number) { "
            + selections.joined(separator: " ") + " } } }"
    }

    static let threadsQuery = query(threadsSelection)
    static let checksQuery = query(checksSelection)
    static let threadsAndChecksQuery = query(threadsSelection, checksSelection)

    // MARK: Parse

    static func parseView(_ data: Data) throws -> ViewPayload {
        try JSONDecoder().decode(ViewPayload.self, from: data)
    }

    static func parseThreads(_ data: Data) throws -> [Thread] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let nodes = (((root["data"] as? [String: Any])?["repository"] as? [String: Any])?["pullRequest"] as? [String: Any])
                  .flatMap({ ($0["reviewThreads"] as? [String: Any])?["nodes"] as? [[String: Any]] }) else { return [] }
        return nodes.map { node in
            let comments = ((node["comments"] as? [String: Any])?["nodes"] as? [[String: Any]]) ?? []
            let author = (comments.first?["author"] as? [String: Any])?["login"] as? String
            return Thread(isResolved: node["isResolved"] as? Bool ?? false, isOutdated: node["isOutdated"] as? Bool ?? false, author: author)
        }
    }

    /// One check of the head commit as the GraphQL answer reports it
    struct CheckRequirement: Equatable, Sendable {
        var typename: String
        /// CheckRun name or StatusContext context
        var name: String
        var workflowName: String?
        var startedAt: String?
        var isRequired: Bool
    }

    /// The head commit's checks with their `isRequired` flag; empty when the answer has none
    static func parseCheckRequirements(_ data: Data) -> [CheckRequirement] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pullRequest = ((root["data"] as? [String: Any])?["repository"] as? [String: Any])?["pullRequest"] as? [String: Any],
              let commit = ((pullRequest["commits"] as? [String: Any])?["nodes"] as? [[String: Any]])?.last?["commit"] as? [String: Any],
              let nodes = (((commit["statusCheckRollup"] as? [String: Any])?["contexts"]) as? [String: Any])?["nodes"] as? [[String: Any]]
        else { return [] }
        return nodes.compactMap { node in
            guard let typename = node["__typename"] as? String, let isRequired = node["isRequired"] as? Bool else { return nil }
            let workflow = (((node["checkSuite"] as? [String: Any])?["workflowRun"] as? [String: Any])?["workflow"] as? [String: Any])?["name"] as? String
            guard let name = typename == "CheckRun" ? node["name"] as? String : node["context"] as? String else { return nil }
            return CheckRequirement(typename: typename, name: name, workflowName: workflow,
                                    startedAt: node["startedAt"] as? String, isRequired: isRequired)
        }
    }

    /// Sets `isRequired` on each check the answer names. A check with no match, or with matches that
    /// disagree, stays unknown and so keeps counting.
    static func annotating(_ checks: [ViewPayload.Check], with requirements: [CheckRequirement]) -> [ViewPayload.Check] {
        guard !requirements.isEmpty else { return checks }
        return checks.map { check in
            guard let typename = check.__typename else { return check }
            var matches = requirements.filter {
                $0.typename == typename && $0.name == check.displayName
                    && (check.workflowName == nil || $0.workflowName == nil || $0.workflowName == check.workflowName)
            }
            if matches.count > 1, let startedAt = check.startedAt {
                let sameRun = matches.filter { $0.startedAt == startedAt }
                if !sameRun.isEmpty { matches = sameRun }
            }
            guard let first = matches.first, matches.allSatisfy({ $0.isRequired == first.isRequired }) else { return check }
            var annotated = check
            annotated.isRequired = first.isRequired
            return annotated
        }
    }

    // MARK: Evaluate

    private static let failingConclusions: Set<String> = ["FAILURE", "TIMED_OUT", "ACTION_REQUIRED", "STARTUP_FAILURE", "STALE"]
    private static let cancelledConclusions: Set<String> = ["CANCELLED"]
    private static let failingStates: Set<String> = ["FAILURE", "ERROR"]
    private static let pendingStates: Set<String> = ["PENDING", "EXPECTED"]

    static func evaluate(view: ViewPayload, threads: [Thread], ignoringThreadsBy login: String? = nil) -> PRReadinessReport {
        var issues: [PRReadinessIssue] = []
        if view.isDraft { issues.append(.init(kind: .draft, detail: "still a draft")) }

        let latest = latestChecks(view.statusCheckRollup ?? [])
        // With at least one required check, an optional one that is known not to be required cannot
        // hold the PR. Without a required check, or when the flag is unknown, every check counts.
        let hasRequired = latest.contains { $0.isRequired == true }
        let checks = latest.filter { !(hasRequired && $0.isRequired == false) }
        let failing = checks.filter(Self.isFailing)
        let pending = checks.filter(Self.isPending)
        let cancelled = checks.filter(Self.isCancelled)
        if !failing.isEmpty {
            issues.append(.init(kind: .failingChecks, detail: "\(failing.count) check\(failing.count == 1 ? "" : "s") failing: \(names(failing))"))
        }
        if !cancelled.isEmpty {
            issues.append(.init(kind: .cancelledChecks, detail: "\(cancelled.count) check\(cancelled.count == 1 ? "" : "s") cancelled: \(names(cancelled))"))
        }
        if !pending.isEmpty {
            issues.append(.init(kind: .pendingChecks, detail: "\(pending.count) check\(pending.count == 1 ? "" : "s") still running: \(names(pending))"))
        }
        if view.mergeable?.uppercased() == "CONFLICTING" {
            issues.append(.init(kind: .conflicts, detail: "merge conflicts with the base branch"))
        }
        // Your own request for changes is the reason to look again once the author answers it,
        // as your own unresolved threads are, so it alone does not hold the PR back
        if view.reviewDecision?.uppercased() == "CHANGES_REQUESTED",
           !changesRequestedOnly(by: login, reviews: view.latestReviews) {
            issues.append(.init(kind: .changesRequested, detail: "changes requested by a reviewer"))
        }
        let open = threads.filter { thread in
            guard !thread.isResolved, !thread.isOutdated else { return false }
            guard let login, let author = thread.author else { return true }
            return author.caseInsensitiveCompare(login) != .orderedSame
        }
        if !open.isEmpty {
            let copilot = open.filter(\.isFromCopilot).count
            var detail = "\(open.count) unresolved review thread\(open.count == 1 ? "" : "s")"
            if copilot > 0 { detail += " (\(copilot) from Copilot)" }
            issues.append(.init(kind: .unresolvedThreads, detail: detail))
        }
        return PRReadinessReport(issues: issues, nonBlockingChecks: nonBlockingChecks(in: latest))
    }

    /// Whether every reviewer whose latest review requests changes is `login`. Unknown reviews
    /// or login keep the decision as GitHub reports it.
    static func changesRequestedOnly(by login: String?, reviews: [LatestReview]?) -> Bool {
        guard let login, let reviews else { return false }
        let requesting = reviews.filter { $0.state?.uppercased() == "CHANGES_REQUESTED" }
        return !requesting.isEmpty && requesting.allSatisfy {
            $0.author?.login?.caseInsensitiveCompare(login) == .orderedSame
        }
    }

    private static func isFailing(_ check: ViewPayload.Check) -> Bool {
        if let conclusion = check.conclusion { return failingConclusions.contains(conclusion.uppercased()) }
        if let state = check.state { return failingStates.contains(state.uppercased()) }
        return false
    }

    private static func isPending(_ check: ViewPayload.Check) -> Bool {
        if let status = check.status, check.conclusion == nil { return status.uppercased() != "COMPLETED" }
        if let state = check.state { return pendingStates.contains(state.uppercased()) }
        return false
    }

    private static func isCancelled(_ check: ViewPayload.Check) -> Bool {
        check.conclusion.map { cancelledConclusions.contains($0.uppercased()) } ?? false
    }

    /// Failing, cancelled and pending checks the repository does not require, when at least one
    /// check on the head is required. Empty otherwise, so a repository without required checks
    /// keeps every check as a reason to hold. Expects the latest run of each check.
    static func nonBlockingChecks(in latest: [ViewPayload.Check]) -> [NonBlockingCheck] {
        guard latest.contains(where: { $0.isRequired == true }) else { return [] }
        return latest.compactMap { check in
            guard check.isRequired == false else { return nil }
            let kind: NonBlockingCheck.Kind
            if isFailing(check) { kind = .failing } else if isCancelled(check) { kind = .cancelled } else if isPending(check) { kind = .pending } else { return nil }
            let state = check.conclusion ?? check.state ?? check.status ?? ""
            return NonBlockingCheck(name: check.displayName, kind: kind, state: state.uppercased(), url: check.displayURL)
        }
    }

    /// The optional checks that failed, from a raw rollup (the latest run of each check is kept)
    static func failedNonBlockingChecks(in rollup: [ViewPayload.Check]) -> [NonBlockingCheck] {
        nonBlockingChecks(in: latestChecks(rollup)).filter { $0.kind == .failing }
    }

    /// GitHub includes superseded workflow runs in the rollup. Compare start times, not
    /// completion times: an older cancelled job may finish after its replacement starts.
    /// Keep ambiguous entries (external providers, missing timestamps, tied starts) intact.
    static func latestChecks(_ checks: [ViewPayload.Check]) -> [ViewPayload.Check] {
        struct Key: Hashable {
            let workflow: String
            let name: String
        }
        let formatter = ISO8601DateFormatter()
        func identity(_ check: ViewPayload.Check) -> (Key, Date)? {
            guard check.__typename == "CheckRun",
                  let workflow = check.workflowName, !workflow.isEmpty,
                  let name = check.name, !name.isEmpty,
                  let startedAt = check.startedAt,
                  let date = formatter.date(from: startedAt), date.timeIntervalSince1970 > 0 else { return nil }
            return (Key(workflow: workflow, name: name), date)
        }
        var newest: [Key: Date] = [:]
        for check in checks {
            guard let (key, date) = identity(check) else { continue }
            newest[key] = max(newest[key] ?? date, date)
        }
        return checks.filter { check in
            guard let (key, date) = identity(check) else { return true }
            return date == newest[key]
        }
    }

    /// First three names, then "+N"
    private static func names(_ checks: [ViewPayload.Check]) -> String {
        let all = checks.map { check in
            guard let url = check.displayURL, !url.isEmpty else { return check.displayName }
            return "\(check.displayName) (\(url))"
        }
        let shown = all.prefix(3).joined(separator: ", ")
        return all.count > 3 ? "\(shown) +\(all.count - 3)" : shown
    }
}

// MARK: - Settings

/// Whether a review you start by hand stops to say the PR is unfinished. The watcher has its own
/// switch (`PRWatchSettings.requireReady`); this one only affects reviews you click.
enum PRReadinessSettings {
    private static let warnKey = "review.warnNotReady"

    static var warnBeforeManualReview: Bool {
        get { UserDefaults.standard.object(forKey: warnKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: warnKey) }
    }
}

extension PRReadinessReport {
    /// The issues as lines, for a dialog
    var bulletList: String { issues.map { "• \($0.detail)" }.joined(separator: "\n") }

    /// Optional checks that failed, one line each, for the dialog; empty when there are none
    var nonBlockingFailureList: String {
        nonBlockingChecks.filter { $0.kind == .failing }.map { "• \($0.name) (not required)" }.joined(separator: "\n")
    }
}

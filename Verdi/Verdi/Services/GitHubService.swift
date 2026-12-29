import Foundation
import SessionReplayKit

struct GitHubRepositoryAccess: Decodable, Equatable, Sendable {
    let nameWithOwner: String
    let isPrivate: Bool
}

enum GitHubRepositoryVerificationError: Error, LocalizedError, Sendable, Equatable {
    case invalidRepositoryPath
    case cliUnavailable
    case inaccessible
    case insufficientPermissions
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidRepositoryPath:
            "Enter a GitHub repository as owner/name."
        case .cliUnavailable:
            "GitHub CLI is not available. Install gh and try again."
        case .inaccessible:
            "Check the repository name, visibility and your GitHub account access."
        case .insufficientPermissions:
            "Check your GitHub account access and gh scopes."
        case .invalidResponse:
            "GitHub returned an invalid repository response."
        }
    }

    static func from(stderr: String) -> Self {
        let normalized = stderr.lowercased()
        if ["required scopes", "insufficient scope", "resource not accessible by integration", "must have admin rights"].contains(where: { normalized.contains($0) }) {
            return .insufficientPermissions
        }
        return .inaccessible
    }
}

enum GitHubRepositoryVerificationCommand {
    static func arguments(repoPath: String) -> [String]? {
        let parts = repoPath.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty,
              !parts.contains(where: { $0.contains(where: \.isWhitespace) }) else { return nil }
        return ["repo", "view", repoPath, "--json", "nameWithOwner,isPrivate"]
    }
}

enum GitHubRepositoryCloneError: Error, LocalizedError, Sendable, Equatable {
    case invalidRepositoryPath, cliUnavailable, destinationExists, failed, invalidClone
    var errorDescription: String? {
        switch self {
        case .invalidRepositoryPath: "Enter a GitHub repository as owner/name."
        case .cliUnavailable: "GitHub CLI is not available. Install gh and try again."
        case .destinationExists: "The selected clone folder already exists. Choose another location."
        case .failed: "GitHub could not clone this repository. Check access and try again."
        case .invalidClone: "The clone completed but its GitHub origin could not be verified."
        }
    }
}

struct GitHubRepositoryCloneService: Sendable {
    private let processRunner: any ProcessRunning
    private let ghExecutable: @Sendable () -> URL?

    init(processRunner: any ProcessRunning = AsyncProcessRunner.shared,
         ghExecutable: @escaping @Sendable () -> URL? = { ExecutableFinder.find("gh") }) {
        self.processRunner = processRunner
        self.ghExecutable = ghExecutable
    }

    func clone(repoPath: String, to destination: URL) async throws -> URL {
        guard GitHubRepositoryVerificationCommand.arguments(repoPath: repoPath) != nil else {
            throw GitHubRepositoryCloneError.invalidRepositoryPath
        }
        guard FileManager.default.fileExists(atPath: destination.deletingLastPathComponent().path) else {
            throw GitHubRepositoryCloneError.failed
        }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw GitHubRepositoryCloneError.destinationExists
        }
        guard let executable = ghExecutable() else { throw GitHubRepositoryCloneError.cliUnavailable }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["repo", "clone", repoPath, destination.path]
        ExecutableFinder.configureGitHubEnvironment(for: process, repoPath: repoPath)
        do {
            let output = try await processRunner.run(process, input: nil, timeout: 900, onOutput: nil, onError: nil)
            guard output.status == 0 else { throw GitHubRepositoryCloneError.failed }
            guard LocalCloneLocator.validate(clonePath: destination.path, repoPath: repoPath).isValid else {
                throw GitHubRepositoryCloneError.invalidClone
            }
            return destination
        } catch {
            // The destination did not exist before this clone, so whatever is there now is its
            // partial output. Left behind, it makes the next attempt fail with destinationExists.
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }
}

enum GitHubRepositoryAccessParser {
    static func parse(_ data: Data) throws -> GitHubRepositoryAccess {
        guard let access = try? JSONDecoder().decode(GitHubRepositoryAccess.self, from: data),
              GitHubRepositoryVerificationCommand.arguments(repoPath: access.nameWithOwner) != nil else {
            throw GitHubRepositoryVerificationError.invalidResponse
        }
        return access
    }
}

final class GitHubService: Sendable {
    private let credentialStore: CredentialStoreProtocol
    private let repoPath: String
    private let processRunner: any ProcessRunning
    private let ghExecutable: @Sendable () -> URL?
    private let processConfigurator: @Sendable (Process, String?) -> Void

    init(
        credentialStore: CredentialStoreProtocol,
        repoPath: String,
        processRunner: any ProcessRunning = AsyncProcessRunner.shared,
        ghExecutable: @escaping @Sendable () -> URL? = { ExecutableFinder.find("gh") },
        processConfigurator: (@Sendable (Process, String?) -> Void)? = nil
    ) {
        self.credentialStore = credentialStore
        self.repoPath = repoPath
        self.processRunner = processRunner
        self.ghExecutable = ghExecutable
        self.processConfigurator = processConfigurator ?? { process, repoPath in
            ExecutableFinder.configureGitHubEnvironment(
                for: process,
                credentialStore: credentialStore,
                repoPath: repoPath
            )
        }
    }

    private func captureWithConfiguredRunner(_ process: Process) async throws -> (Data, Data, Int32) {
        let output = try await processRunner.run(process, input: nil, timeout: nil, onOutput: nil, onError: nil)
        return (output.stdout, output.stderr, output.status)
    }

    private static func capture(_ process: Process, input: Data? = nil) async throws -> (Data, Data, Int32) {
        let output = try await AsyncProcessRunner.shared.run(process, input: input)
        return (output.stdout, output.stderr, output.status)
    }

    private static func captureError(_ process: Process, input: Data? = nil) async throws -> (Data, Int32) {
        let output = try await AsyncProcessRunner.shared.run(process, input: input)
        return (output.stderr, output.status)
    }

    /// Performs a read-only visibility/access check using the selected GitHub auth mode. Raw gh
    /// stderr is deliberately discarded so setup never exposes credential or environment details.
    func verifyRepository(_ repoPath: String) async throws -> GitHubRepositoryAccess {
        guard let arguments = GitHubRepositoryVerificationCommand.arguments(repoPath: repoPath) else {
            throw GitHubRepositoryVerificationError.invalidRepositoryPath
        }
        guard let ghPath = ghExecutable() else {
            throw GitHubRepositoryVerificationError.cliUnavailable
        }

        let process = Process()
        process.executableURL = ghPath
        process.arguments = arguments
        processConfigurator(process, repoPath)

        let (output, errorOutput, status) = try await captureWithConfiguredRunner(process)
        guard status == 0 else {
            let stderr = String(data: errorOutput, encoding: .utf8) ?? ""
            throw GitHubRepositoryVerificationError.from(stderr: stderr)
        }
        return try GitHubRepositoryAccessParser.parse(output)
    }

    /// - Parameter limit: How many PRs to fetch. Defaults to the full listing bound; a caller
    ///   paging further in asks for a larger bound and de-duplicates the overlap.
    func listPRs(query: ParsedQuery, limit: Int = GitHubService.listLimit) async throws -> [WorkItem] {
        let startTime = Date()
        guard !repoPath.isEmpty else {
            throw GitHubError.missingRepo
        }

        await SessionRecorder.shared.recordNetworkStart(
            service: "GitHub",
            operation: "listPRs",
            params: ["repo": repoPath, "state": mapState(query.state)]
        )

        // No `--search`: GitHub's search API refuses some org repositories (internal visibility,
        // SSO-gated) and returns an empty list with exit code 0. Listing by state goes through the
        // repository API, which works wherever the repo itself is readable; dates filter client-side.
        let process = Process()
        process.executableURL = ghExecutable() ?? URL(fileURLWithPath: "/usr/local/bin/gh")
        process.arguments = [
            "pr", "list",
            "-R", repoPath,
            "--state", mapState(query.state),
            "--json", "number,title,author,createdAt,mergedAt,closedAt,url,state,body,headRefName,headRefOid,files,reviewRequests,assignees,isDraft",
            "--limit", "\(max(limit, 1))"
        ]

        // Find gh and configure environment
        processConfigurator(process, repoPath)


        // Run process on background thread, reading pipes before waiting to avoid deadlock
        let (outputData, errorData, status) = try await captureWithConfiguredRunner(process)

        guard status == 0 else {
            let errorMessage = String(data: errorData, encoding: .utf8) ?? "Unknown error"
            throw GitHubError.cliError(errorMessage)
        }

        let prs = try JSONDecoder().decode([GitHubPR].self, from: outputData)

        // Date filter replaces the former server-side `merged:>=` / `created:>=` search qualifier
        // "Needs me" and "Mine" on open PRs ignore the time window: an open PR that waits for you
        // matters however old it is. Other queries keep the date filter.
        let ignoreWindow = query.involvement != .any && query.state == .open
        let inRange = prs.filter { pr in
            ignoreWindow || Self.isWithinRange(
                createdAt: pr.createdAt,
                mergedAt: pr.mergedAt,
                closedAt: pr.closedAt,
                state: query.state,
                since: query.dateRange.start
            )
        }

        // Post-filter results to ensure they match query criteria; then mark open PRs that touch
        // the same files, so the list and the review prompt can flag merge-order risks
        let items = inRange.map { $0.toWorkItem(repoPath: repoPath) }
        // Who am I, so "needs me" / "mine" can be decided client-side (cached for a day)
        let identity = query.involvement == .any
            ? GitHubIdentityStore.current(repoPath: repoPath)
            : await GitHubIdentityStore.currentOrRefresh(repoPath: repoPath)
        let filtered = PROverlapComputer.annotate(filterResults(items, query: query, identity: identity))
        await PROverlapIndex.shared.record(filtered)

        await SessionRecorder.shared.recordNetworkResult(
            service: "GitHub",
            operation: "listPRs",
            success: true,
            summary: "\(items.count) PRs fetched, \(filtered.count) after filtering",
            duration: Date().timeIntervalSince(startTime)
        )

        return filtered
    }

    private func filterResults(_ items: [WorkItem], query: ParsedQuery, identity: GitHubIdentity? = nil) -> [WorkItem] {
        GitHubQueryResultFilter.filter(
            items,
            ticketPrefix: query.ticketPrefix,
            involvement: query.involvement,
            requestedTeamPaths: query.requestedTeamPaths,
            identity: identity,
            states: query.states
        )
    }

    /// How many PRs `gh pr list` fetches before the client-side date filter.
    /// gh returns newest-created first, so this bounds how far back a query can reach.
    static let listLimit = 500

    /// Decide whether a PR falls inside the requested window, mirroring the old search qualifiers:
    /// merged queries look at `mergedAt`, closed queries at `closedAt`, everything else at `createdAt`.
    /// - Returns: `true` when the relevant timestamp is on or after `since`; unparseable dates are kept.
    static func isWithinRange(
        createdAt: String,
        mergedAt: String?,
        closedAt: String?,
        state: ParsedQuery.QueryState,
        since: Date
    ) -> Bool {
        let reference: String
        switch state {
        case .merged: reference = mergedAt ?? createdAt
        case .closed: reference = closedAt ?? mergedAt ?? createdAt
        case .open, .all: reference = createdAt
        }
        guard let date = ISO8601DateFormatter().date(from: reference) else { return true }
        return date >= since
    }

    private func mapState(_ state: ParsedQuery.QueryState) -> String {
        switch state {
        case .open: return "open"
        case .closed: return "closed"
        case .merged: return "merged"
        case .all: return "all"
        }
    }

    func fetchDetail(for item: WorkItem) async throws -> WorkItemDetail {
        let startTime = Date()
        guard !repoPath.isEmpty else {
            throw GitHubError.missingRepo
        }

        // Extract PR number from item.id (e.g., "#123" -> "123")
        let prNumber = item.id.replacingOccurrences(of: "#", with: "")

        await SessionRecorder.shared.recordNetworkStart(
            service: "GitHub",
            operation: "fetchDetail",
            params: ["repo": repoPath, "prNumber": prNumber]
        )

        // Fetch PR details with comments and reviews
        let process = Process()
        if let ghPath = ghExecutable() {
            process.executableURL = ghPath
        }

        process.arguments = [
            "pr", "view", prNumber,
            "-R", repoPath,
            "--json", "number,title,author,createdAt,mergedAt,state,body,comments,reviews,commits,statusCheckRollup"
        ]

        processConfigurator(process, repoPath)


        let (outputData, errorData, status) = try await captureWithConfiguredRunner(process)

        guard status == 0 else {
            let errorMessage = String(data: errorData, encoding: .utf8) ?? "Unknown error"
            throw GitHubError.cliError(errorMessage)
        }

        let prDetail = try JSONDecoder().decode(GitHubPRDetail.self, from: outputData)

        // Build history from reviews and status changes
        var history: [HistoryEntry] = []

        // Add reviews as history entries
        for review in prDetail.reviews ?? [] {
            let dateFormatter = ISO8601DateFormatter()
            let date = dateFormatter.date(from: review.submittedAt ?? "") ?? Date()
            history.append(HistoryEntry(
                date: date,
                author: review.author?.login ?? "Unknown",
                field: "Review",
                fromValue: nil,
                toValue: review.state
            ))
        }

        // Add commits as history entries
        for commit in prDetail.commits ?? [] {
            let dateFormatter = ISO8601DateFormatter()
            let date = dateFormatter.date(from: commit.committedDate ?? "") ?? Date()
            history.append(HistoryEntry(
                date: date,
                author: commit.authors?.first?.login ?? "Unknown",
                field: "Commit",
                fromValue: nil,
                toValue: commit.messageHeadline
            ))
        }

        // Sort history by date descending
        history.sort { $0.date > $1.date }

        // Build comments from PR comments
        var comments: [Comment] = (prDetail.comments ?? []).map { comment in
            let dateFormatter = ISO8601DateFormatter()
            let date = dateFormatter.date(from: comment.createdAt ?? "") ?? Date()
            return Comment(
                id: comment.id ?? "",
                author: comment.author?.login ?? "Unknown",
                date: date,
                body: comment.body ?? ""
            )
        }

        // Also add review comments (reviews with non-empty body)
        let reviewComments: [Comment] = (prDetail.reviews ?? [])
            .filter { ($0.body ?? "").isEmpty == false }
            .map { review in
                let dateFormatter = ISO8601DateFormatter()
                let date = dateFormatter.date(from: review.submittedAt ?? "") ?? Date()
                return Comment(
                    id: review.id ?? UUID().uuidString,
                    author: review.author?.login ?? "Unknown",
                    date: date,
                    body: review.body ?? "",
                    reviewState: review.state
                )
            }

        comments.append(contentsOf: reviewComments)
        comments.sort { $0.date > $1.date }

        await SessionRecorder.shared.recordNetworkResult(
            service: "GitHub",
            operation: "fetchDetail",
            success: true,
            summary: "\(history.count) history entries, \(comments.count) comments",
            duration: Date().timeIntervalSince(startTime)
        )

        return WorkItemDetail(item: item.withDescription(prDetail.body), history: history, comments: comments)
    }

    // MARK: - PR Fate

    /// Fetch a PR's fate (open, merged or closed) as the account routed for this repository.
    /// Off the main actor, in the same continuation pattern as `DiffFetcher.fetchDiff`. Returns
    /// nil rather than throwing: a failed fetch just means the refresher tries again later.
    static func fetchPRFate(prNumber: String, repoPath: String) async -> PRFate? {
        guard let ghPath = ExecutableFinder.find("gh") else { return nil }

        let process = Process()
        process.executableURL = ghPath
        process.arguments = [
            "pr", "view", prNumber,
            "-R", repoPath,
            "--json", "state,mergedAt,closedAt"
        ]

        ExecutableFinder.configureGitHubEnvironment(for: process, repoPath: repoPath)


        let result: (Data, Data, Int32)
        do {
            result = try await Self.capture(process)
        } catch {
            return nil
        }

        let (outputData, _, status) = result
        guard status == 0 else { return nil }
        return parseFate(json: outputData, checkedAt: Date())
    }

    /// Parse `gh pr view --json state,mergedAt,closedAt`. Pure so it is testable without a
    /// process. gh reports `state` as `OPEN`, `MERGED` or `CLOSED`; anything else is unrecognised
    /// and yields nil rather than a guess.
    static func parseFate(json: Data, checkedAt: Date) -> PRFate? {
        struct GHFateResponse: Decodable {
            let state: String
            let mergedAt: String?
            let closedAt: String?
        }

        guard let response = try? JSONDecoder().decode(GHFateResponse.self, from: json) else { return nil }

        let state: PRFate.State
        switch response.state.uppercased() {
        case "OPEN": state = .open
        case "MERGED": state = .merged
        case "CLOSED": state = .closed
        default: return nil
        }

        let formatter = ISO8601DateFormatter()
        return PRFate(
            state: state,
            mergedAt: response.mergedAt.flatMap { formatter.date(from: $0) },
            closedAt: response.closedAt.flatMap { formatter.date(from: $0) },
            checkedAt: checkedAt
        )
    }

    // MARK: - Branch Fetching

    /// Represents a GitHub branch
    struct Branch: Identifiable, Hashable {
        let id: String
        let name: String
        let isDefault: Bool
        let lastCommitDate: Date?

        init(name: String, isDefault: Bool = false, lastCommitDate: Date? = nil) {
            self.id = name
            self.name = name
            self.isDefault = isDefault
            self.lastCommitDate = lastCommitDate
        }
    }

    /// Fetch branches for the given repo, sorted by most recent activity
    static func fetchBranches(repoPath: String) async throws -> [Branch] {
        let process = Process()
        if let ghPath = ExecutableFinder.find("gh") {
            process.executableURL = ghPath
        }

        // Fetch branches with their last commit info
        process.arguments = [
            "api",
            "repos/\(repoPath)/branches",
            "--jq", ".[].name"
        ]

        ExecutableFinder.configureGitHubEnvironment(for: process, repoPath: repoPath)


        let (outputData, errorData, status) = try await Self.capture(process)

        guard status == 0 else {
            let errorMessage = String(data: errorData, encoding: .utf8) ?? "Unknown error"
            throw GitHubError.cliError(errorMessage)
        }

        let output = String(data: outputData, encoding: .utf8) ?? ""
        let branchNames = output.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        // Mark main/master as default, put them first
        let branches = branchNames.map { name in
            Branch(name: name, isDefault: name == "main" || name == "master")
        }.sorted { lhs, rhs in
            // Default branches first
            if lhs.isDefault != rhs.isDefault {
                return lhs.isDefault && !rhs.isDefault
            }
            // Then alphabetically
            return lhs.name < rhs.name
        }

        return branches
    }

    // MARK: - Comment Posting

    /// Post a general comment on a PR
    /// - Parameters:
    ///   - prNumber: The PR number
    ///   - body: The comment body
    ///   - repoPath: The GitHub repo path (owner/name)
    static func postPRComment(prNumber: String, body: String, repoPath: String) async throws {
        let authenticationRepoPath = repoPath
        // Writes must target the name GitHub uses today; a moved repository redirects POSTs with 307
        let repoPath = await RepositoryNameResolver.shared.canonicalPath(for: repoPath)
        let process = Process()
        if let ghPath = ExecutableFinder.find("gh") {
            process.executableURL = ghPath
        }

        process.arguments = [
            "pr", "comment", prNumber,
            "-R", repoPath,
            "--body", LogRedactor.scrubForPosting(body)
        ]

        ExecutableFinder.configureGitHubEnvironment(for: process, repoPath: authenticationRepoPath)


        let (errorData, status) = try await Self.captureError(process)

        guard status == 0 else {
            let errorMessage = String(data: errorData, encoding: .utf8) ?? "Unknown error"
            throw GitHubError.cliError(ExecutableFinder.describeFailure(process, stderr: errorMessage))
        }
    }

    /// The `path`/`line`/`side` fields shared by a single posted inline comment and one entry in a
    /// review's `comments[]` array; a multi-line range (for suggestions spanning lines) adds
    /// `start_line`/`start_side`.
    private static func commentLocationFields(file: String, line: Int, endLine: Int?) -> [String: Any] {
        if let endLine, endLine > line {
            return ["path": file, "start_line": line, "start_side": "RIGHT", "line": endLine, "side": "RIGHT"]
        }
        return ["path": file, "line": line, "side": "RIGHT"]
    }

    /// Serializes a request body; `JSONSerialization` escapes every value, so a path or comment
    /// cannot break out of its string.
    private static func jsonString(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(bytes: data, encoding: .utf8) ?? ""
    }

    /// Request body for a review comment; a multi-line range (for suggestions spanning lines) uses start_line/line
    static func inlineCommentBody(
        body: String, commitSha: String, file: String, line: Int, endLine: Int?
    ) throws -> String {
        var fields = commentLocationFields(file: file, line: line, endLine: endLine)
        fields["body"] = LogRedactor.scrubForPosting(body)
        fields["commit_id"] = commitSha
        return try jsonString(fields)
    }

    /// Post an inline review comment on a specific file and line in a PR
    /// - Parameters:
    ///   - prNumber: The PR number
    ///   - body: The comment body
    ///   - file: The file path relative to repo root
    ///   - line: The line number
    ///   - repoPath: The GitHub repo path (owner/name)
    ///   - commitSha: The commit `line` refers to; nil uses the PR's head
    @discardableResult
    static func postInlineComment(prNumber: String, body: String, file: String, line: Int, endLine: Int? = nil,
                                  repoPath: String, commitSha: String? = nil) async throws -> Int? {
        let authenticationRepoPath = repoPath
        // Writes must target the name GitHub uses today; a moved repository redirects POSTs with 307
        let repoPath = await RepositoryNameResolver.shared.canonicalPath(for: repoPath)
        let commitSha = if let commitSha {
            commitSha
        } else {
            try await fetchPRHeadCommit(prNumber: prNumber, repoPath: authenticationRepoPath)
        }

        let process = Process()
        if let ghPath = ExecutableFinder.find("gh") {
            process.executableURL = ghPath
        }

        // Use the GitHub API to post a review comment
        // POST /repos/{owner}/{repo}/pulls/{pull_number}/comments
        let endpoint = "repos/\(repoPath)/pulls/\(prNumber)/comments"
        let jsonBody = try inlineCommentBody(body: body, commitSha: commitSha, file: file, line: line, endLine: endLine)

        process.arguments = [
            "api", endpoint,
            "--method", "POST",
            "--input", "-"
        ]

        ExecutableFinder.configureGitHubEnvironment(for: process, repoPath: authenticationRepoPath)


        let (outputData, errorData, status) = try await Self.capture(process, input: Data(jsonBody.utf8))

        guard status == 0 else {
            let errorMessage = String(data: errorData, encoding: .utf8) ?? "Unknown error"
            throw GitHubError.cliError(ExecutableFinder.describeFailure(process, stderr: errorMessage))
        }
        return createdId(from: outputData)
    }

    // MARK: - Review Posting (one review, many inline comments)

    /// Verdict a posted review carries, matching the `event` field `pulls/{n}/reviews` accepts.
    enum ReviewVerdict: String, CaseIterable, Sendable {
        case comment = "COMMENT"
        case approve = "APPROVE"
        case requestChanges = "REQUEST_CHANGES"
    }

    /// One finding placed on its own line inside a review's `comments[]` array; the same shape
    /// `postInlineComment` would have posted on its own.
    struct ReviewInlineComment: Equatable, Sendable {
        let body: String
        let file: String
        let line: Int
        let endLine: Int?

        init(body: String, file: String, line: Int, endLine: Int? = nil) {
            self.body = body
            self.file = file
            self.line = line
            self.endLine = endLine
        }
    }

    /// One entry in a review's `comments[]` array; the same location shape `inlineCommentBody` emits.
    private static func reviewCommentFields(_ comment: ReviewInlineComment) -> [String: Any] {
        var fields = commentLocationFields(file: comment.file, line: comment.line, endLine: comment.endLine)
        fields["body"] = LogRedactor.scrubForPosting(comment.body)
        return fields
    }

    /// Payload for `POST pulls/{n}/reviews`, pure so it can be checked against a fixture without
    /// gh. `comments` keeps every finding inline exactly where `postInlineComment` would have put
    /// it, just grouped under one request; `body` carries whatever could not be anchored to a line.
    /// Token-shaped strings are masked so a review that echoes an agent env var is not posted.
    static func reviewBody(
        commitSha: String, body: String, event: ReviewVerdict, comments: [ReviewInlineComment]
    ) throws -> String {
        try jsonString([
            "commit_id": commitSha,
            "body": LogRedactor.scrubForPosting(body),
            "event": event.rawValue,
            "comments": comments.map(reviewCommentFields)
        ])
    }

    /// Post one review carrying every selected finding, inline on its own path and line, in a
    /// single `POST pulls/{n}/reviews` call.
    /// - Parameters:
    ///   - prNumber: The PR number
    ///   - repoPath: The GitHub repo path (owner/name)
    ///   - commitSha: The commit the comments are anchored against
    ///   - body: Review-level text; unanchored findings and the optional summary live here
    ///   - event: COMMENT, APPROVE or REQUEST_CHANGES
    ///   - comments: Findings that landed on a line in the current diff
    @discardableResult
    static func postReview(
        prNumber: String,
        repoPath: String,
        commitSha: String,
        body: String,
        event: ReviewVerdict,
        comments: [ReviewInlineComment]
    ) async throws -> Int? {
        let authenticationRepoPath = repoPath
        // Writes must target the name GitHub uses today; a moved repository redirects POSTs with 307
        let repoPath = await RepositoryNameResolver.shared.canonicalPath(for: repoPath)
        let process = Process()
        if let ghPath = ExecutableFinder.find("gh") {
            process.executableURL = ghPath
        }

        let endpoint = "repos/\(repoPath)/pulls/\(prNumber)/reviews"
        let jsonBody = try reviewBody(commitSha: commitSha, body: body, event: event, comments: comments)

        process.arguments = [
            "api", endpoint,
            "--method", "POST",
            "--input", "-"
        ]

        ExecutableFinder.configureGitHubEnvironment(for: process, repoPath: authenticationRepoPath)


        let (outputData, errorData, status) = try await Self.capture(process, input: Data(jsonBody.utf8))

        guard status == 0 else {
            let errorMessage = String(data: errorData, encoding: .utf8) ?? "Unknown error"
            throw GitHubError.cliError(ExecutableFinder.describeFailure(process, stderr: errorMessage))
        }
        return createdId(from: outputData)
    }

    /// The id GitHub gave a created review or comment, read from the `gh api` response
    static func createdId(from data: Data) -> Int? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["id"] as? Int
    }

    /// An inline comment as GitHub stored it, read back to learn which finding it holds
    struct PostedReviewComment: Equatable, Sendable {
        let id: Int
        let path: String?
        let body: String
    }

    /// The inline comments of one posted review. One JSON object per line, so a body with
    /// newlines cannot split a record.
    static func fetchReviewComments(
        prNumber: String, repoPath: String, reviewId: Int
    ) async throws -> [PostedReviewComment] {
        let process = Process()
        if let ghPath = ExecutableFinder.find("gh") {
            process.executableURL = ghPath
        }
        process.arguments = [
            "api", "repos/\(repoPath)/pulls/\(prNumber)/reviews/\(reviewId)/comments?per_page=100",
            "--paginate", "--jq", ".[] | {id, path, body} | @json"
        ]
        ExecutableFinder.configureGitHubEnvironment(for: process, repoPath: repoPath)
        let (outputData, errorData, status) = try await Self.capture(process)
        guard status == 0 else {
            let errorMessage = String(data: errorData, encoding: .utf8) ?? "Unknown error"
            throw GitHubError.cliError(ExecutableFinder.describeFailure(process, stderr: errorMessage))
        }
        return parsePostedReviewComments(outputData)
    }

    static func parsePostedReviewComments(_ data: Data) -> [PostedReviewComment] {
        (String(bytes: data, encoding: .utf8) ?? "").split(separator: "\n").compactMap { line in
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let id = object["id"] as? Int, let body = object["body"] as? String else { return nil }
            return PostedReviewComment(id: id, path: object["path"] as? String, body: body)
        }
    }

    /// GitHub refuses self-approval with a 422; hide the option rather than let that surface as a
    /// mystery failure. `posterLogin` is the identity the routed account posts as; unknown (nil)
    /// leaves the choice to GitHub rather than guessing.
    static func canApprove(author: String, posterLogin: String?) -> Bool {
        guard let posterLogin else { return true }
        return posterLogin.lowercased() != author.lowercased()
    }

    /// Findings whose file and line (and suggestion end line, when it spans a range) sit on an
    /// added or context line on the right side of the parsed diff can be posted inline; the rest
    /// would make GitHub refuse the whole review with a 422, so they move into the review body
    /// instead. Pure and order-preserving so the two groups can be shown and tested predictably.
    static func partitionForReview(
        findings: [PRRecommendation],
        diff: PRDiff
    ) -> (inline: [PRRecommendation], unanchored: [PRRecommendation]) {
        var inline: [PRRecommendation] = []
        var unanchored: [PRRecommendation] = []
        for finding in findings {
            if isOnDiff(finding, diff: diff) {
                inline.append(finding)
            } else {
                unanchored.append(finding)
            }
        }
        return (inline, unanchored)
    }

    /// The file must appear in the diff and the finding must be placeable on it; see
    /// `PRRecommendation.isPlaceable(in:)`, which the diff view uses for its markers too.
    private static func isOnDiff(_ finding: PRRecommendation, diff: PRDiff) -> Bool {
        guard let file = finding.file,
              let fileDiff = diff.files.first(where: { $0.displayPath == file }) else { return false }
        return finding.isPlaceable(in: fileDiff)
    }

    /// Fetch the current base and head commits together so a PR comparison uses one snapshot.
    static func fetchPRCommitRange(prNumber: String, repoPath: String) async throws -> (baseSha: String, headSha: String) {
        let process = Process()
        if let ghPath = ExecutableFinder.find("gh") {
            process.executableURL = ghPath
        }

        process.arguments = [
            "pr", "view", prNumber,
            "-R", repoPath,
            "--json", "baseRefOid,headRefOid",
            "-q", "[.baseRefOid, .headRefOid] | @tsv"
        ]

        ExecutableFinder.configureGitHubEnvironment(for: process, repoPath: repoPath)


        let (outputData, errorData, status) = try await Self.capture(process)

        guard status == 0 else {
            let errorMessage = String(data: errorData, encoding: .utf8) ?? "Unknown error"
            throw GitHubError.cliError(errorMessage)
        }

        let fields = String(data: outputData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\t")
        guard let fields, fields.count == 2, !fields[0].isEmpty, !fields[1].isEmpty else {
            throw GitHubError.cliError("Could not fetch PR base and head commits")
        }

        return (String(fields[0]), String(fields[1]))
    }

    /// Fetch the HEAD commit SHA for a PR
    static func fetchPRHeadCommit(prNumber: String, repoPath: String) async throws -> String {
        try await fetchPRCommitRange(prNumber: prNumber, repoPath: repoPath).headSha
    }

    /// Every submitted review's author, state and commit, oldest first. The REST list, not
    /// `gh pr view --json latestReviews`: that one leaves the commit empty and keeps only each
    /// person's newest review, so a comment after an approval hid the approval.
    static func fetchPRReviewStates(prNumber: String,
                                    repoPath: String) async throws -> [ReviewApproval.ReviewState] {
        guard let ghPath = ExecutableFinder.find("gh") else {
            throw GitHubError.cliError("The GitHub CLI (gh) was not found")
        }
        let process = Process()
        process.executableURL = ghPath
        process.arguments = ["api", "--paginate", "repos/\(repoPath)/pulls/\(prNumber)/reviews",
                             "--jq", ".[] | [.user.login, .state, .commit_id] | @tsv"]
        ExecutableFinder.configureGitHubEnvironment(for: process, repoPath: repoPath)
        let (outputData, errorData, status) = try await Self.capture(process)
        guard status == 0 else {
            let message = (String(bytes: errorData, encoding: .utf8) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitHubError.cliError(message.isEmpty ? "Could not read the reviews of \(repoPath)#\(prNumber)"
                                                       : message)
        }
        return ReviewApproval.parseReviewStates(outputData)
    }

    /// The title and author a review needs, for a PR known only by its link
    static func fetchPRSummary(prNumber: String,
                               repoPath: String) async throws -> PRSummary {
#if FIXTURE_RUNTIME
        // Fixture binary only (compiled out of production): the seed answers, never `gh`.
        if FixtureContext.shared?.isActive == true {
            guard let fake = FixtureReviewEngine.fakePRSummary(repoPath: repoPath, prNumber: prNumber) else {
                throw GitHubError.cliError("Could not read \(repoPath)#\(prNumber)")
            }
            return fake
        }
#endif
        guard let ghPath = ExecutableFinder.find("gh") else {
            throw GitHubError.cliError("The GitHub CLI (gh) was not found")
        }
        let process = Process()
        process.executableURL = ghPath
        process.arguments = ["pr", "view", prNumber, "-R", repoPath, "--json", "title,author,headRefOid"]
        ExecutableFinder.configureGitHubEnvironment(for: process, repoPath: repoPath)

        let (outputData, errorData, status) = try await Self.capture(process)
        guard status == 0 else {
            let stderr = String(bytes: errorData, encoding: .utf8) ?? ""
            let message = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitHubError.cliError(message.isEmpty ? "Could not read \(repoPath)#\(prNumber)" : message)
        }
        guard let summary = parsePRSummary(outputData) else {
            throw GitHubError.cliError("Could not read \(repoPath)#\(prNumber)")
        }
        return summary
    }

    /// A PR's title, author and, when GitHub returned it, head commit
    struct PRSummary: Sendable {
        let title: String
        let author: String
        var headSha: String?
    }

    /// Parse `gh pr view --json title,author,headRefOid`
    static func parsePRSummary(_ data: Data) -> PRSummary? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let title = object["title"] as? String,
              let login = (object["author"] as? [String: Any])?["login"] as? String else { return nil }
        return PRSummary(title: title, author: login, headSha: object["headRefOid"] as? String)
    }

    /// GitHub refuses an inline comment whose line is not part of the current diff, or whose
    /// commit has moved on, with a 422. The finding is still worth posting, just not on that line.
    static func isLineRejected(_ error: Error) -> Bool {
        isValidationFailure(error)
    }

    /// GitHub validated the request and refused it (HTTP 422), so it created nothing.
    static func isValidationFailure(_ error: Error) -> Bool {
        error.localizedDescription.contains("HTTP 422")
    }

    enum GitHubError: LocalizedError {
        case cliError(String)
        case ghNotFound
        case missingRepo

        var errorDescription: String? {
            switch self {
            case .cliError(let message):
                return "GitHub CLI error: \(message)"
            case .ghNotFound:
                return "GitHub CLI (gh) not found. Install with: brew install gh"
            case .missingRepo:
                return "GitHub repository not configured. Set it in Settings (e.g., owner/repo)"
            }
        }
    }
}

// MARK: - Review conversation snapshot

/// Fetches the discussion that exists before a review starts. Unlike `gh pr view --json comments`,
/// this preserves inline thread boundaries and their resolved/outdated state.
enum ReviewConversationService {
    static let query = """
    query($owner: String!, $name: String!, $number: Int!) { repository(owner: $owner, name: $name) { pullRequest(number: $number) { \
    comments(first: 30) { pageInfo { hasNextPage } nodes { id author { login __typename } body createdAt url } } \
    reviews(first: 30) { pageInfo { hasNextPage } nodes { id author { login __typename } body submittedAt url state } } \
    reviewThreads(first: 30) { pageInfo { hasNextPage } nodes { id isResolved isOutdated path line originalLine comments(first: 20) { pageInfo { hasNextPage } nodes { id databaseId author { login __typename } body createdAt url replyTo { id } } } } } \
    commits(first: 30) { pageInfo { hasNextPage } nodes { commit { oid messageHeadline committedDate url author { user { login } name } } } } \
    reviewThreads(first: 30) { pageInfo { hasNextPage } nodes { id isResolved isOutdated path line originalLine comments(first: 20) { pageInfo { hasNextPage } nodes { id author { login __typename } body createdAt url replyTo { id } } } } } \
    } } }
    """

    static func fetch(repoPath: String, prNumber: String) async -> ReviewConversationSnapshot? {
#if FIXTURE_RUNTIME
        // Fixture binary only (compiled out of production): no live snapshot.
        if FixtureContext.shared?.isActive == true { return nil }
#endif
        let parts = repoPath.split(separator: "/")
        guard parts.count == 2, let number = Int(prNumber),
              let text = await GitHubIdentityStore.runGH([
                  "api", "graphql",
                  "-f", "owner=\(parts[0])", "-f", "name=\(parts[1])", "-F", "number=\(number)",
                  "-f", "query=\(query)"
              ], repoPath: repoPath) else { return nil }
        return try? parse(Data(text.utf8), capturedAt: Date())
    }

    enum ActionError: LocalizedError {
        case unsupportedThread
        case requestFailed

        var errorDescription: String? {
            switch self {
            case .unsupportedThread:
                "This thread is missing the root comment ID required by GitHub."
            case .requestFailed:
                "GitHub could not update this review thread. Check repository access and try again."
            }
        }
    }

    /// Reply to the thread root with REST's supported reply endpoint. GitHub does not allow
    /// replying to a reply, so callers always use the top-level comment's database ID.
    static func replyArguments(repoPath: String, prNumber: String, commentDatabaseID: Int, body: String) -> [String]? {
        let parts = repoPath.split(separator: "/")
        guard parts.count == 2, let number = Int(prNumber), number > 0,
              commentDatabaseID > 0, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return [
            "api", "repos/\(parts[0])/\(parts[1])/pulls/\(number)/comments/\(commentDatabaseID)/replies",
            "--method", "POST", "-f", "body=\(body)"
        ]
    }

    static func reply(repoPath: String, prNumber: String, commentDatabaseID: Int, body: String) async throws {
        guard let arguments = replyArguments(
            repoPath: repoPath, prNumber: prNumber, commentDatabaseID: commentDatabaseID, body: body
        ) else { throw ActionError.unsupportedThread }
        guard await GitHubIdentityStore.runGH(arguments, repoPath: repoPath) != nil else {
            throw ActionError.requestFailed
        }
    }

    static func resolutionArguments(threadID: String, isResolved: Bool) -> [String] {
        let mutation = isResolved ? "resolveReviewThread" : "unresolveReviewThread"
        let query = "mutation($threadId: ID!) { \(mutation)(input: {threadId: $threadId}) { thread { id isResolved } } }"
        return ["api", "graphql", "-F", "threadId=\(threadID)", "-f", "query=\(query)"]
    }

    static func setResolved(threadID: String, isResolved: Bool, repoPath: String) async throws {
        let mutation = isResolved ? "resolveReviewThread" : "unresolveReviewThread"
        let arguments = resolutionArguments(threadID: threadID, isResolved: isResolved)
        guard let text = await GitHubIdentityStore.runGH(arguments, repoPath: repoPath),
              let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataObject = root["data"] as? [String: Any],
              let result = dataObject[mutation] as? [String: Any],
              let thread = result["thread"] as? [String: Any],
              (thread["isResolved"] as? Bool) == isResolved else {
            throw ActionError.requestFailed
        }
    }

    static func parse(_ data: Data, capturedAt: Date) throws -> ReviewConversationSnapshot {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataObject = root["data"] as? [String: Any],
              let repository = dataObject["repository"] as? [String: Any],
              let pullRequest = repository["pullRequest"] as? [String: Any] else {
            throw ParseError.invalidPayload
        }

        var threads: [ReviewConversationThread] = []
        var commits: [ReviewHistoryCommit] = []
        var isTruncated = false

        if let connection = pullRequest["commits"] as? [String: Any] {
            isTruncated = isTruncated || hasNextPage(connection)
            for node in nodes(connection) {
                guard let commit = node["commit"] as? [String: Any],
                      let id = commit["oid"] as? String,
                      let message = commit["messageHeadline"] as? String,
                      let dateText = commit["committedDate"] as? String,
                      let committedAt = parseDate(dateText) else { continue }
                let authorData = commit["author"] as? [String: Any]
                let author = (authorData?["user"] as? [String: Any])?["login"] as? String
                    ?? authorData?["name"] as? String ?? "unknown"
                commits.append(ReviewHistoryCommit(
                    id: id, message: message, author: author, committedAt: committedAt,
                    url: (commit["url"] as? String).flatMap(URL.init(string:))
                ))
            }
        }

        if let connection = pullRequest["comments"] as? [String: Any] {
            isTruncated = isTruncated || hasNextPage(connection)
            for node in nodes(connection) {
                guard let comment = parseComment(node, dateKey: "createdAt") else { continue }
                threads.append(ReviewConversationThread(
                    id: "general:\(comment.id)", kind: .general, comments: [comment]
                ))
            }
        }

        if let connection = pullRequest["reviews"] as? [String: Any] {
            isTruncated = isTruncated || hasNextPage(connection)
            for node in nodes(connection) {
                guard let comment = parseComment(node, dateKey: "submittedAt"),
                      !comment.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                threads.append(ReviewConversationThread(
                    id: "review:\(comment.id)", kind: .reviewSummary,
                    reviewState: node["state"] as? String, comments: [comment]
                ))
            }
        }

        if let connection = pullRequest["reviewThreads"] as? [String: Any] {
            isTruncated = isTruncated || hasNextPage(connection)
            for node in nodes(connection) {
                guard let id = node["id"] as? String,
                      let commentsConnection = node["comments"] as? [String: Any] else { continue }
                isTruncated = isTruncated || hasNextPage(commentsConnection)
                let comments = nodes(commentsConnection).compactMap { parseComment($0, dateKey: "createdAt") }
                guard !comments.isEmpty else { continue }
                threads.append(ReviewConversationThread(
                    id: id,
                    kind: .inline,
                    filePath: node["path"] as? String,
                    line: integer(node["line"]) ?? integer(node["originalLine"]),
                    isResolved: node["isResolved"] as? Bool ?? false,
                    isOutdated: node["isOutdated"] as? Bool ?? false,
                    comments: comments
                ))
            }
        }

        threads.sort { lhs, rhs in
            (lhs.comments.first?.createdAt ?? .distantPast) > (rhs.comments.first?.createdAt ?? .distantPast)
        }
        let totalComments = threads.reduce(0) { $0 + $1.comments.count }
        var remaining = 300
        let boundedThreads = threads.compactMap { thread -> ReviewConversationThread? in
            guard remaining > 0 else { return nil }
            var bounded = thread
            bounded.comments = Array(thread.comments.prefix(remaining)).map { comment in
                var boundedComment = comment
                if boundedComment.body.count > 4_000 {
                    boundedComment.body = String(boundedComment.body.prefix(4_000)) + "\n… [comment truncated]"
                }
                return boundedComment
            }
            remaining -= bounded.comments.count
            return bounded.comments.isEmpty ? nil : bounded
        }
        if totalComments > 300 { isTruncated = true }
        return ReviewConversationSnapshot(capturedAt: capturedAt, threads: boundedThreads, commits: commits, isTruncated: isTruncated)
    }

    private enum ParseError: Error { case invalidPayload }

    private static func nodes(_ connection: [String: Any]) -> [[String: Any]] {
        connection["nodes"] as? [[String: Any]] ?? []
    }

    private static func hasNextPage(_ connection: [String: Any]) -> Bool {
        ((connection["pageInfo"] as? [String: Any])?["hasNextPage"] as? Bool) ?? false
    }

    private static func integer(_ value: Any?) -> Int? {
        (value as? NSNumber)?.intValue
    }

    private static func parseComment(_ node: [String: Any], dateKey: String) -> ReviewConversationComment? {
        guard let id = node["id"] as? String,
              let body = node["body"] as? String,
              let dateText = node[dateKey] as? String,
              let createdAt = parseDate(dateText) else { return nil }
        let authorObject = node["author"] as? [String: Any]
        let author = authorObject?["login"] as? String ?? "ghost"
        let type = authorObject?["__typename"] as? String
        let isBot = type == "Bot" || author.hasSuffix("[bot]") || author.localizedCaseInsensitiveContains("copilot")
        return ReviewConversationComment(
            id: id,
            databaseId: integer(node["databaseId"]),
            author: author,
            authorKind: isBot ? .bot : .person,
            body: body,
            createdAt: createdAt,
            url: (node["url"] as? String).flatMap(URL.init(string:)),
            inReplyToId: (node["replyTo"] as? [String: Any])?["id"] as? String
        )
    }

    private static func parseDate(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
}

// MARK: - Response Models

private struct GitHubPR: Decodable {
    let number: Int
    let title: String
    let author: GitHubAuthor
    let createdAt: String
    let mergedAt: String?
    let closedAt: String?
    let url: String
    let state: String
    let body: String?
    let headRefName: String?
    let headRefOid: String?
    let files: [GitHubPRFile]?
    let reviewRequests: [GitHubReviewRequest]?
    let assignees: [GitHubAuthor]?
    let isDraft: Bool?

    func toWorkItem(repoPath: String) -> WorkItem {
        let dateFormatter = ISO8601DateFormatter()
        // Use mergedAt if available (for merged PRs), otherwise createdAt
        let dateString = mergedAt ?? createdAt
        let date = dateFormatter.date(from: dateString) ?? Date()

        var item = WorkItem(
            id: "#\(number)",
            title: title,
            source: .github,
            author: author.login,
            createdAt: date,
            url: URL(string: url)!,
            status: state,
            description: body,
            repoPath: repoPath,
            branch: headRefName
        )
        item.changedFiles = files?.map(\.path) ?? []
        item.reviewRequests = reviewRequests?.compactMap { $0.login ?? $0.slug } ?? []
        item.assignees = assignees?.map(\.login) ?? []
        item.isDraft = isDraft ?? false
        item.headSha = headRefOid
        return item
    }
}

/// One entry of `gh pr list --json reviewRequests`: a user (login) or a team (slug "org/team")
struct GitHubReviewRequest: Decodable {
    let login: String?
    let slug: String?
    let name: String?
}

/// One entry of `gh pr list --json files`
struct GitHubPRFile: Decodable {
    let path: String
}

struct GitHubAuthor: Decodable {
    let login: String
}

// MARK: - Detail Response Models

struct GitHubPRDetail: Decodable {
    let number: Int
    let title: String
    let author: GitHubAuthor?
    let createdAt: String?
    let mergedAt: String?
    let state: String?
    let body: String?
    let comments: [GitHubComment]?
    let reviews: [GitHubReview]?
    let commits: [GitHubCommit]?
}

struct GitHubComment: Decodable {
    let id: String?
    let author: GitHubAuthor?
    let createdAt: String?
    let body: String?
}

struct GitHubReview: Decodable {
    let id: String?
    let author: GitHubAuthor?
    let state: String?
    let submittedAt: String?
    let body: String?
}

struct GitHubCommit: Decodable {
    let messageHeadline: String?
    let committedDate: String?
    let authors: [GitHubAuthor]?
}

// MARK: - Executable Finder Utility

/// Utility for finding executable paths in standard system locations
/// Used by Process-launching code to locate CLIs like `claude` and `gh`
enum ExecutableFinder {

    /// Standard search paths for common executables
    static let standardPaths = [
        "/usr/local/bin",
        "/opt/homebrew/bin",
        "/usr/bin",
        "/bin"
    ]

    /// Search paths for claude CLI (includes user-local installation)
    static var claudePaths: [String] {
        [
            "/usr/local/bin/claude",
            NSHomeDirectory() + "/.local/bin/claude",
            "/opt/homebrew/bin/claude"
        ]
    }

    /// Search paths for Codex CLI (npm installs commonly land in the user-local bin)
    static var codexPaths: [String] {
        let customDirectory = ProcessInfo.processInfo.environment["CODEX_INSTALL_DIR"]
            .map { ($0 as NSString).expandingTildeInPath }
            .flatMap { $0.hasPrefix("/") ? $0 : nil }
        return (customDirectory.map { [$0 + "/codex"] } ?? []) + [
            "/usr/local/bin/codex",
            NSHomeDirectory() + "/.local/bin/codex",
            "/opt/homebrew/bin/codex"
        ]
    }

    /// Search paths for gh CLI
    static let ghPaths = [
        "/usr/local/bin/gh",
        "/opt/homebrew/bin/gh",
        "/usr/bin/gh"
    ]

    /// Find the executable path for a command by searching common locations
    /// - Parameter name: The command name (e.g., "claude", "gh")
    /// - Returns: URL to the executable if found, nil otherwise
    static func find(_ name: String) -> URL? {
        let searchPaths: [String]
        switch name {
        case "claude":
            searchPaths = claudePaths
        case "codex":
            searchPaths = codexPaths
        case "gh":
            searchPaths = ghPaths
        default:
            searchPaths = standardPaths.map { "\($0)/\(name)" }
        }

        let environmentPaths = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":").filter { $0.hasPrefix("/") }.map { "\($0)/\(name)" }
        for path in searchPaths + environmentPaths + nvmBinDirectories().map({ $0.appendingPathComponent(name).path }) {
            if FileManager.default.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }

    /// GUI launches do not source nvm's shell initialization. Inspect installations directly,
    /// without executing shell profiles. Prefer the default version when it names an installation.
    static func nvmBinDirectories() -> [URL] {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["NVM_DIR"] ?? NSHomeDirectory() + "/.nvm")
        let versions = root.appendingPathComponent("versions/node")
        let directories = (try? FileManager.default.contentsOfDirectory(at: versions, includingPropertiesForKeys: nil)) ?? []
        let defaultAlias = (try? String(contentsOf: root.appendingPathComponent("alias/default"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let ordered = directories.filter { $0.lastPathComponent.hasPrefix("v") }.sorted { lhs, rhs in
            let leftDefault = lhs.lastPathComponent == defaultAlias || lhs.lastPathComponent == defaultAlias.map { "v" + $0 }
            let rightDefault = rhs.lastPathComponent == defaultAlias || rhs.lastPathComponent == defaultAlias.map { "v" + $0 }
            if leftDefault != rightDefault { return leftDefault }
            return lhs.lastPathComponent.compare(rhs.lastPathComponent, options: .numeric) == .orderedDescending
        }
        return ordered.map { $0.appendingPathComponent("bin") }.filter {
            FileManager.default.isExecutableFile(atPath: $0.appendingPathComponent("node").path)
        }
    }

    // MARK: - Captured subprocess output

    /// Captured stdout, stderr and exit status of a subprocess
    struct ProcessCapture: Sendable {
        let stdout: Data
        let stderr: Data
        let terminationStatus: Int32
    }

    /// Thread-safe byte accumulator for draining a pipe on a background queue
    private final class PipeBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = Data()
        func append(_ data: Data) { lock.withLock { storage.append(data) } }
        var snapshot: Data { lock.withLock { storage } }
    }

    /// Run a process whose stdout and stderr are already wired to `Pipe`s, draining the two
    /// pipes concurrently so a child that floods one while the other stays open cannot deadlock
    /// the reader. Reading stdout to EOF first is the bug: each OS pipe only buffers ~64 KB, so a
    /// child that fills stderr blocks writing it, never closes stdout, and the parent waits for a
    /// stdout EOF that never comes.
    static func runCapturingOutput(_ process: Process) throws -> ProcessCapture {
        // Foundation's waitUntilExit pumps the caller's run loop. On the main thread this
        // can re-enter SwiftUI layout while a button action or view update is still active.
        // Wait for Foundation's background termination callback without running UI events.
        let exited = DispatchSemaphore(value: 0)
        let previousHandler = process.terminationHandler
        process.terminationHandler = { completed in
            exited.signal()
            previousHandler?(completed)
        }
        defer { process.terminationHandler = previousHandler }
        guard let stdout = process.standardOutput as? Pipe, let stderr = process.standardError as? Pipe else {
            // No pipes wired; just run so a misuse fails visibly rather than hanging
            try process.run()
            exited.wait()
            return ProcessCapture(stdout: Data(), stderr: Data(), terminationStatus: process.terminationStatus)
        }

        try process.run()

        let outBuffer = PipeBuffer()
        let errBuffer = PipeBuffer()
        let group = DispatchGroup()
        let queue = DispatchQueue.global(qos: .userInitiated)

        group.enter()
        queue.async {
            outBuffer.append(stdout.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }
        group.enter()
        queue.async {
            errBuffer.append(stderr.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }

        group.wait()
        exited.wait()
        return ProcessCapture(stdout: outBuffer.snapshot, stderr: errBuffer.snapshot, terminationStatus: process.terminationStatus)
    }

    /// Build a PATH environment string that includes standard locations
    /// Used when launching subprocesses from GUI apps that don't inherit shell PATH
    /// - Parameter existing: The existing PATH value (if any)
    /// - Returns: A PATH string with standard locations prepended
    static func buildPath(existing: String? = nil) -> String {
        let additionalPaths = [
            "/usr/local/bin",
            "/opt/homebrew/bin",
            NSHomeDirectory() + "/.local/bin",
            "/usr/bin",
            "/bin"
        ]
        let existingPath = existing ?? "/usr/bin:/bin"
        return (additionalPaths + [existingPath] + nvmBinDirectories().map(\.path)).joined(separator: ":")
    }

    /// Configure a Process with the proper environment for subprocess execution
    /// - Parameter process: The Process to configure
    /// - Parameter forReviewAgent: the process is a built-in review agent, which reads untrusted
    ///   pull request text and so inherits only `ReviewAgentEnvironment`'s variables
    static func configureEnvironment(for process: Process, repoPath: String? = nil, providerType: PRReviewProviderType? = nil,
                                     forReviewAgent: Bool = false) {
        let provider = providerType ?? PRReviewProviderSettings.resolvedType(forRepoPath: repoPath)
        var env = ProcessInfo.processInfo.environment
        if forReviewAgent { env = ReviewAgentEnvironment.inherited(from: env, provider: provider) }
        env["PATH"] = buildPath(existing: env["PATH"])
        // An npm CLI's env-node shebang must use Node from its own nvm installation.
        if let executable = process.executableURL {
            let directory = executable.resolvingSymlinksInPath().deletingLastPathComponent()
            let originalDirectory = executable.deletingLastPathComponent()
            if FileManager.default.isExecutableFile(atPath: originalDirectory.appendingPathComponent("node").path) {
                env["PATH"] = originalDirectory.path + ":" + (env["PATH"] ?? "")
            } else if FileManager.default.isExecutableFile(atPath: directory.appendingPathComponent("node").path) {
                env["PATH"] = directory.path + ":" + (env["PATH"] ?? "")
            }
        }
        // GitHub credentials are managed in Settings or by gh's own auth session, never inherited
        // from the shell that launched the app.
        env.removeValue(forKey: "GH_TOKEN")
        env.removeValue(forKey: "GITHUB_TOKEN")
        // Ensure HOME is set for subprocesses to find config files (e.g., ~/.claude/settings.json)
        if env["HOME"] == nil {
            env["HOME"] = NSHomeDirectory()
        }

        // Provider-specific credentials/configuration follow the repository override, then the
        // app default. Never inherit a different provider's account from the launching shell.
        switch provider {
        case .claudeCode:
            ClaudeConfigSettings.apply(forRepoPath: repoPath, to: &env)
            loadClaudeCredentials(forRepoPath: repoPath, into: &env)
        case .codex:
            CodexConfigSettings.apply(forRepoPath: repoPath, to: &env)
        case .custom:
            break
        }

        // A custom review command may run gh itself, so it gets the identity the app uses for
        // this repository instead of gh's active account. Built-in review agents run no gh, and
        // the provider runner removes this token before it starts them
        // (`CLIReviewProvider.receivesGitHubToken`).
        if let profileID = RepositoryOverrideIndex.githubTokenProfileID(forRepoPath: repoPath),
           let token = CredentialStoreProvider.shared.githubToken(for: profileID, instance: .default) {
            env["GH_TOKEN"] = token
        } else if let account = GitHubAccountRouter.account(forRepoPath: repoPath),
           let token = GitHubCLIAccounts.token(forAccount: account) {
            env["GH_TOKEN"] = token
        }
        process.environment = env

        // Every external command goes through here, so this is where the Debug pane's log is fed
        let customExecutable = PRReviewProviderSettings.customExecutableName(forRepoPath: repoPath)
        let redactArguments = customExecutable == process.executableURL?.lastPathComponent
        CommandLog.track(process, redactAllArguments: redactArguments)
    }

    /// Error text that carries the command and a hint, so the failure can be reproduced in Terminal
    static func describeFailure(_ process: Process, stderr: String) -> String {
        let message = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let command = CommandLog.shellLine(
            executable: process.executableURL?.lastPathComponent ?? "gh",
            arguments: CommandLog.redact(executable: process.executableURL?.lastPathComponent ?? "gh", arguments: process.arguments ?? [])
        )
        var text = message.isEmpty ? "exit status \(process.terminationStatus)" : message
        text += "\nCommand: \(command)"
        if let hint = CommandLog.hint(stderr: message) { text += "\nLikely cause: \(hint)" }
        let scrubbed = LogRedactor.scrub(text)
        Task { await SessionRecorder.shared.recordError(category: "cli", message: scrubbed) }
        return text
    }

    /// Configure a Process that runs the `gh` CLI, honouring the selected `GitHubAuthMode`.
    ///
    /// - `.ghCLI`: strips `GH_TOKEN` / `GITHUB_TOKEN` so gh uses its own `gh auth login` session
    /// - `.ghCLIWithToken` and `.restAPI`: passes the stored Personal Access Token as `GH_TOKEN`
    ///   (gh gives that variable precedence over its stored session)
    /// - Parameters:
    ///   - process: The Process to configure
    ///   - instance: GitHub instance whose token should be used (defaults to github.com)
    ///   - credentialStore: Where to read the token from (defaults to the shared store)
    /// Which identity a `gh` call runs as, decided without touching a process or a subprocess so
    /// the precedence can be tested.
    struct GitHubTokenEnvironment: Equatable, Sendable {
        /// Value for `GH_TOKEN`; nil means the variable must not be set
        var ghToken: String?
        /// Whether an inherited `GITHUB_TOKEN` is cleared as well
        var clearsGitHubToken: Bool
    }

    /// A repository that names a gh account outranks the connection mode, because naming an
    /// account is a deliberate choice about which identity can see that repository. Otherwise the
    /// mode decides: the default lets gh's own session answer, the token modes inject the
    /// instance's token.
    static func tokenEnvironment(
        accountToken: String?,
        mode: GitHubAuthMode,
        instanceToken: String?
    ) -> GitHubTokenEnvironment {
        if let accountToken {
            return GitHubTokenEnvironment(ghToken: accountToken, clearsGitHubToken: true)
        }
        switch mode {
        case .ghCLI:
            // Let the gh session win even if the shell exported a token
            return GitHubTokenEnvironment(ghToken: nil, clearsGitHubToken: true)
        case .ghCLIWithToken, .restAPI:
            return GitHubTokenEnvironment(ghToken: instanceToken, clearsGitHubToken: true)
        }
    }

    static func configureGitHubEnvironment(
        for process: Process,
        instance: ConfiguredGitHubInstance = .default,
        credentialStore: CredentialStoreProtocol = CredentialStoreProvider.shared,
        repoPath: String? = nil
    ) {
        configureEnvironment(for: process, repoPath: repoPath)
        var env = process.environment ?? [:]

        // gh keeps several accounts per host but runs everything as the active one, and no
        // command takes a per-call account, so the account for this repository is applied by
        // putting its own token in the environment. The router answers with the repository's own
        // choice, or the only account that can reach the owner.
        let profileToken = RepositoryOverrideIndex.githubTokenProfileID(forRepoPath: repoPath)
            .flatMap { credentialStore.githubToken(for: $0, instance: instance) }
        let accountToken = profileToken ?? GitHubAccountRouter.account(forRepoPath: repoPath)
            .flatMap { GitHubCLIAccounts.token(forAccount: $0) }

        // The credential store is only consulted by the modes that use it: reading it in the
        // default mode would touch the Keychain on every call for a value that is discarded.
        let mode = GitHubAuthMode.current()
        let instanceToken: String? = switch mode {
        case .ghCLI: nil
        case .ghCLIWithToken, .restAPI: credentialStore.effectiveGithubToken(for: instance)
        }

        let decision = tokenEnvironment(accountToken: accountToken, mode: mode, instanceToken: instanceToken)

        if let token = decision.ghToken {
            env["GH_TOKEN"] = token
        } else {
            env.removeValue(forKey: "GH_TOKEN")
        }
        // Never let an inherited variable become an alternate credential source.
        env.removeValue(forKey: "GITHUB_TOKEN")

        process.environment = env
    }

    /// Load Claude CLI credentials from the chosen configuration's settings.json
    private static func loadClaudeCredentials(forRepoPath repoPath: String?, into env: inout [String: String]) {
        let resolved = ClaudeConfigSettings.resolved(forRepoPath: repoPath)
        let settingsEnv = ClaudeConfigSettings.settingsFile(for: resolved.choice, customPath: resolved.customPath)
            .flatMap { FileManager.default.contents(atPath: $0) }
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            .flatMap { $0["env"] as? [String: String] } ?? [:]
        ClaudeConfigSettings.applySettingsEnvironment(settingsEnv, to: &env)
    }
}

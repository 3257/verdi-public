import Foundation

/// The app and build named by a Bitrise build page link, as found on a GitHub check run.
struct BitriseBuildReference: Equatable, Hashable, Sendable {
    let appSlug: String
    let buildSlug: String

    /// Reads `https://app.bitrise.io/app/<app>/build/<build>`. Any other host, and the short
    /// `app.bitrise.io/build/<build>` form (the API has no build lookup without an app slug),
    /// give nil. The link comes from a PR's workflows, so each slug must be a plain identifier.
    init?(urlString: String) {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "app.bitrise.io",
              url.user == nil, url.port == nil else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 4, parts[0] == "app", parts[2] == "build",
              Self.isSlug(parts[1]), Self.isSlug(parts[3]) else { return nil }
        self.appSlug = parts[1]
        self.buildSlug = parts[3]
    }

    private static func isSlug(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 64 && text.unicodeScalars.allSatisfy {
            ($0.value < 128) && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_")
        }
    }
}

enum BitriseClientError: Error, Equatable, Sendable {
    case unauthorized
    case notFound
    case http(Int)
    case tooLarge
    case unreadable
    case transport

    /// A short reason for the log. Never contains the token or the request.
    var reason: String {
        switch self {
        case .unauthorized: "the token was refused"
        case .notFound: "the build was not found"
        case let .http(status): "HTTP \(status)"
        case .tooLarge: "the response was too large"
        case .unreadable: "the response could not be read"
        case .transport: "the request failed or timed out"
        }
    }
}

/// Read-only Bitrise API client. It sends GET requests only.
struct BitriseClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    static let baseURL = URL(string: "https://api.bitrise.io/v0.1")!
    static let timeout: TimeInterval = 10
    static let maxResponseBytes = 4_000_000
    static let maxFailures = 50

    private let token: String
    private let transport: Transport

    init(token: String, transport: @escaping Transport = BitriseClient.liveTransport) {
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        self.transport = transport
    }

    static let liveTransport: Transport = { request in
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        return try await session.data(for: request)
    }

    /// One line per failed or errored test case, `Class.name: message`, nested suites included.
    func failedTests(for build: BitriseBuildReference) async throws -> [String] {
        let data = try await get(
            path: "apps/\(build.appSlug)/builds/\(build.buildSlug)/test-results",
            query: [("status", "failed"), ("status", "error"), ("limit", String(Self.maxFailures))]
        )
        guard let results = try? JSONDecoder().decode(TestResults.self, from: data) else { throw BitriseClientError.unreadable }
        return Self.failureLines(in: results.testSuites ?? [])
    }

    /// One line per failed step, `step <title>: <first error>`.
    func failedSteps(for build: BitriseBuildReference) async throws -> [String] {
        try await failedStepDetails(for: build).map(\.line)
    }

    func failedStepDetails(for build: BitriseBuildReference) async throws -> [FailedStep] {
        let data = try await get(
            path: "apps/\(build.appSlug)/builds/\(build.buildSlug)/log/summary",
            query: [("status", "failed")]
        )
        guard let summary = try? JSONDecoder().decode(LogSummary.self, from: data) else { throw BitriseClientError.unreadable }
        return Self.failedSteps(in: summary)
    }

    /// Failed test or step lines found in the tail of the build log, for builds whose tests run
    /// outside Bitrise and so have no test report. Only the log chunks in the response are read;
    /// the full raw log is never downloaded.
    func failedLogLines(for build: BitriseBuildReference) async throws -> [String] {
        let data = try await get(path: "apps/\(build.appSlug)/builds/\(build.buildSlug)/log", query: [])
        guard let log = try? JSONDecoder().decode(BuildLog.self, from: data) else { throw BitriseClientError.unreadable }
        let text = (log.logChunks ?? [])
            .enumerated()
            .sorted { ($0.element.position ?? $0.offset) < ($1.element.position ?? $1.offset) }
            .compactMap(\.element.chunk)
            .joined()
        return Self.logFailureLines(in: text)
    }

    private func get(path: String, query: [(String, String)]) async throws -> Data {
        var components = URLComponents(url: Self.baseURL.appending(path: path), resolvingAgainstBaseURL: false)
        if !query.isEmpty { components?.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        guard let url = components?.url else { throw BitriseClientError.unreadable }
        var request = URLRequest(url: url, timeoutInterval: Self.timeout)
        request.httpMethod = "GET"
        request.setValue(token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw BitriseClientError.transport
        }
        guard let http = response as? HTTPURLResponse else { throw BitriseClientError.transport }
        switch http.statusCode {
        case 200..<300: break
        case 401, 403: throw BitriseClientError.unauthorized
        case 404: throw BitriseClientError.notFound
        default: throw BitriseClientError.http(http.statusCode)
        }
        guard data.count <= Self.maxResponseBytes else { throw BitriseClientError.tooLarge }
        return data
    }

    // MARK: - Parsing

    struct TestResults: Decodable {
        let testSuites: [Suite]?

        struct Suite: Decodable {
            let testCases: [Case]?
            let testSuites: [Suite]?

            enum CodingKeys: String, CodingKey { case testCases = "test_cases", testSuites = "test_suites" }
        }

        struct Case: Decodable {
            let className: String?
            let name: String?
            let message: String?
            let status: String?

            enum CodingKeys: String, CodingKey { case className = "class_name", name, message, status }
        }

        enum CodingKeys: String, CodingKey { case testSuites = "test_suites" }
    }

    struct LogSummary: Decodable {
        let execution: Execution?

        struct Execution: Decodable { let workflows: [Workflow]? }
        struct Workflow: Decodable { let steps: [Step]? }
        struct Step: Decodable {
            let title: String?
            let status: String?
            let errors: [StepError]?
        }
        struct StepError: Decodable { let message: String? }
    }

    struct BuildLog: Decodable {
        let logChunks: [Chunk]?

        struct Chunk: Decodable {
            let chunk: String?
            let position: Int?
        }

        enum CodingKeys: String, CodingKey { case logChunks = "log_chunks" }
    }

    struct FailedStep: Equatable, Sendable {
        let title: String
        let message: String?

        var line: String { BitriseClient.describe("step " + (title.isEmpty ? "(untitled)" : title), message: message) }

        /// True when the step has no error text, or only an exit status that says nothing about the cause.
        var hasOnlyGenericError: Bool {
            guard let first = message?.split(whereSeparator: \.isNewline).first
                .map({ $0.trimmingCharacters(in: .whitespaces) }), !first.isEmpty else { return true }
            return first.wholeMatch(of: #/(?i)(exit status|exit code|exited with( status| code)?)[\s:]*\d+\.?/#) != nil
        }
    }

    static let maxLogFailureLines = 10
    private static let logLineLimit = 200
    private static let genericLogKeys: Set<String> = ["status", "state", "result", "outcome", "build", "step", "run", "tests"]
    private static let nestingLimit = 12
    private static let messageLimit = 200

    static func failureLines(in suites: [TestResults.Suite], depth: Int = 0) -> [String] {
        guard depth < nestingLimit else { return [] }
        var lines: [String] = []
        for suite in suites {
            for testCase in suite.testCases ?? [] {
                if let status = testCase.status, status != "failed", status != "error" { continue }
                let name = [testCase.className, testCase.name]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: ".")
                guard !name.isEmpty else { continue }
                lines.append(describe(name, message: testCase.message))
            }
            lines += failureLines(in: suite.testSuites ?? [], depth: depth + 1)
            if lines.count >= maxFailures { return Array(lines.prefix(maxFailures)) }
        }
        return lines
    }

    static func failureLines(in summary: LogSummary) -> [String] {
        failedSteps(in: summary).map(\.line)
    }

    static func failedSteps(in summary: LogSummary) -> [FailedStep] {
        let failedStatuses: Set<String> = ["failed", "preparation_failed", "aborted", "aborted_with_custom_timeout", "aborted_with_no_output"]
        var steps: [FailedStep] = []
        for workflow in summary.execution?.workflows ?? [] {
            for step in workflow.steps ?? [] {
                guard let status = step.status, failedStatuses.contains(status) else { continue }
                let title = step.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                steps.append(FailedStep(title: title, message: step.errors?.compactMap(\.message).first))
            }
        }
        return Array(steps.prefix(maxFailures))
    }

    /// Lines of a build log tail that report a failed test or step. Colour codes and `[time]:`
    /// prefixes are removed first. A line is kept when it reads `<id>: failed`, `(<id>) - failed`,
    /// or holds `error:`; passed results, step-table rows and generic exit or build-failed noise
    /// are dropped. The same `<id>` reported in two formats is kept once, preferring the line
    /// with a link. At most 10 lines of at most 200 characters.
    static func logFailureLines(in text: String) -> [String] {
        var order: [String] = []
        var byKey: [String: String] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = cleanedLogLine(String(raw))
            guard let key = failureKey(of: line) else { continue }
            if let existing = byKey[key] {
                if !existing.contains("://"), line.contains("://") { byKey[key] = line }
            } else {
                order.append(key)
                byKey[key] = line
            }
        }
        return order.prefix(maxLogFailureLines).compactMap { key in
            byKey[key].map { String($0.prefix(logLineLimit)) }
        }
    }

    private static func cleanedLogLine(_ raw: String) -> String {
        raw.replacing(#/\u{1B}\[[0-9;?]*[A-Za-z]/#, with: "")
            // Bitrise masks secret values in the log, so a time prefix can read `[[REDACTED]:[REDACTED]9:27]:`.
            .replacing(#/^\s*\[\S*?\]:(?:\s+|$)/#, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The identity of the failure a line reports, or nil when the line reports none.
    private static func failureKey(of line: String) -> String? {
        guard !line.isEmpty, !line.hasPrefix("|"), !line.hasPrefix("+-") else { return nil }
        let lowered = line.lowercased()
        if lowered.hasPrefix("exit status") || lowered.contains("build failed") || lowered.contains("exit code") { return nil }
        if let match = line.firstMatch(of: #/^(?i)([^\s:()]+):\s*(?:failed|error)\b/#) {
            let key = String(match.1).lowercased()
            return genericLogKeys.contains(key) ? nil : key
        }
        if let match = line.firstMatch(of: #/^(?i)(?:\S+\s+)?\(([^()\s]+)\)\s*[\u{2014}\u{2013}-]+\s*(?:failed|error)\b/#) {
            return String(match.1).lowercased()
        }
        if line.contains(#/(?i)\berror:/#) || line.contains(#/(?i)[:)'\]\u{2014}\u{2013}-]\s*failed\b/#) {
            return lowered
        }
        return nil
    }

    /// `name: first line of the message, at most 200 characters`; the name alone without a message.
    private static func describe(_ name: String, message: String?) -> String {
        let first = message?
            .split(whereSeparator: \.isNewline).first
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        guard !first.isEmpty else { return name }
        return "\(name): \(first.prefix(messageLimit))"
    }
}

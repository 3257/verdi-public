import Testing
import Foundation
@testable import Verdi

/// GitHub service tests use a strict fake `gh` process runner. They never launch GitHub CLI,
/// read user credentials or preferences, or contact GitHub.
@Suite("GitHub Service Mock Tests")
struct GitHubServiceTests {
    private let fixtureRepo = "fixture/repo"

    @Test("Ticket prefixes filter the mocked PR list")
    func ticketPrefixesFilterMockedPRs() async throws {
        let runner = try makeRunner()
        let service = makeService(runner: runner)
        let expected: [(String, [String])] = [
            ("MEDIA", ["#101", "#106"]),
            ("API", ["#102"]),
            ("MOBILE", ["#103"]),
            ("WEB", ["#104"]),
            ("APP", ["#105"])
        ]

        for (prefix, expectedIDs) in expected {
            let results = try await service.listPRs(query: makeQuery(prefix: prefix, years: 2))
            #expect(results.map(\.id) == expectedIDs)
            #expect(results.allSatisfy { $0.title.localizedCaseInsensitiveContains(prefix) })
        }

        #expect(await runner.arguments.count == expected.count)
        #expect(await runner.executablePaths.allSatisfy { $0 == "/mock/bin/gh" })
    }

    @Test("Date windows filter merged PRs using the merged date")
    func dateWindowsFilterMockedPRs() async throws {
        let service = makeService(runner: try makeRunner())

        let week = try await service.listPRs(query: makeQuery(prefix: nil, weeks: 1))
        #expect(week.map(\.id) == ["#101", "#103", "#104"])

        let month = try await service.listPRs(query: makeQuery(prefix: nil, months: 1))
        #expect(month.map(\.id) == ["#101", "#102", "#103", "#104", "#105"])

        let year = try await service.listPRs(query: makeQuery(prefix: "MEDIA", years: 1))
        #expect(year.map(\.id) == ["#101"])
    }

    @Test("Listing maps GitHub fields and passes state and page limit to gh")
    func listingMapsFieldsAndArguments() async throws {
        let runner = try makeRunner()
        let service = makeService(runner: runner)
        let results = try await service.listPRs(query: makeQuery(prefix: "MEDIA", years: 2), limit: 17)
        let item = try #require(results.first)

        #expect(item.id == "#101")
        #expect(item.title == "[MEDIA-2403] Fixture pull request")
        #expect(item.author == "fixture-author")
        #expect(item.source == .github)
        #expect(item.url.absoluteString == "https://github.com/fixture/repo/pull/101")
        #expect(item.status == "MERGED")
        #expect(item.description == "Fixture description")
        #expect(item.branch == "feature/fixture")
        #expect(item.headSha == "fixture-head-sha")
        #expect(item.changedFiles == ["Sources/Fixture.swift"])
        #expect(item.reviewRequests == ["reviewer", "fixture/mobile"])
        #expect(item.assignees == ["assignee"])
        #expect(item.isDraft == false)

        let args = try #require(await runner.arguments.first)
        #expect(args.starts(with: ["pr", "list", "-R", fixtureRepo, "--state", "merged"]))
        #expect(args.suffix(2).elementsEqual(["--limit", "17"]))
    }

    @Test("An empty repository fails before invoking the mocked CLI")
    func emptyRepositoryDoesNotInvokeCLI() async throws {
        let runner = try makeRunner()
        let service = makeService(runner: runner, repoPath: "")

        await #expect(throws: GitHubService.GitHubError.self) {
            try await service.listPRs(query: makeQuery(prefix: nil, weeks: 1))
        }
        #expect(await runner.arguments.isEmpty)
    }

    @Test("CLI failures are surfaced without a real subprocess")
    func mockedCLIErrorIsSurfaced() async throws {
        let runner = try makeRunner(listStatus: 1)
        let service = makeService(runner: runner)

        await #expect(throws: GitHubService.GitHubError.self) {
            try await service.listPRs(query: makeQuery(prefix: nil, weeks: 1))
        }
        #expect(await runner.arguments.count == 1)
    }

    @Test("PR detail maps reviews, commits and comments from the mocked CLI")
    func mockedPRDetailMapsHistoryAndComments() async throws {
        let runner = try makeRunner()
        let service = makeService(runner: runner)
        let listed = try await service.listPRs(query: makeQuery(prefix: "MEDIA", weeks: 1))
        let item = try #require(listed.first)
        let detail = try await service.fetchDetail(for: item)

        #expect(detail.item.id == "#101")
        #expect(detail.item.description == "Fixture PR body")
        #expect(detail.history.map(\.field).sorted() == ["Commit", "Review"])
        #expect(detail.history.allSatisfy { !$0.author.isEmpty })
        #expect(detail.comments.map(\.id).sorted() == ["fixture-comment", "fixture-review"])
        #expect(detail.comments.map(\.author).sorted() == ["fixture-reviewer", "fixture-reviewer"])
        #expect(await runner.arguments.count == 2)
        #expect(await runner.arguments[1].starts(with: ["pr", "view", "101", "-R", fixtureRepo]))
    }

    @Test("Repository verification parses a mocked gh response")
    func mockedRepositoryVerificationParsesResponse() async throws {
        let runner = try makeRunner()
        let service = makeService(runner: runner)
        let access = try await service.verifyRepository(fixtureRepo)

        #expect(access.nameWithOwner == fixtureRepo)
        #expect(access.isPrivate)
        #expect(await runner.arguments == [["repo", "view", fixtureRepo, "--json", "nameWithOwner,isPrivate"]])
    }

    @Test("Invalid repositories are rejected before the mocked CLI runs")
    func invalidRepositoryDoesNotInvokeCLI() async throws {
        let runner = try makeRunner()
        let service = makeService(runner: runner)

        await #expect(throws: GitHubRepositoryVerificationError.invalidRepositoryPath) {
            try await service.verifyRepository("not-a-repository")
        }
        #expect(await runner.arguments.isEmpty)
    }

    @Test("Decode PR detail with string comment IDs")
    func decodePRDetailWithStringCommentIds() throws {
        let json = #"{"number":5350,"title":"Fixture PR","author":{"login":"fixture-author"},"createdAt":"2025-12-17T07:11:30Z","state":"OPEN","body":"Fixture body","comments":[{"id":"IC_fixture_1","author":{"login":"reviewer1"},"createdAt":"2025-12-17T08:29:59Z","body":"Comment body"}],"reviews":[{"id":"PRR_fixture_1","author":{"login":"reviewer1"},"state":"COMMENTED","submittedAt":"2025-12-17T07:32:36Z"}],"commits":[{"messageHeadline":"Initial commit","committedDate":"2025-12-17T05:22:26Z","authors":[{"login":"fixture-author"}]}]}"#
        let detail = try JSONDecoder().decode(GitHubPRDetail.self, from: Data(json.utf8))

        #expect(detail.number == 5350)
        #expect(detail.title == "Fixture PR")
        #expect(detail.author?.login == "fixture-author")
        #expect(detail.state == "OPEN")
        #expect(detail.comments?.first?.id == "IC_fixture_1")
        #expect(detail.reviews?.first?.id == "PRR_fixture_1")
        #expect(detail.commits?.count == 1)
    }

    @Test("Decode empty and null detail collections")
    func decodeEmptyAndNullDetailCollections() throws {
        let emptyJSON = #"{"number":1234,"title":"Empty fixture","comments":[],"reviews":[],"commits":[]}"#
        let empty = try JSONDecoder().decode(GitHubPRDetail.self, from: Data(emptyJSON.utf8))
        #expect(empty.comments?.isEmpty == true)
        #expect(empty.reviews?.isEmpty == true)
        #expect(empty.commits?.isEmpty == true)

        let nullJSON = #"{"number":9999,"title":"Minimal fixture","author":null,"createdAt":null,"mergedAt":null,"state":null,"body":null,"comments":null,"reviews":null,"commits":null}"#
        let minimal = try JSONDecoder().decode(GitHubPRDetail.self, from: Data(nullJSON.utf8))
        #expect(minimal.number == 9999)
        #expect(minimal.author == nil)
        #expect(minimal.comments == nil)
    }

    @Test("Decode a standalone comment with a string ID")
    func decodeCommentWithStringID() throws {
        let json = #"{"id":"IC_fixture_1","author":{"login":"fixture-reviewer"},"createdAt":"2025-12-17T08:29:59Z","body":"Fixture comment"}"#
        let comment = try JSONDecoder().decode(GitHubComment.self, from: Data(json.utf8))

        #expect(comment.id == "IC_fixture_1")
        #expect(comment.author?.login == "fixture-reviewer")
        #expect(comment.body == "Fixture comment")
    }

    @Test("Executable discovery exposes expected platform paths")
    func executableFinderUsesExpectedPaths() {
        #expect(ExecutableFinder.standardPaths.contains("/usr/local/bin"))
        #expect(ExecutableFinder.standardPaths.contains("/opt/homebrew/bin"))
        #expect(ExecutableFinder.standardPaths.contains("/usr/bin"))
        #expect(ExecutableFinder.claudePaths.contains(NSHomeDirectory() + "/.local/bin/claude"))
        #expect(ExecutableFinder.claudePaths.contains("/opt/homebrew/bin/claude"))
    }

    @Test("ExecutableFinder Claude and GitHub paths include common locations")
    func executableFinderProviderPathsIncludeCommonLocations() {
        #expect(ExecutableFinder.claudePaths.contains("/usr/local/bin/claude"))
        #expect(ExecutableFinder.ghPaths.contains("/usr/local/bin/gh"))
        #expect(ExecutableFinder.ghPaths.contains("/opt/homebrew/bin/gh"))
        #expect(ExecutableFinder.ghPaths.contains("/usr/bin/gh"))
    }

    @Test("ExecutableFinder prepends standard paths and supplies a default path")
    func executableFinderBuildsPaths() {
        let existing = ExecutableFinder.buildPath(existing: "/custom/path")
        #expect(existing.hasPrefix("/usr/local/bin"))
        #expect(existing.contains("/opt/homebrew/bin"))
        #expect(existing.contains(NSHomeDirectory() + "/.local/bin"))
        #expect(existing.contains("/custom/path"))
        #expect(ExecutableFinder.buildPath(existing: nil).contains("/usr/bin:/bin"))
    }

    @Test("ExecutableFinder finds and rejects executables without invoking them")
    func executableFinderChecksPathsWithoutLaunchingProcesses() {
        #expect(ExecutableFinder.find("env")?.lastPathComponent == "env")
        #expect(ExecutableFinder.find("this_executable_definitely_does_not_exist_12345") == nil)

        let process = Process()
        ExecutableFinder.configureEnvironment(for: process)
        #expect(process.environment?["PATH"]?.contains("/usr/local/bin") == true)
    }

    private func makeService(runner: MockGitHubProcessRunner, repoPath: String? = nil) -> GitHubService {
        GitHubService(
            credentialStore: MockCredentialStore(),
            repoPath: repoPath ?? fixtureRepo,
            processRunner: runner,
            ghExecutable: { URL(fileURLWithPath: "/mock/bin/gh") },
            // Keep test setup independent from the user's GitHub preferences and credential state.
            processConfigurator: { _, _ in }
        )
    }

    private func makeRunner(listStatus: Int32 = 0) throws -> MockGitHubProcessRunner {
        let now = Date()
        let rows: [[String: Any]] = [
            makePR(number: 101, title: "[MEDIA-2403] Fixture pull request", daysAgo: 1, now: now, detailed: true),
            makePR(number: 102, title: "[API-2403] Fixture pull request", daysAgo: 10, now: now),
            makePR(number: 103, title: "[MOBILE-210] Fixture pull request", daysAgo: 2, now: now),
            makePR(number: 104, title: "[WEB-2403] Fixture pull request", daysAgo: 5, now: now),
            makePR(number: 105, title: "[APP-2403] Fixture pull request", daysAgo: 25, now: now),
            makePR(number: 106, title: "[MEDIA-2301] Old fixture pull request", daysAgo: 400, now: now)
        ]
        let listData = try JSONSerialization.data(withJSONObject: rows)
        let detail = #"{"number":101,"title":"[MEDIA-2403] Fixture pull request","author":{"login":"fixture-author"},"createdAt":"2026-01-01T00:00:00Z","mergedAt":"2026-01-02T00:00:00Z","state":"MERGED","body":"Fixture PR body","comments":[{"id":"fixture-comment","author":{"login":"fixture-reviewer"},"createdAt":"2026-01-04T00:00:00Z","body":"Fixture comment"}],"reviews":[{"id":"fixture-review","author":{"login":"fixture-reviewer"},"state":"COMMENTED","submittedAt":"2026-01-03T00:00:00Z","body":"Fixture review"}],"commits":[{"messageHeadline":"Fixture commit","committedDate":"2026-01-02T12:00:00Z","authors":[{"login":"fixture-author"}]}]}"#
        return MockGitHubProcessRunner(
            listResponse: listData,
            detailResponse: Data(detail.utf8),
            repositoryResponse: Data(#"{"nameWithOwner":"fixture/repo","isPrivate":true}"#.utf8),
            listStatus: listStatus
        )
    }

    private func makePR(number: Int, title: String, daysAgo: Int, now: Date, detailed: Bool = false) -> [String: Any] {
        let createdAt = iso8601(now.addingTimeInterval(TimeInterval(-((daysAgo + 2) * 86_400))))
        let mergedAt = iso8601(now.addingTimeInterval(TimeInterval(-(daysAgo * 86_400))))
        var value: [String: Any] = [
            "number": number,
            "title": title,
            "author": ["login": "fixture-author"],
            "createdAt": createdAt,
            "mergedAt": mergedAt,
            "closedAt": NSNull(),
            "url": "https://github.com/fixture/repo/pull/\(number)",
            "state": "MERGED",
            "body": "Fixture description",
            "headRefName": "feature/fixture",
            "headRefOid": "fixture-head-sha",
            "files": [["path": "Sources/Fixture.swift"]],
            "reviewRequests": [["login": "reviewer"], ["slug": "fixture/mobile"]],
            "assignees": [["login": "assignee"]],
            "isDraft": false
        ]
        if !detailed {
            value["files"] = []
            value["reviewRequests"] = []
            value["assignees"] = []
        }
        return value
    }

    private func iso8601(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    private func makeQuery(
        prefix: String?,
        weeks: Int = 0,
        months: Int = 0,
        years: Int = 0,
        state: ParsedQuery.QueryState = .merged
    ) -> ParsedQuery {
        let now = Date()
        let calendar = Calendar.current
        let startDate: Date
        if years > 0 {
            startDate = calendar.date(byAdding: .year, value: -years, to: now)!
        } else if weeks > 0 {
            startDate = calendar.date(byAdding: .weekOfYear, value: -weeks, to: now)!
        } else if months > 0 {
            startDate = calendar.date(byAdding: .month, value: -months, to: now)!
        } else {
            startDate = now
        }
        return ParsedQuery(
            source: .github,
            ticketPrefix: prefix,
            dateRange: DateInterval(start: startDate, end: now),
            state: state,
            purpose: "test",
            rawQuery: "test query"
        )
    }
}

/// An actor keeps captured invocations isolated while tests assert the exact CLI boundary.
private actor MockGitHubProcessRunner: ProcessRunning {
    private let listResponse: Data
    private let detailResponse: Data
    private let repositoryResponse: Data
    private let listStatus: Int32
    private(set) var arguments: [[String]] = []
    private(set) var executablePaths: [String] = []

    init(listResponse: Data, detailResponse: Data, repositoryResponse: Data, listStatus: Int32) {
        self.listResponse = listResponse
        self.detailResponse = detailResponse
        self.repositoryResponse = repositoryResponse
        self.listStatus = listStatus
    }

    func run(
        _ process: Process,
        input: Data?,
        timeout: TimeInterval?,
        onOutput: (@Sendable (Data) -> Void)?,
        onError: (@Sendable (Data) -> Void)?
    ) async throws -> ProcessOutput {
        let args = process.arguments ?? []
        arguments.append(args)
        executablePaths.append(process.executableURL?.path ?? "<missing>")
        guard process.executableURL?.path == "/mock/bin/gh" else {
            return ProcessOutput(stdout: Data(), stderr: Data("unexpected executable".utf8), status: 126)
        }

        if args.starts(with: ["pr", "list"]) {
            return ProcessOutput(
                stdout: listStatus == 0 ? listResponse : Data(),
                stderr: listStatus == 0 ? Data() : Data("mock CLI failure".utf8),
                status: listStatus
            )
        }
        if args.starts(with: ["pr", "view"]) {
            return ProcessOutput(stdout: detailResponse, stderr: Data(), status: 0)
        }
        if args.starts(with: ["repo", "view"]) {
            return ProcessOutput(stdout: repositoryResponse, stderr: Data(), status: 0)
        }
        return ProcessOutput(stdout: Data(), stderr: Data("unexpected mocked command".utf8), status: 64)
    }
}

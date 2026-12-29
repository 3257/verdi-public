import XCTest
@testable import Verdi

// MARK: - Mock URLProtocol for HTTP Request Interception

/// A mock URLProtocol that intercepts HTTP requests for testing
final class MockURLProtocol: URLProtocol {
    /// Handler that receives requests and returns mock responses
    nonisolated(unsafe) static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    /// Captured requests for verification
    nonisolated(unsafe) static var capturedRequests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool {
        return true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        return request
    }

    override func startLoading() {
        MockURLProtocol.capturedRequests.append(request)

        guard let handler = MockURLProtocol.requestHandler else {
            XCTFail("No request handler set")
            return
        }

        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    static func reset() {
        requestHandler = nil
        capturedRequests = []
    }
}

// MARK: - Test Helpers

/// Creates a mock URLSession with MockURLProtocol
private func createMockSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MockURLProtocol.self]
    return URLSession(configuration: config)
}

/// Extracts body data from a URLRequest (handles both httpBody and httpBodyStream)
private func extractBody(from request: URLRequest) -> Data? {
    if let body = request.httpBody {
        return body
    }
    guard let stream = request.httpBodyStream else { return nil }
    stream.open()
    defer { stream.close() }
    var data = Data()
    let bufferSize = 1024
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
    defer { buffer.deallocate() }
    while stream.hasBytesAvailable {
        let read = stream.read(buffer, maxLength: bufferSize)
        if read > 0 {
            data.append(buffer, count: read)
        } else {
            break
        }
    }
    return data.isEmpty ? nil : data
}

/// Creates a GitHubRESTService with mock dependencies
private func createService(
    withToken: Bool = true,
    baseURL: String = "https://api.github.com",
    defaultRepo: String? = "owner/repo"
) -> GitHubRESTService {
    let credentialStore = MockCredentialStore()
    let instance = ConfiguredGitHubInstance(
        displayName: "Test",
        baseURL: baseURL,
        defaultRepo: defaultRepo
    )

    if withToken {
        credentialStore.setGithubToken("test-token", for: instance)
    }

    return GitHubRESTService(
        instance: instance,
        credentialStore: credentialStore,
        session: createMockSession()
    )
}

/// Creates a mock HTTP response
private func mockResponse(
    url: URL,
    statusCode: Int = 200,
    headers: [String: String]? = nil
) -> HTTPURLResponse {
    HTTPURLResponse(
        url: url,
        statusCode: statusCode,
        httpVersion: "HTTP/1.1",
        headerFields: headers
    )!
}

// MARK: - GitHubRESTService Initialization Tests

final class GitHubRESTServiceInitTests: XCTestCase {

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    func testServiceInitialization() {
        let service = createService()

        XCTAssertEqual(service.serviceType, .github)
        XCTAssertEqual(service.baseURL.absoluteString, "https://api.github.com")
    }

    func testServiceWithEnterpriseURL() {
        let service = createService(baseURL: "https://github.company.com/api/v3")

        XCTAssertEqual(service.baseURL.absoluteString, "https://github.company.com/api/v3")
    }

    func testServiceWithInvalidURLFallsBackToDefault() {
        let service = createService(baseURL: "")

        XCTAssertEqual(service.baseURL.absoluteString, "https://api.github.com")
    }
}

// MARK: - listPullRequests Tests

final class GitHubRESTServiceListPRsTests: XCTestCase {

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    func testListPullRequestsReturnsResults() async throws {
        let service = createService()

        MockURLProtocol.requestHandler = { request in
            XCTAssertTrue(request.url?.path.contains("/search/issues") ?? false)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")

            let json = """
            {
                "total_count": 2,
                "incomplete_results": false,
                "items": [
                    {
                        "id": 1,
                        "number": 123,
                        "title": "Fix bug",
                        "body": "Description",
                        "state": "open",
                        "created_at": "2024-01-01T00:00:00Z",
                        "updated_at": "2024-01-02T00:00:00Z",
                        "closed_at": null,
                        "html_url": "https://github.com/owner/repo/pull/123",
                        "user": {"login": "testuser", "id": 1, "avatar_url": null},
                        "pull_request": {"merged_at": null}
                    },
                    {
                        "id": 2,
                        "number": 124,
                        "title": "Add feature",
                        "body": null,
                        "state": "closed",
                        "created_at": "2024-01-03T00:00:00Z",
                        "updated_at": "2024-01-04T00:00:00Z",
                        "closed_at": "2024-01-04T00:00:00Z",
                        "html_url": "https://github.com/owner/repo/pull/124",
                        "user": {"login": "anotheruser", "id": 2, "avatar_url": null},
                        "pull_request": {"merged_at": "2024-01-04T00:00:00Z"}
                    }
                ]
            }
            """
            return (mockResponse(url: request.url!), Data(json.utf8))
        }

        let query = PRQuery(repoPath: "owner/repo")
        let result = try await service.listPullRequests(query: query)

        XCTAssertEqual(result.items.count, 2)
        XCTAssertEqual(result.total, 2)
        XCTAssertEqual(result.items[0].number, 123)
        XCTAssertEqual(result.items[0].title, "Fix bug")
        XCTAssertEqual(result.items[0].author, "testuser")
        XCTAssertEqual(result.items[0].state, .open)
        XCTAssertEqual(result.items[1].number, 124)
        XCTAssertEqual(result.items[1].state, .merged)
    }

    func testListPullRequestsUsesDefaultRepo() async throws {
        let service = createService(defaultRepo: "default/repo")

        MockURLProtocol.requestHandler = { request in
            let query = request.url?.query ?? ""
            XCTAssertTrue(query.contains("repo:default/repo"))

            let json = """
            {"total_count": 0, "incomplete_results": false, "items": []}
            """
            return (mockResponse(url: request.url!), Data(json.utf8))
        }

        let query = PRQuery() // No repoPath specified
        _ = try await service.listPullRequests(query: query)
    }

    func testListPullRequestsWithStateFilter() async throws {
        let service = createService()

        MockURLProtocol.requestHandler = { request in
            let query = request.url?.query ?? ""
            XCTAssertTrue(query.contains("is:merged"), "Query should contain merged filter")

            let json = """
            {"total_count": 0, "incomplete_results": false, "items": []}
            """
            return (mockResponse(url: request.url!), Data(json.utf8))
        }

        let query = PRQuery(repoPath: "owner/repo", state: .merged)
        _ = try await service.listPullRequests(query: query)
    }

    func testListPullRequestsWithDateRange() async throws {
        let service = createService()

        MockURLProtocol.requestHandler = { request in
            let query = request.url?.query ?? ""
            XCTAssertTrue(query.contains("updated:"), "Query should contain date filter")

            let json = """
            {"total_count": 0, "incomplete_results": false, "items": []}
            """
            return (mockResponse(url: request.url!), Data(json.utf8))
        }

        let startDate = Date()
        let endDate = Calendar.current.date(byAdding: .day, value: 7, to: startDate)!
        let query = PRQuery(
            repoPath: "owner/repo",
            dateRange: DateInterval(start: startDate, end: endDate)
        )
        _ = try await service.listPullRequests(query: query)
    }

    func testListPullRequestsWithAuthorFilter() async throws {
        let service = createService()

        MockURLProtocol.requestHandler = { request in
            let query = request.url?.query ?? ""
            XCTAssertTrue(query.contains("author:testuser"), "Query should contain author filter")

            let json = """
            {"total_count": 0, "incomplete_results": false, "items": []}
            """
            return (mockResponse(url: request.url!), Data(json.utf8))
        }

        let query = PRQuery(repoPath: "owner/repo", author: "testuser")
        _ = try await service.listPullRequests(query: query)
    }

    func testListPullRequestsHandlesEmptyResults() async throws {
        let service = createService()

        MockURLProtocol.requestHandler = { request in
            let json = """
            {"total_count": 0, "incomplete_results": false, "items": []}
            """
            return (mockResponse(url: request.url!), Data(json.utf8))
        }

        let query = PRQuery(repoPath: "owner/repo")
        let result = try await service.listPullRequests(query: query)

        XCTAssertTrue(result.items.isEmpty)
        XCTAssertEqual(result.total, 0)
        XCTAssertNil(result.nextPageToken)
    }

    func testListPullRequestsThrowsWithoutRepoPath() async {
        let service = createService(defaultRepo: nil)

        let query = PRQuery() // No repoPath, no default

        do {
            _ = try await service.listPullRequests(query: query)
            XCTFail("Should throw error")
        } catch {
            XCTAssertTrue(error is GitHostingError)
        }
    }

    func testListPullRequestsOffersANextPageWhenAFullPageLeavesMore() async throws {
        let service = createService()

        MockURLProtocol.requestHandler = { request in
            let query = request.url?.query ?? ""
            XCTAssertTrue(query.contains("per_page=2"), "The page size should reach the API")
            XCTAssertTrue(query.contains("page=1"), "The requested page should reach the API")

            let json = """
            {
                "total_count": 5,
                "incomplete_results": false,
                "items": [
                    {"id": 1, "number": 1, "title": "One", "state": "open",
                     "created_at": "2024-01-01T00:00:00Z", "updated_at": "2024-01-01T00:00:00Z",
                     "html_url": "https://github.com/owner/repo/pull/1",
                     "user": {"login": "a", "id": 1, "avatar_url": null}, "pull_request": {"merged_at": null}},
                    {"id": 2, "number": 2, "title": "Two", "state": "open",
                     "created_at": "2024-01-02T00:00:00Z", "updated_at": "2024-01-02T00:00:00Z",
                     "html_url": "https://github.com/owner/repo/pull/2",
                     "user": {"login": "a", "id": 1, "avatar_url": null}, "pull_request": {"merged_at": null}}
                ]
            }
            """
            return (mockResponse(url: request.url!), Data(json.utf8))
        }

        let result = try await service.listPullRequests(query: PRQuery(repoPath: "owner/repo", limit: 2, page: 1))

        XCTAssertEqual(result.items.count, 2)
        XCTAssertEqual(result.total, 5)
        XCTAssertEqual(result.nextPageToken, "2", "A full page with a larger total should offer the next page")
    }

    func testListPullRequestsDoesNotOfferANextPageOnAShortPage() async throws {
        let service = createService()

        MockURLProtocol.requestHandler = { request in
            let query = request.url?.query ?? ""
            XCTAssertTrue(query.contains("page=2"), "The requested page should reach the API")

            let json = """
            {
                "total_count": 5,
                "incomplete_results": false,
                "items": [
                    {"id": 3, "number": 3, "title": "Three", "state": "open",
                     "created_at": "2024-01-03T00:00:00Z", "updated_at": "2024-01-03T00:00:00Z",
                     "html_url": "https://github.com/owner/repo/pull/3",
                     "user": {"login": "a", "id": 1, "avatar_url": null}, "pull_request": {"merged_at": null}}
                ]
            }
            """
            return (mockResponse(url: request.url!), Data(json.utf8))
        }

        let result = try await service.listPullRequests(query: PRQuery(repoPath: "owner/repo", limit: 2, page: 2))

        XCTAssertEqual(result.items.count, 1)
        XCTAssertNil(result.nextPageToken, "A short page is the end even when the total claims more")
    }
}

// MARK: - getPullRequest Tests

final class GitHubRESTServiceGetPRTests: XCTestCase {

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    func testGetPullRequestReturnsDetail() async throws {
        let service = createService()

        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""

            if path.contains("/pulls/123") && !path.contains("/reviews") && !path.contains("/comments") && !path.contains("/commits") {
                // PR detail
                let json = """
                {
                    "id": 1,
                    "number": 123,
                    "title": "Fix bug",
                    "body": "Description",
                    "state": "open",
                    "created_at": "2024-01-01T00:00:00Z",
                    "updated_at": "2024-01-02T00:00:00Z",
                    "merged_at": null,
                    "closed_at": null,
                    "html_url": "https://github.com/owner/repo/pull/123",
                    "user": {"login": "testuser", "id": 1, "avatar_url": null},
                    "head": {"ref": "feature/branch", "sha": "abc123", "repo": {"full_name": "owner/repo"}},
                    "base": {"ref": "main", "sha": "def456", "repo": {"full_name": "owner/repo"}}
                }
                """
                return (mockResponse(url: request.url!), Data(json.utf8))
            } else if path.contains("/reviews") {
                let json = """
                [
                    {
                        "id": 1,
                        "user": {"login": "reviewer", "id": 2, "avatar_url": null},
                        "state": "APPROVED",
                        "body": "LGTM",
                        "submitted_at": "2024-01-02T00:00:00Z"
                    }
                ]
                """
                return (mockResponse(url: request.url!), Data(json.utf8))
            } else if path.contains("/issues/") && path.contains("/comments") {
                // Issue comments
                let json = """
                [
                    {
                        "id": 10,
                        "user": {"login": "commenter", "id": 3, "avatar_url": null},
                        "body": "Nice work!",
                        "created_at": "2024-01-01T12:00:00Z"
                    }
                ]
                """
                return (mockResponse(url: request.url!), Data(json.utf8))
            } else if path.contains("/pulls/") && path.contains("/comments") {
                // Review comments
                let json = "[]"
                return (mockResponse(url: request.url!), Data(json.utf8))
            } else if path.contains("/commits") {
                let json = """
                [
                    {
                        "sha": "abc123",
                        "commit": {
                            "message": "Initial commit",
                            "author": {"name": "Test User", "email": "test@example.com", "date": "2024-01-01T00:00:00Z"},
                            "committer": {"name": "Test User", "email": "test@example.com", "date": "2024-01-01T00:00:00Z"}
                        }
                    }
                ]
                """
                return (mockResponse(url: request.url!), Data(json.utf8))
            }

            XCTFail("Unexpected request: \(path)")
            return (mockResponse(url: request.url!, statusCode: 404), Data())
        }

        let result = try await service.getPullRequest(repoPath: "owner/repo", number: 123)

        XCTAssertEqual(result.pullRequest.number, 123)
        XCTAssertEqual(result.pullRequest.title, "Fix bug")
        XCTAssertEqual(result.pullRequest.sourceBranch, "feature/branch")
        XCTAssertEqual(result.pullRequest.targetBranch, "main")
        XCTAssertEqual(result.reviews.count, 1)
        XCTAssertEqual(result.reviews[0].state, .approved)
        XCTAssertEqual(result.comments.count, 1)
        XCTAssertEqual(result.commits.count, 1)
    }
}

// MARK: - getPullRequestComments Tests

final class GitHubRESTServiceCommentsTests: XCTestCase {

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    func testGetPullRequestCommentsReturnsAll() async throws {
        let service = createService()

        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""

            if path.contains("/issues/") && path.contains("/comments") {
                let json = """
                [
                    {
                        "id": 1,
                        "user": {"login": "user1", "id": 1, "avatar_url": null},
                        "body": "General comment",
                        "created_at": "2024-01-01T00:00:00Z"
                    }
                ]
                """
                return (mockResponse(url: request.url!), Data(json.utf8))
            } else if path.contains("/pulls/") && path.contains("/comments") {
                let json = """
                [
                    {
                        "id": 2,
                        "user": {"login": "user2", "id": 2, "avatar_url": null},
                        "body": "Inline comment",
                        "created_at": "2024-01-02T00:00:00Z",
                        "path": "src/main.swift",
                        "line": 42
                    }
                ]
                """
                return (mockResponse(url: request.url!), Data(json.utf8))
            }

            return (mockResponse(url: request.url!, statusCode: 404), Data())
        }

        let comments = try await service.getPullRequestComments(repoPath: "owner/repo", number: 123)

        XCTAssertEqual(comments.count, 2)
        // Comments should be sorted by date
        XCTAssertEqual(comments[0].body, "General comment")
        XCTAssertTrue(comments[1].body.contains("Inline comment"))
        XCTAssertTrue(comments[1].body.contains("src/main.swift:42"))
    }
}

// MARK: - getPullRequestReviews Tests

final class GitHubRESTServiceReviewsTests: XCTestCase {

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    func testGetPullRequestReviewsReturnsAll() async throws {
        let service = createService()

        MockURLProtocol.requestHandler = { request in
            let json = """
            [
                {
                    "id": 1,
                    "user": {"login": "reviewer1", "id": 1, "avatar_url": null},
                    "state": "APPROVED",
                    "body": "LGTM",
                    "submitted_at": "2024-01-01T00:00:00Z"
                },
                {
                    "id": 2,
                    "user": {"login": "reviewer2", "id": 2, "avatar_url": null},
                    "state": "CHANGES_REQUESTED",
                    "body": "Please fix",
                    "submitted_at": "2024-01-02T00:00:00Z"
                }
            ]
            """
            return (mockResponse(url: request.url!), Data(json.utf8))
        }

        let reviews = try await service.getPullRequestReviews(repoPath: "owner/repo", number: 123)

        XCTAssertEqual(reviews.count, 2)
        XCTAssertEqual(reviews[0].author, "reviewer1")
        XCTAssertEqual(reviews[0].state, .approved)
        XCTAssertEqual(reviews[1].author, "reviewer2")
        XCTAssertEqual(reviews[1].state, .changesRequested)
    }
}

// MARK: - listBranches Tests

final class GitHubRESTServiceBranchesTests: XCTestCase {

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    func testListBranchesReturnsWithDefault() async throws {
        let service = createService()

        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""

            if path.hasSuffix("/repos/owner/repo") {
                let json = """
                {
                    "id": 1,
                    "name": "repo",
                    "full_name": "owner/repo",
                    "default_branch": "main"
                }
                """
                return (mockResponse(url: request.url!), Data(json.utf8))
            } else if path.contains("/branches") {
                let json = """
                [
                    {"name": "main", "commit": {"sha": "abc", "url": "https://..."}, "protected": true},
                    {"name": "develop", "commit": {"sha": "def", "url": "https://..."}, "protected": false},
                    {"name": "feature/test", "commit": {"sha": "ghi", "url": "https://..."}, "protected": false}
                ]
                """
                return (mockResponse(url: request.url!), Data(json.utf8))
            }

            return (mockResponse(url: request.url!, statusCode: 404), Data())
        }

        let branches = try await service.listBranches(repoPath: "owner/repo")

        XCTAssertEqual(branches.count, 3)
        // Default branch should be first
        XCTAssertEqual(branches[0].name, "main")
        XCTAssertTrue(branches[0].isDefault)
        XCTAssertFalse(branches[1].isDefault)
        XCTAssertFalse(branches[2].isDefault)
    }
}

// MARK: - postComment Tests

final class GitHubRESTServicePostCommentTests: XCTestCase {

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    func testPostCommentSuccess() async throws {
        let service = createService()

        var capturedBody: Data?
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertTrue(request.url?.path.contains("/issues/123/comments") ?? false)
            capturedBody = extractBody(from: request)

            let json = """
            {"id": 1, "body": "Test comment"}
            """
            return (mockResponse(url: request.url!, statusCode: 201), Data(json.utf8))
        }

        try await service.postComment(repoPath: "owner/repo", prNumber: 123, body: "Test comment")

        // Verify request body
        XCTAssertNotNil(capturedBody)
        if let body = capturedBody {
            let decoded = try JSONDecoder().decode([String: String].self, from: body)
            XCTAssertEqual(decoded["body"], "Test comment")
        }
    }
}

// MARK: - postInlineComment Tests

final class GitHubRESTServicePostInlineCommentTests: XCTestCase {

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    func testPostInlineCommentSuccess() async throws {
        let service = createService()

        var requestCount = 0
        MockURLProtocol.requestHandler = { request in
            requestCount += 1
            let path = request.url?.path ?? ""

            if path.contains("/pulls/123") && !path.contains("/comments") {
                // First call: get PR to get commit SHA
                let json = """
                {
                    "id": 1,
                    "number": 123,
                    "title": "PR",
                    "body": null,
                    "state": "open",
                    "created_at": "2024-01-01T00:00:00Z",
                    "updated_at": "2024-01-02T00:00:00Z",
                    "merged_at": null,
                    "closed_at": null,
                    "html_url": "https://github.com/owner/repo/pull/123",
                    "user": {"login": "user", "id": 1, "avatar_url": null},
                    "head": {"ref": "feature", "sha": "commit-sha-123", "repo": null},
                    "base": {"ref": "main", "sha": "base-sha", "repo": null}
                }
                """
                return (mockResponse(url: request.url!), Data(json.utf8))
            } else if path.contains("/pulls/123/comments") {
                // Second call: post the comment
                XCTAssertEqual(request.httpMethod, "POST")

                if let body = extractBody(from: request) {
                    let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
                    XCTAssertEqual(json?["commit_id"] as? String, "commit-sha-123")
                    XCTAssertEqual(json?["path"] as? String, "src/file.swift")
                    XCTAssertEqual(json?["line"] as? Int, 42)
                }

                return (mockResponse(url: request.url!, statusCode: 201), Data("{}".utf8))
            }

            return (mockResponse(url: request.url!, statusCode: 404), Data())
        }

        try await service.postInlineComment(
            repoPath: "owner/repo",
            prNumber: 123,
            file: "src/file.swift",
            line: 42,
            body: "Review comment"
        )

        XCTAssertEqual(requestCount, 2)
    }
}

// MARK: - Error Handling Tests

final class GitHubRESTServiceErrorTests: XCTestCase {

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    func testMissingCredentialsThrows() async {
        let service = createService(withToken: false)

        MockURLProtocol.requestHandler = { _ in
            XCTFail("Should not make request without token")
            return (mockResponse(url: URL(string: "https://api.github.com")!), Data())
        }

        do {
            _ = try await service.listPullRequests(query: PRQuery(repoPath: "owner/repo"))
            XCTFail("Should throw error")
        } catch let error as GitHostingError {
            if case .missingCredentials = error {
                // Expected
            } else {
                XCTFail("Wrong error type: \(error)")
            }
        } catch {
            XCTFail("Wrong error type: \(error)")
        }
    }

    func testUnauthorizedThrowsInvalidCredentials() async {
        let service = createService()

        MockURLProtocol.requestHandler = { request in
            return (mockResponse(url: request.url!, statusCode: 401), Data())
        }

        do {
            _ = try await service.listPullRequests(query: PRQuery(repoPath: "owner/repo"))
            XCTFail("Should throw error")
        } catch let error as GitHostingError {
            if case .invalidCredentials = error {
                // Expected
            } else {
                XCTFail("Wrong error type: \(error)")
            }
        } catch {
            XCTFail("Wrong error type: \(error)")
        }
    }

    func testRateLimitThrowsAPIError() async {
        let service = createService()

        MockURLProtocol.requestHandler = { request in
            let headers = ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1234567890"]
            return (mockResponse(url: request.url!, statusCode: 403, headers: headers), Data())
        }

        do {
            _ = try await service.listPullRequests(query: PRQuery(repoPath: "owner/repo"))
            XCTFail("Should throw error")
        } catch let error as GitHostingError {
            if case .apiError(let statusCode, let message) = error {
                XCTAssertEqual(statusCode, 403)
                XCTAssertTrue(message.contains("Rate limit"))
            } else {
                XCTFail("Wrong error type: \(error)")
            }
        } catch {
            XCTFail("Wrong error type: \(error)")
        }
    }

    func testNotFoundThrowsAPIError() async {
        let service = createService()

        MockURLProtocol.requestHandler = { request in
            return (mockResponse(url: request.url!, statusCode: 404), Data())
        }

        do {
            _ = try await service.getPullRequest(repoPath: "owner/repo", number: 999)
            XCTFail("Should throw error")
        } catch let error as GitHostingError {
            if case .apiError(let statusCode, _) = error {
                XCTAssertEqual(statusCode, 404)
            } else {
                XCTFail("Wrong error type: \(error)")
            }
        } catch {
            XCTFail("Wrong error type: \(error)")
        }
    }

    func testValidationErrorExtractsMessage() async {
        let service = createService()

        MockURLProtocol.requestHandler = { request in
            let json = """
            {"message": "Validation Failed", "documentation_url": "https://docs.github.com"}
            """
            return (mockResponse(url: request.url!, statusCode: 422), Data(json.utf8))
        }

        do {
            _ = try await service.listPullRequests(query: PRQuery(repoPath: "owner/repo"))
            XCTFail("Should throw error")
        } catch let error as GitHostingError {
            if case .apiError(let statusCode, let message) = error {
                XCTAssertEqual(statusCode, 422)
                XCTAssertEqual(message, "Validation Failed")
            } else {
                XCTFail("Wrong error type: \(error)")
            }
        } catch {
            XCTFail("Wrong error type: \(error)")
        }
    }
}

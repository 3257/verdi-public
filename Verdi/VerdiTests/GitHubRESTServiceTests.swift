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
            _ = try await service.listPullRequests(query: PRQuery(repoPath: "owner/repo"))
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

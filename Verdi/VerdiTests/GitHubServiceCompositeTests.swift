import XCTest
@testable import Verdi

// MARK: - GitHubServiceComposite Initialization Tests

final class GitHubServiceCompositeInitTests: XCTestCase {

    func testCompositeWithTokenCreatesRESTService() {
        let credentialStore = MockCredentialStore()
        let instance = ConfiguredGitHubInstance(
            displayName: "Test",
            baseURL: "https://api.github.com",
            defaultRepo: "owner/repo"
        )
        credentialStore.setGithubToken("test-token", for: instance)

        let composite = GitHubServiceComposite(instance: instance, credentialStore: credentialStore)

        XCTAssertEqual(composite.serviceType, .github)
        XCTAssertEqual(composite.instanceId, instance.id)
        XCTAssertEqual(composite.baseURL.absoluteString, "https://api.github.com")
    }

    func testCompositeWithoutTokenOnlyCLI() {
        let credentialStore = MockCredentialStore()
        let instance = ConfiguredGitHubInstance(
            displayName: "Test",
            baseURL: "https://api.github.com",
            defaultRepo: "owner/repo"
        )
        // No token set - should still create successfully with CLI only

        let composite = GitHubServiceComposite(instance: instance, credentialStore: credentialStore)

        XCTAssertEqual(composite.serviceType, .github)
        XCTAssertEqual(composite.instanceId, instance.id)
    }

    func testCompositeWithEnterpriseURL() {
        let credentialStore = MockCredentialStore()
        let instance = ConfiguredGitHubInstance(
            displayName: "Enterprise",
            baseURL: "https://github.company.com/api/v3",
            defaultRepo: "team/project"
        )
        credentialStore.setGithubToken("token", for: instance)

        let composite = GitHubServiceComposite(instance: instance, credentialStore: credentialStore)

        XCTAssertEqual(composite.baseURL.absoluteString, "https://github.company.com/api/v3")
    }

    func testCompositeWithInvalidURLFallsBack() {
        let credentialStore = MockCredentialStore()
        let instance = ConfiguredGitHubInstance(
            displayName: "Invalid",
            baseURL: "", // Invalid URL
            defaultRepo: nil
        )

        let composite = GitHubServiceComposite(instance: instance, credentialStore: credentialStore)

        // Should fall back to default GitHub URL
        XCTAssertEqual(composite.baseURL.absoluteString, "https://api.github.com")
    }
}

// MARK: - Client-side date filter (replaces the gh --search qualifier)

final class GitHubServiceDateFilterTests: XCTestCase {

    private let since = ISO8601DateFormatter().date(from: "2026-08-30T00:00:00Z")!

    func testMergedQueryUsesMergedAt() {
        // Created long ago but merged inside the window -> kept
        XCTAssertTrue(GitHubService.isWithinRange(
            createdAt: "2026-01-01T00:00:00Z", mergedAt: "2026-09-04T16:54:16Z", closedAt: "2026-09-04T16:54:16Z",
            state: .merged, since: since))
        // Merged before the window -> dropped
        XCTAssertFalse(GitHubService.isWithinRange(
            createdAt: "2026-08-31T00:00:00Z", mergedAt: "2026-08-29T00:00:00Z", closedAt: nil,
            state: .merged, since: since))
    }

    func testOpenQueryUsesCreatedAt() {
        XCTAssertTrue(GitHubService.isWithinRange(
            createdAt: "2026-09-05T10:00:00Z", mergedAt: nil, closedAt: nil, state: .open, since: since))
        XCTAssertFalse(GitHubService.isWithinRange(
            createdAt: "2026-08-01T10:00:00Z", mergedAt: nil, closedAt: nil, state: .open, since: since))
    }

    func testClosedQueryUsesClosedAt() {
        XCTAssertTrue(GitHubService.isWithinRange(
            createdAt: "2026-01-01T00:00:00Z", mergedAt: nil, closedAt: "2026-09-01T00:00:00Z", state: .closed, since: since))
    }

    func testUnparseableDateIsKept() {
        XCTAssertTrue(GitHubService.isWithinRange(
            createdAt: "not-a-date", mergedAt: nil, closedAt: nil, state: .all, since: since))
    }
}

// MARK: - Effective Token Resolution Tests

final class GitHubEffectiveTokenTests: XCTestCase {

    func testInstanceTokenWinsOverLegacyToken() {
        let store = MockCredentialStore()
        let instance = ConfiguredGitHubInstance.default
        store.githubToken = "legacy-token"
        store.setGithubToken("instance-token", for: instance)

        XCTAssertEqual(store.effectiveGithubToken(for: instance), "instance-token")
        XCTAssertEqual(store.effectiveGithubTokenSource(for: instance), .appSettings)
    }

    func testFallsBackToLegacyTokenWhenInstanceTokenMissing() {
        let store = MockCredentialStore()
        let instance = ConfiguredGitHubInstance.default
        store.githubToken = "legacy-token"

        XCTAssertEqual(store.effectiveGithubToken(for: instance), "legacy-token")
        XCTAssertEqual(store.effectiveGithubTokenSource(for: instance), .appSettings)
    }

    func testNoTokenAnywhereIsNotSet() {
        let store = MockCredentialStore()
        let instance = ConfiguredGitHubInstance.default

        XCTAssertNil(store.effectiveGithubToken(for: instance))
        XCTAssertEqual(store.effectiveGithubTokenSource(for: instance), .notSet)
    }
}

// MARK: - gh auth status parsing

final class GitHubCLISessionProbeTests: XCTestCase {

    func testParsesAccountFromLoggedInOutput() {
        let output = """
        github.com
          ✓ Logged in to github.com account octocat (keyring)
          - Active account: true
        """
        XCTAssertEqual(GitHubCLISessionProbe.parseAccount(from: output), "octocat")
    }

    func testReturnsNilWhenNotLoggedIn() {
        let output = "You are not logged into any GitHub hosts. To log in, run: gh auth login"
        XCTAssertNil(GitHubCLISessionProbe.parseAccount(from: output))
    }
}

// MARK: - Protocol Conformance Tests

final class GitHubServiceCompositeProtocolTests: XCTestCase {

    func testConformsToGitHostingService() {
        let credentialStore = MockCredentialStore()
        let instance = ConfiguredGitHubInstance.default

        let composite = GitHubServiceComposite(instance: instance, credentialStore: credentialStore)

        // Verify protocol properties are accessible
        let _: GitServiceType = composite.serviceType
        let _: URL = composite.baseURL
        let _: UUID = composite.instanceId

        XCTAssertEqual(composite.serviceType, .github)
    }

    func testConformsToSendable() async {
        let credentialStore = MockCredentialStore()
        let instance = ConfiguredGitHubInstance.default

        let composite = GitHubServiceComposite(instance: instance, credentialStore: credentialStore)

        // Sendable conformance: capturing the composite in a Task closure only
        // compiles under strict concurrency if it is truly Sendable. .value
        // resolves the real service type on the other side of that boundary.
        let type = await Task { composite.serviceType }.value
        XCTAssertEqual(type, .github)
    }
}

// MARK: - Test Initializer Tests

final class GitHubServiceCompositeTestInitTests: XCTestCase {

    func testExplicitServicesInitializer() {
        let credentialStore = MockCredentialStore()
        let instance = ConfiguredGitHubInstance.default
        let cliAdapter = GitHubCLIServiceAdapter(instance: instance, credentialStore: credentialStore)

        let composite = GitHubServiceComposite(
            restService: nil,
            cliAdapter: cliAdapter,
            baseURL: URL(string: "https://api.github.com")!,
            instanceId: UUID()
        )

        XCTAssertEqual(composite.serviceType, .github)
        XCTAssertEqual(composite.baseURL.absoluteString, "https://api.github.com")
    }

    func testExplicitServicesWithREST() {
        let credentialStore = MockCredentialStore()
        let instance = ConfiguredGitHubInstance.default
        credentialStore.setGithubToken("token", for: instance)

        let restService = GitHubRESTService(instance: instance, credentialStore: credentialStore)
        let cliAdapter = GitHubCLIServiceAdapter(instance: instance, credentialStore: credentialStore)

        let composite = GitHubServiceComposite(
            restService: restService,
            cliAdapter: cliAdapter,
            baseURL: URL(string: "https://api.github.com")!,
            instanceId: UUID()
        )

        XCTAssertEqual(composite.serviceType, .github)
    }
}

// MARK: - Factory Integration Tests
// Note: GitHostingServiceFactory uses concrete CredentialStore type, not the protocol
// These tests verify the factory works with real CredentialStore at the integration level

final class GitHubServiceCompositeFactoryTests: XCTestCase {

    func testCompositeCreatedByFactoryHasCorrectType() {
        // Verify that GitHubServiceComposite can be created and is the expected type
        let credentialStore = MockCredentialStore()
        let instance = ConfiguredGitHubInstance(
            displayName: "Test",
            baseURL: "https://api.github.com",
            defaultRepo: "owner/repo"
        )
        credentialStore.setGithubToken("token", for: instance)

        // Create composite directly (factory uses concrete CredentialStore)
        let composite = GitHubServiceComposite(instance: instance, credentialStore: credentialStore)

        // Verify it has expected properties
        XCTAssertEqual(composite.serviceType, .github)
        XCTAssertEqual(composite.instanceId, instance.id)
    }

    func testCompositeConformsToGitHostingService() {
        let credentialStore = MockCredentialStore()
        let instance = ConfiguredGitHubInstance.default

        // Create as protocol type
        let service: any GitHostingService = GitHubServiceComposite(
            instance: instance,
            credentialStore: credentialStore
        )

        // Verify it conforms to protocol
        XCTAssertEqual(service.serviceType, .github)
    }
}

// MARK: - Integration Tests with URLProtocol Mocking

/// These tests verify actual fallback behavior using URLProtocol to mock HTTP responses
final class GitHubServiceCompositeIntegrationTests: XCTestCase {

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    /// Creates a composite with a mock session for testing REST behavior
    private func createCompositeWithMockSession() -> GitHubServiceComposite {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let mockSession = URLSession(configuration: config)

        let credentialStore = MockCredentialStore()
        let instance = ConfiguredGitHubInstance(
            displayName: "Test",
            baseURL: "https://api.github.com",
            defaultRepo: "owner/repo"
        )
        credentialStore.setGithubToken("test-token", for: instance)

        // Create REST service with mock session
        let restService = GitHubRESTService(
            instance: instance,
            credentialStore: credentialStore,
            session: mockSession
        )

        let cliAdapter = GitHubCLIServiceAdapter(
            instance: instance,
            credentialStore: credentialStore
        )

        return GitHubServiceComposite(
            restService: restService,
            cliAdapter: cliAdapter,
            baseURL: URL(string: "https://api.github.com")!,
            instanceId: instance.id
        )
    }

    func testRESTSuccessDoesNotFallback() async throws {
        let composite = createCompositeWithMockSession()

        var requestCount = 0
        MockURLProtocol.requestHandler = { request in
            requestCount += 1

            // Return valid search response
            let json = """
            {
                "total_count": 1,
                "incomplete_results": false,
                "items": [
                    {
                        "id": 1,
                        "number": 123,
                        "title": "Test PR",
                        "body": null,
                        "state": "open",
                        "created_at": "2024-01-01T00:00:00Z",
                        "updated_at": "2024-01-02T00:00:00Z",
                        "closed_at": null,
                        "html_url": "https://github.com/owner/repo/pull/123",
                        "user": {"login": "user", "id": 1, "avatar_url": null},
                        "pull_request": {"merged_at": null}
                    }
                ]
            }
            """
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: nil
            )!
            return (response, Data(json.utf8))
        }

        let result = try await composite.listPullRequests(query: PRQuery(repoPath: "owner/repo"))

        // Only REST should be called (no CLI fallback)
        XCTAssertEqual(requestCount, 1)
        XCTAssertEqual(result.items.count, 1)
        XCTAssertEqual(result.items[0].number, 123)
    }

    func testRESTErrorTriggersWarningLog() async {
        let composite = createCompositeWithMockSession()

        MockURLProtocol.requestHandler = { request in
            // Return 500 error to trigger fallback
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 500,
                httpVersion: "HTTP/1.1",
                headerFields: nil
            )!
            return (response, Data())
        }

        // The composite will try REST, fail, and fall back to CLI
        // CLI will also fail (no gh CLI in test environment), but the fallback is attempted
        do {
            _ = try await composite.listPullRequests(query: PRQuery(repoPath: "owner/repo"))
            // If this succeeds, CLI was available
        } catch {
            // Expected - CLI likely not available in test environment
            // The important thing is that REST was tried first
        }

        XCTAssertFalse(MockURLProtocol.capturedRequests.isEmpty, "REST request should have been attempted")
    }
}

// MARK: - WorkItem Detail Backward Compatibility Tests

final class GitHubServiceCompositeWorkItemTests: XCTestCase {

    func testFetchDetailForWorkItemUsesAdapter() async {
        let credentialStore = MockCredentialStore()
        // defaultRepo nil + WorkItem.repoPath nil routes through the CLI adapter's
        // `item.repoPath ?? instance.defaultRepo` guard, which throws deterministically
        // BEFORE any gh/network call — so this is env-independent and never a cliError.
        let instance = ConfiguredGitHubInstance(
            displayName: "Test",
            baseURL: "https://api.github.com",
            defaultRepo: nil
        )
        credentialStore.setGithubToken("token", for: instance)

        let composite = GitHubServiceComposite(instance: instance, credentialStore: credentialStore)

        let workItem = WorkItem(
            id: "#123",
            title: "Test PR",
            source: .github,
            author: "testuser",
            createdAt: Date(),
            updatedAt: Date(),
            url: URL(string: "https://github.com/owner/repo/pull/123")!,
            status: "open",
            description: nil,
            repoPath: nil,
            branch: "feature",
            serviceType: .github
        )

        // fetchDetail routes to the CLI adapter; the nil-repo guard throws a real
        // GitHostingError.invalidResponse. Await inside do/catch because the
        // throwing expression itself is async (XCTAssertThrowsError can't await).
        do {
            _ = try await composite.fetchDetail(for: workItem)
            XCTFail("Expected fetchDetail to throw GitHostingError.invalidResponse")
        } catch let error as GitHostingError {
            // GitHostingError is not Equatable (it carries Error), so match the case.
            guard case .invalidResponse = error else {
                return XCTFail("Expected .invalidResponse, got \(error)")
            }
        } catch {
            XCTFail("Expected GitHostingError.invalidResponse, got \(error)")
        }
    }
}

import XCTest
@testable import Verdi

// MARK: - Git Service Type Tests

final class GitServiceTypeTests: XCTestCase {

    func testDisplayName() {
        XCTAssertEqual(GitServiceType.github.displayName, "GitHub")
    }

    func testDefaultBaseURL() {
        XCTAssertEqual(GitServiceType.github.defaultBaseURL.absoluteString, "https://api.github.com")
    }

    func testToWorkItemSource() {
        XCTAssertEqual(GitServiceType.github.toWorkItemSource, .github)
    }

    func testCodable() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for serviceType in GitServiceType.allCases {
            let data = try encoder.encode(serviceType)
            let decoded = try decoder.decode(GitServiceType.self, from: data)
            XCTAssertEqual(serviceType, decoded)
        }
    }
}

// MARK: - PR State Tests

final class PRStateTests: XCTestCase {

    // MARK: - GitHub State Mapping

    func testGitHubOpenState() {
        let state = PRState(from: "open", serviceType: .github)
        XCTAssertEqual(state, .open)
    }

    func testGitHubClosedState() {
        let state = PRState(from: "closed", serviceType: .github)
        XCTAssertEqual(state, .closed)
    }

    func testGitHubMergedState() {
        let state = PRState(from: "merged", serviceType: .github)
        XCTAssertEqual(state, .merged)
    }

    func testGitHubUnknownStateDefaultsToOpen() {
        let state = PRState(from: "unknown", serviceType: .github)
        XCTAssertEqual(state, .open)
    }



    // MARK: - Case Insensitivity

    func testCaseInsensitivity() {
        XCTAssertEqual(PRState(from: "OPEN", serviceType: .github), .open)
        XCTAssertEqual(PRState(from: "Open", serviceType: .github), .open)
    }
}

// MARK: - Review State Tests

final class ReviewStateTests: XCTestCase {

    // MARK: - GitHub Review State Mapping

    func testGitHubApprovedState() {
        let state = ReviewState(from: "APPROVED", serviceType: .github)
        XCTAssertEqual(state, .approved)
    }

    func testGitHubChangesRequestedState() {
        let state = ReviewState(from: "CHANGES_REQUESTED", serviceType: .github)
        XCTAssertEqual(state, .changesRequested)
    }

    func testGitHubCommentedState() {
        let state = ReviewState(from: "COMMENTED", serviceType: .github)
        XCTAssertEqual(state, .commented)
    }

    func testGitHubPendingState() {
        let state = ReviewState(from: "PENDING", serviceType: .github)
        XCTAssertEqual(state, .pending)
    }

    func testGitHubDismissedState() {
        let state = ReviewState(from: "DISMISSED", serviceType: .github)
        XCTAssertEqual(state, .dismissed)
    }



    // MARK: - Unknown State Defaults

    func testUnknownStateDefaultsToCommented() {
        XCTAssertEqual(ReviewState(from: "unknown", serviceType: .github), .commented)
    }
}

// MARK: - Configured GitHub Instance Tests

final class ConfiguredGitHubInstanceTests: XCTestCase {

    func testDefaultInstance() {
        let instance = ConfiguredGitHubInstance.default
        XCTAssertEqual(instance.displayName, "GitHub")
        XCTAssertEqual(instance.baseURL, "https://api.github.com")
        XCTAssertTrue(instance.isEnabled)
        XCTAssertFalse(instance.isEnterprise)
    }

    func testCredentialKeyPrefix() {
        let id = UUID(uuidString: "12345678-1234-1234-1234-123456789012")!
        let instance = ConfiguredGitHubInstance(id: id, displayName: "Test")
        XCTAssertEqual(instance.credentialKeyPrefix, "github_12345678-1234-1234-1234-123456789012")
    }

    func testIsEnterpriseForGitHubCom() {
        let instance = ConfiguredGitHubInstance(displayName: "GitHub", baseURL: "https://api.github.com")
        XCTAssertFalse(instance.isEnterprise)
    }

    func testIsEnterpriseForEnterpriseServer() {
        let instance = ConfiguredGitHubInstance(displayName: "Enterprise", baseURL: "https://github.mycompany.com/api/v3")
        XCTAssertTrue(instance.isEnterprise)
    }

    func testCodable() throws {
        let original = ConfiguredGitHubInstance(
            id: UUID(),
            displayName: "Test Instance",
            baseURL: "https://github.example.com/api/v3",
            isEnabled: false
        )

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        let data = try encoder.encode(original)
        let decoded = try decoder.decode(ConfiguredGitHubInstance.self, from: data)

        XCTAssertEqual(original, decoded)
    }
}

// MARK: - Pull Request Model Tests

final class PullRequestModelTests: XCTestCase {

    func testToWorkItem() {
        let pr = PullRequest(
            id: "123",
            number: 456,
            title: "Test PR Title",
            author: "testuser",
            state: .merged,
            createdAt: Date(timeIntervalSince1970: 1000),
            updatedAt: Date(timeIntervalSince1970: 2000),
            mergedAt: Date(timeIntervalSince1970: 3000),
            closedAt: nil,
            url: URL(string: "https://github.com/owner/repo/pull/456")!,
            sourceBranch: "feature/test",
            targetBranch: "main",
            description: "Test description",
            repoPath: "owner/repo",
            serviceType: .github
        )

        let workItem = pr.toWorkItem()

        XCTAssertEqual(workItem.id, "#456")
        XCTAssertEqual(workItem.title, "Test PR Title")
        XCTAssertEqual(workItem.author, "testuser")
        XCTAssertEqual(workItem.source, .github)
        XCTAssertEqual(workItem.status, "merged")
        XCTAssertEqual(workItem.description, "Test description")
        XCTAssertEqual(workItem.repoPath, "owner/repo")
        XCTAssertEqual(workItem.branch, "feature/test")
    }

    func testPullRequestHashable() {
        let fixedDate = Date(timeIntervalSince1970: 1000)
        let pr1 = makePullRequest(id: "1", number: 1, date: fixedDate)
        let pr2 = makePullRequest(id: "1", number: 1, date: fixedDate)
        let pr3 = makePullRequest(id: "2", number: 2, date: fixedDate)

        XCTAssertEqual(pr1, pr2)
        XCTAssertNotEqual(pr1, pr3)

        var set = Set<PullRequest>()
        set.insert(pr1)
        set.insert(pr2)
        XCTAssertEqual(set.count, 1)
    }

    private func makePullRequest(id: String, number: Int, date: Date) -> PullRequest {
        PullRequest(
            id: id,
            number: number,
            title: "Test",
            author: "user",
            state: .open,
            createdAt: date,
            updatedAt: date,
            mergedAt: nil,
            closedAt: nil,
            url: URL(string: "https://example.com")!,
            sourceBranch: "feature",
            targetBranch: "main",
            description: nil,
            repoPath: "owner/repo",
            serviceType: .github
        )
    }
}

// MARK: - Pull Request Detail Tests

final class PullRequestDetailTests: XCTestCase {

    func testToWorkItemDetail() {
        let pr = PullRequest(
            id: "123",
            number: 456,
            title: "Test PR",
            author: "testuser",
            state: .merged,
            createdAt: Date(timeIntervalSince1970: 1000),
            updatedAt: Date(timeIntervalSince1970: 2000),
            mergedAt: nil,
            closedAt: nil,
            url: URL(string: "https://github.com/owner/repo/pull/456")!,
            sourceBranch: "feature/test",
            targetBranch: "main",
            description: nil,
            repoPath: "owner/repo",
            serviceType: .github
        )

        let comments = [
            PRComment(id: "c1", author: "reviewer", body: "LGTM", createdAt: Date(timeIntervalSince1970: 1500))
        ]

        let reviews = [
            PRReview(id: "r1", author: "reviewer", state: .approved, body: nil, submittedAt: Date(timeIntervalSince1970: 1600))
        ]

        let commits = [
            PRCommit(id: "sha1", message: "Initial commit", author: "testuser", date: Date(timeIntervalSince1970: 1100))
        ]

        let detail = PullRequestDetail(pullRequest: pr, comments: comments, reviews: reviews, commits: commits)
        let workItemDetail = detail.toWorkItemDetail()

        XCTAssertEqual(workItemDetail.item.id, "#456")
        XCTAssertEqual(workItemDetail.comments.count, 1)
        XCTAssertEqual(workItemDetail.comments.first?.author, "reviewer")
        XCTAssertEqual(workItemDetail.comments.first?.body, "LGTM")

        // History should contain both reviews and commits
        XCTAssertEqual(workItemDetail.history.count, 2)

        // History should be sorted by date descending
        XCTAssertGreaterThan(workItemDetail.history[0].date, workItemDetail.history[1].date)
    }
}

// MARK: - Error Type Tests

final class GitHostingErrorTests: XCTestCase {

    func testErrorDescriptions() {
        XCTAssertEqual(GitHostingError.invalidCredentials.errorDescription, "Invalid credentials")
        XCTAssertEqual(GitHostingError.missingCredentials.errorDescription, "Credentials not configured")
        XCTAssertEqual(GitHostingError.invalidResponse.errorDescription, "Invalid response from server")
        XCTAssertEqual(GitHostingError.notSupported("Feature X").errorDescription, "Feature X")
        XCTAssertEqual(GitHostingError.apiError(statusCode: 404, message: "Not Found").errorDescription, "API error (404): Not Found")
    }
}

// MARK: - Query Model Tests

final class PRQueryTests: XCTestCase {

    func testDefaultValues() {
        let query = PRQuery()
        XCTAssertNil(query.repoPath)
        XCTAssertNil(query.state)
        XCTAssertNil(query.author)
        XCTAssertNil(query.dateRange)
        XCTAssertNil(query.searchText)
        XCTAssertNil(query.targetBranch)
        XCTAssertEqual(query.limit, 100)
    }

    func testCustomValues() {
        let dateRange = DateInterval(start: Date(), duration: 86400)
        let query = PRQuery(
            repoPath: "owner/repo",
            state: .merged,
            author: "testuser",
            dateRange: dateRange,
            searchText: "fix",
            targetBranch: "main",
            limit: 50
        )

        XCTAssertEqual(query.repoPath, "owner/repo")
        XCTAssertEqual(query.state, .merged)
        XCTAssertEqual(query.author, "testuser")
        XCTAssertNotNil(query.dateRange)
        XCTAssertEqual(query.searchText, "fix")
        XCTAssertEqual(query.targetBranch, "main")
        XCTAssertEqual(query.limit, 50)
    }
}

import Testing
import Foundation
@testable import Verdi

// MARK: - Test Helpers

/// Creates a GitHubViewModel with MockCredentialStore to avoid keychain prompts during tests
@MainActor
private func createGitHubViewModel() -> GitHubViewModel {
    GitHubViewModel(credentialStore: MockCredentialStore())
}

// MARK: - GitHubViewModel Tests

@Suite("GitHubViewModel Tests")
@MainActor
struct GitHubViewModelTests {

    // MARK: - Default Values

    @Test("GitHubViewModel has correct default values")
    func defaultValues() {
        let viewModel = createGitHubViewModel()

        #expect(viewModel.selectedRepoPath == "")
        #expect(viewModel.ticketPrefix == "")
        #expect(viewModel.timeValue == 2)
        #expect(viewModel.timeUnit == .weeks)
        #expect(viewModel.prState == .all)  // Empty prStates means "All"
    }

    @Test("GitHubViewModel default state is not loading")
    func defaultNotLoading() {
        let viewModel = createGitHubViewModel()

        #expect(viewModel.isLoading == false)
    }

    @Test("GitHubViewModel results are initially empty")
    func defaultResultsEmpty() {
        let viewModel = createGitHubViewModel()

        #expect(viewModel.results.isEmpty)
        #expect(viewModel.errorMessage == nil)
    }

    // MARK: - Computed Properties

    @Test("GitHubViewModel hasCachedResults false when results empty")
    func hasCachedResultsFalseWhenEmpty() {
        let viewModel = createGitHubViewModel()

        #expect(viewModel.hasCachedResults == false)
    }

    @Test("GitHubViewModel hasCachedResults false when no lastFetchedAt")
    func hasCachedResultsFalseWhenNoFetchDate() {
        let viewModel = createGitHubViewModel()
        viewModel.results = [createMockWorkItem()]
        viewModel.lastFetchedAt = nil

        #expect(viewModel.hasCachedResults == false)
    }

    @Test("GitHubViewModel hasCachedResults true when has results and fetch date")
    func hasCachedResultsTrueWhenHasData() {
        let viewModel = createGitHubViewModel()
        viewModel.results = [createMockWorkItem()]
        viewModel.lastFetchedAt = Date()

        #expect(viewModel.hasCachedResults == true)
    }

    @Test("GitHubViewModel lastFetchedTimeAgo nil when no fetch date")
    func lastFetchedTimeAgoNilWhenNoDate() {
        let viewModel = createGitHubViewModel()

        #expect(viewModel.lastFetchedTimeAgo == nil)
    }

    @Test("GitHubViewModel lastFetchedTimeAgo returns just now for recent fetch")
    func lastFetchedTimeAgoJustNow() {
        let viewModel = createGitHubViewModel()
        viewModel.lastFetchedAt = Date()

        #expect(viewModel.lastFetchedTimeAgo == "just now")
    }

    // MARK: - StructuredFields Computed Property

    @Test("currentStructuredFields reflects current form values")
    func currentStructuredFieldsReflectsForm() {
        let viewModel = createGitHubViewModel()
        viewModel.selectedRepoPath = "example-org/sample-android"
        viewModel.ticketPrefix = "APP"
        viewModel.prState = .open
        viewModel.timeValue = 5
        viewModel.timeUnit = .days

        let fields = viewModel.currentStructuredFields

        #expect(fields.repoPath == "example-org/sample-android")
        #expect(fields.ticketPrefix == "APP")
        #expect(fields.states == [.open])
        #expect(fields.timeValue == 5)
        #expect(fields.timeUnit == "days")
    }

    @Test("currentStructuredFields uses nil ticketPrefix for 'All'")
    func currentStructuredFieldsNilTicketPrefixForAll() {
        let viewModel = createGitHubViewModel()
        viewModel.ticketPrefix = ""

        let fields = viewModel.currentStructuredFields

        #expect(fields.ticketPrefix == nil)
    }

    // MARK: - Saved Query Support

    @Test("applySavedQuery applies all values correctly")
    func applySavedQueryAppliesAllValues() async {
        let viewModel = createGitHubViewModel()
        let query = SavedGitHubQuery(
            name: "Test Query",
            repoPath: "example-org/sample-android",
            ticketPrefix: "APP",
            states: [.open],
            timeValue: 5,
            timeUnit: "days"
        )

        await viewModel.applySavedQuery(query)

        #expect(viewModel.activeSavedQuery?.id == query.id)
        #expect(viewModel.selectedRepoPath == "example-org/sample-android")
        #expect(viewModel.ticketPrefix == "APP")
        #expect(viewModel.prState == .open)
        #expect(viewModel.timeValue == 5)
        #expect(viewModel.timeUnit == .days)
    }

    @Test("applySavedQuery handles nil ticketPrefix")
    func applySavedQueryHandlesNilTicketPrefix() async {
        let viewModel = createGitHubViewModel()
        let query = SavedGitHubQuery(
            name: "All Prefixes",
            repoPath: "example-org/sample-ios",
            ticketPrefix: nil,
            states: [.merged],
            timeValue: 2,
            timeUnit: "weeks"
        )

        await viewModel.applySavedQuery(query)

        #expect(viewModel.ticketPrefix == "")
    }

    @Test("clearActiveSavedQuery clears active query")
    func clearActiveQueryWorks() async {
        let viewModel = createGitHubViewModel()
        let query = SavedGitHubQuery(name: "Test")

        await viewModel.applySavedQuery(query)
        #expect(viewModel.activeSavedQuery != nil)

        viewModel.clearActiveSavedQuery()

        #expect(viewModel.activeSavedQuery == nil)
        #expect(viewModel.isModifiedFromSaved == false)
    }

    @Test("buildUpdatedSavedQuery returns nil when no active query")
    func buildUpdatedReturnsNilWhenNoActive() {
        let viewModel = createGitHubViewModel()

        let updated = viewModel.buildUpdatedSavedQuery()

        #expect(updated == nil)
    }

    @Test("buildUpdatedSavedQuery preserves query ID")
    func buildUpdatedPreservesId() async {
        let viewModel = createGitHubViewModel()
        let query = SavedGitHubQuery(name: "Original")

        await viewModel.applySavedQuery(query)
        viewModel.selectedRepoPath = "example-org/sample-android"

        let updated = viewModel.buildUpdatedSavedQuery()

        #expect(updated?.id == query.id)
    }

    @Test("buildUpdatedSavedQuery reflects form changes")
    func buildUpdatedReflectsChanges() async {
        let viewModel = createGitHubViewModel()
        let query = SavedGitHubQuery(
            name: "Original",
            repoPath: "example-org/sample-ios",
            ticketPrefix: "MEDIA",
            states: [.merged],
            timeValue: 2,
            timeUnit: "weeks"
        )

        await viewModel.applySavedQuery(query)
        viewModel.selectedRepoPath = "example-org/sample-android"
        viewModel.ticketPrefix = "APP"
        viewModel.prState = .open
        viewModel.timeValue = 10
        viewModel.timeUnit = .days

        let updated = viewModel.buildUpdatedSavedQuery()

        #expect(updated?.repoPath == "example-org/sample-android")
        #expect(updated?.ticketPrefix == "APP")
        #expect(updated?.states == [.open])
        #expect(updated?.timeValue == 10)
        #expect(updated?.timeUnit == "days")
    }

    // MARK: - Modification Tracking

    @Test("isModifiedFromSaved false when no active query")
    func isModifiedFalseWithoutActiveQuery() {
        let viewModel = createGitHubViewModel()

        #expect(viewModel.isModifiedFromSaved == false)
    }

    @Test("isModifiedFromSaved false immediately after applying query")
    func isModifiedFalseAfterApply() async {
        let viewModel = createGitHubViewModel()
        let query = SavedGitHubQuery(name: "Test", repoPath: "example-org/sample-ios")

        await viewModel.applySavedQuery(query)

        #expect(viewModel.isModifiedFromSaved == false)
    }

    @Test("isModifiedFromSaved true after changing repo")
    func isModifiedTrueAfterRepoChange() async {
        let viewModel = createGitHubViewModel()
        let query = SavedGitHubQuery(name: "Test", repoPath: "acme/one")

        await viewModel.applySavedQuery(query)
        viewModel.selectedRepoPath = "acme/two"

        #expect(viewModel.isModifiedFromSaved == true)
    }

    @Test("isModifiedFromSaved true after changing state")
    func isModifiedTrueAfterStateChange() async {
        let viewModel = createGitHubViewModel()
        let query = SavedGitHubQuery(name: "Test", states: [.merged])

        await viewModel.applySavedQuery(query)
        viewModel.prState = .open

        #expect(viewModel.isModifiedFromSaved == true)
    }

    @Test("isModifiedFromSaved true after changing ticketPrefix")
    func isModifiedTrueAfterTicketPrefixChange() async {
        let viewModel = createGitHubViewModel()
        let query = SavedGitHubQuery(name: "Test", ticketPrefix: "MEDIA")

        await viewModel.applySavedQuery(query)
        viewModel.ticketPrefix = "APP"

        #expect(viewModel.isModifiedFromSaved == true)
    }

    @Test("isModifiedFromSaved true after changing timeValue")
    func isModifiedTrueAfterTimeValueChange() async {
        let viewModel = createGitHubViewModel()
        let query = SavedGitHubQuery(name: "Test", timeValue: 2)

        await viewModel.applySavedQuery(query)
        viewModel.timeValue = 5

        #expect(viewModel.isModifiedFromSaved == true)
    }

    @Test("isModifiedFromSaved true after changing timeUnit")
    func isModifiedTrueAfterTimeUnitChange() async {
        let viewModel = createGitHubViewModel()
        let query = SavedGitHubQuery(name: "Test", timeUnit: "weeks")

        await viewModel.applySavedQuery(query)
        viewModel.timeUnit = .days

        #expect(viewModel.isModifiedFromSaved == true)
    }

    // MARK: - Helper

    private func createMockWorkItem() -> WorkItem {
        WorkItem(
            id: "PR-1",
            title: "Test PR",
            source: .github,
            author: "Test Author",
            createdAt: Date(),
            url: URL(string: "https://github.com/test/repo/pull/1")!,
            status: "merged",
            description: "Test description",
            repoPath: "example-org/sample-ios"
        )
    }
}

// MARK: - Stale Query Responses

@Suite("GitHubViewModel request ownership")
@MainActor
struct GitHubViewModelRequestTests {
    /// Holds the first page for one repository until the test releases it
    @MainActor
    final class GatedFetcher {
        let slowRepo: String
        var pending: CheckedContinuation<Void, Never>?

        init(slowRepo: String) { self.slowRepo = slowRepo }

        func fetch(_ query: PRQuery) async throws -> PRSearchResult {
            let repo = query.repoPath ?? ""
            if repo == slowRepo { await withCheckedContinuation { pending = $0 } }
            let pullRequest = PullRequest(
                id: repo, number: 1, title: "PR in \(repo)", author: "author", state: .open,
                createdAt: FixedClock.now, updatedAt: FixedClock.now, mergedAt: nil, closedAt: nil,
                url: URL(string: "https://github.com/\(repo)/pull/1")!, sourceBranch: "feature",
                targetBranch: "main", description: nil, repoPath: repo, serviceType: .github
            )
            return PRSearchResult(items: [pullRequest], total: 1, nextPageToken: nil)
        }
    }

    @Test("A slow query's response neither replaces nor is cached as the query selected after it")
    func staleQueryResponseIsDropped() async {
        let fetcher = GatedFetcher(slowRepo: "o/slow")
        let viewModel = GitHubViewModel(credentialStore: MockCredentialStore(), cache: QueryResultCache(),
                                        fetchPage: { try await fetcher.fetch($0) }, resolveIdentity: { _ in nil })
        let slow = SavedGitHubQuery(name: "Slow", repoPath: "o/slow", involvement: .any)
        let fast = SavedGitHubQuery(name: "Fast", repoPath: "o/fast", involvement: .any)

        let slowRun = Task {
            await viewModel.applySavedQuery(slow)
            await viewModel.executeQuery()
        }
        for _ in 0..<1_000 where fetcher.pending == nil { await Task.yield() }
        #expect(fetcher.pending != nil)

        #expect(await viewModel.applySavedQuery(fast) == false)
        await viewModel.executeQuery()
        #expect(viewModel.results.map(\.repoPath) == ["o/fast"])

        fetcher.pending?.resume()
        await slowRun.value
        #expect(viewModel.results.map(\.repoPath) == ["o/fast"], "The slow response must not replace the list")
        #expect(!viewModel.isLoading)

        #expect(await viewModel.applySavedQuery(slow) == false, "A superseded response is not cached")
        #expect(await viewModel.applySavedQuery(fast) == true)
        #expect(viewModel.results.map(\.repoPath) == ["o/fast"], "The fast query's cache holds its own rows")
    }

    @Test("Update keeps the stored name and reminder, and takes only the form's fields")
    func updateKeepsStoredMetadata() async {
        let viewModel = GitHubViewModel(credentialStore: MockCredentialStore(), cache: QueryResultCache(),
                                        resolveIdentity: { _ in nil })
        let original = SavedGitHubQuery(name: "Old name", repoPath: "o/r", involvement: .any)
        await viewModel.applySavedQuery(original)
        var stored = original
        stored.name = "Renamed in the sidebar"
        stored.reminderEnabled = true
        viewModel.timeValue = 9

        let updated = viewModel.buildUpdatedSavedQuery(base: stored)
        #expect(updated?.name == "Renamed in the sidebar")
        #expect(updated?.reminderEnabled == true)
        #expect(updated?.timeValue == 9)
        #expect(viewModel.buildUpdatedSavedQuery(base: SavedGitHubQuery(name: "Other"))?.name == "Old name",
                "A base for another query is ignored")
    }
}

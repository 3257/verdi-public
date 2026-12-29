import Testing
import Foundation
@testable import Verdi

// MARK: - Test Helpers

/// Creates a GitHubViewModel with MockCredentialStore to avoid keychain prompts during tests
@MainActor
private func createGitHubViewModel() -> GitHubViewModel {
    GitHubViewModel(credentialStore: MockCredentialStore())
}

/// Unit tests for SavedGitHubQuery model
@Suite("Saved GitHub Query Tests")
struct SavedGitHubQueryTests {

    // MARK: - Basic Properties Tests

    @Test("SavedGitHubQuery has unique ID")
    func savedQueryHasUniqueId() {
        let query1 = SavedGitHubQuery(name: "Query 1")
        let query2 = SavedGitHubQuery(name: "Query 2")

        #expect(query1.id != query2.id)
    }

    @Test("SavedGitHubQuery default icon is arrow.triangle.pull")
    func savedQueryDefaultIcon() {
        let query = SavedGitHubQuery(name: "Test")

        #expect(query.icon == "arrow.triangle.pull")
    }

    @Test("SavedGitHubQuery default states is empty (All)")
    func savedQueryDefaultState() {
        let query = SavedGitHubQuery(name: "Test")

        #expect(query.states.isEmpty)
        #expect(query.state == .all)  // Deprecated computed property fallback
    }

    @Test("SavedGitHubQuery default time range is 2 weeks")
    func savedQueryDefaultTimeRange() {
        let query = SavedGitHubQuery(name: "Test")

        #expect(query.timeValue == 2)
        #expect(query.timeUnit == "weeks")
    }

    @Test("SavedGitHubQuery defaults to any requested team")
    func savedQueryDefaultTeamFilter() {
        #expect(SavedGitHubQuery(name: "Test").requestedTeamPaths.isEmpty)
    }

    // MARK: - Codable Tests

    @Test("SavedGitHubQuery encodes and decodes correctly")
    func savedQueryEncodesDecodes() throws {
        let original = SavedGitHubQuery(
            name: "Test Query",
            icon: "star",
            repoPath: "example-org/sample-ios",
            ticketPrefix: "MEDIA",
            states: [.open],
            timeValue: 7,
            timeUnit: "days",
            requestedTeamPaths: ["example-org-next/ios-reviewers"]
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(SavedGitHubQuery.self, from: data)

        #expect(decoded.id == original.id)
        #expect(decoded.name == original.name)
        #expect(decoded.icon == original.icon)
        #expect(decoded.repoPath == original.repoPath)
        #expect(decoded.ticketPrefix == original.ticketPrefix)
        #expect(decoded.requestedTeamPaths == original.requestedTeamPaths)
        #expect(decoded.state == original.state)
        #expect(decoded.timeValue == original.timeValue)
        #expect(decoded.timeUnit == original.timeUnit)
    }

    @Test("Custom SF Symbol and accessibility label persist")
    func customIconAndLabelRoundTrip() throws {
        let original = SavedGitHubQuery(
            name: "Swift packages",
            icon: "shippingbox.fill",
            iconAccessibilityLabel: "Swift package box",
            repoPath: "owner/repo"
        )

        let decoded = try JSONDecoder().decode(SavedGitHubQuery.self, from: JSONEncoder().encode(original))

        #expect(decoded.icon == "shippingbox.fill")
        #expect(decoded.iconAccessibilityLabel == "Swift package box")
        #expect(decoded.resolvedIconAccessibilityLabel == "Swift package box")
    }

    @Test("Older saved queries without an icon label still decode")
    func missingIconLabelRemainsCompatible() throws {
        let original = SavedGitHubQuery(name: "Legacy", icon: "arrow.triangle.pull")
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        object.removeValue(forKey: "iconAccessibilityLabel")
        let legacyData = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(SavedGitHubQuery.self, from: legacyData)

        #expect(decoded.iconAccessibilityLabel == nil)
        #expect(decoded.resolvedIconAccessibilityLabel == "Pull request")
    }

    // MARK: - Query State Tests

    @Test("All query states map to ParsedQuery states correctly")
    func queryStatesMappingCorrect() {
        #expect(SavedGitHubQuery.QueryState.all.toQueryState == .all)
        #expect(SavedGitHubQuery.QueryState.merged.toQueryState == .merged)
        #expect(SavedGitHubQuery.QueryState.open.toQueryState == .open)
        #expect(SavedGitHubQuery.QueryState.closed.toQueryState == .closed)
    }

    // MARK: - Browser URL Tests

    @Test("Build browser URL for merged PRs")
    func buildBrowserURLMerged() {
        let query = SavedGitHubQuery(
            name: "Merged PRs",
            repoPath: "example-org/sample-ios",
            states: [.merged],
            timeValue: 1,
            timeUnit: "weeks"
        )

        let url = query.buildBrowserURL()

        #expect(url != nil)
        #expect(url?.absoluteString.contains("is:merged") == true)
    }

    @Test("Build browser URL with ticket prefix")
    func buildBrowserURLWithTicketPrefix() {
        let query = SavedGitHubQuery(
            name: "MEDIA PRs",
            repoPath: "example-org/sample-ios",
            ticketPrefix: "MEDIA",
            states: [.merged],
            timeValue: 1,
            timeUnit: "weeks"
        )

        let url = query.buildBrowserURL()

        #expect(url != nil)
        #expect(url?.absoluteString.contains("MEDIA") == true)
    }

    // MARK: - toParsedQuery Tests

    @Test("toParsedQuery converts correctly")
    func toParsedQueryConvertsCorrectly() {
        let query = SavedGitHubQuery(
            name: "Test Query",
            repoPath: "example-org/sample-ios",
            ticketPrefix: "MEDIA",
            states: [.merged],
            timeValue: 2,
            timeUnit: "weeks"
        )

        let parsed = query.toParsedQuery()

        #expect(parsed.source == .github)
        #expect(parsed.ticketPrefix == "MEDIA")
        #expect(parsed.state == .merged)
        #expect(parsed.purpose == "Test Query")
    }

    // MARK: - Available Icons Tests

    @Test("Available icons list is not empty")
    func availableIconsNotEmpty() {
        #expect(!SavedGitHubQuery.availableIcons.isEmpty)
    }

    @Test("Available icons contains default icon")
    func availableIconsContainsDefault() {
        #expect(SavedGitHubQuery.availableIcons.contains("arrow.triangle.pull"))
    }

    @Test("Available icons are a curated, named set grouped by development category")
    func availableIconsAreCuratedAndAccessible() {
        let options = SavedGitHubQuery.iconOptions
        #expect(options.count == 14)
        #expect(Set(options.map(\.symbol)).count == options.count)
        #expect(options.allSatisfy { !$0.name.isEmpty })
        #expect(Set(options.map(\.category)) == Set(SavedGitHubQuery.IconCategory.allCases))
        #expect(options.contains { $0.category == .apple && $0.name == "iPhone" })
        #expect(options.contains { $0.category == .mobile && $0.name.contains("Android") })
        #expect(options.contains { $0.category == .languages && $0.name == "Java" })
    }

    // MARK: - Reminder Properties Tests

    @Test("SavedGitHubQuery reminder defaults to disabled")
    func savedQueryReminderDefaultsDisabled() {
        let query = SavedGitHubQuery(name: "Test")

        #expect(query.reminderEnabled == false)
        #expect(query.reminderTime == nil)
        #expect(query.reminderWeekday == nil)
    }

    @Test("SavedGitHubQuery reminder can be enabled with daily schedule")
    func savedQueryReminderDailySchedule() {
        let reminderTime = Date()
        let query = SavedGitHubQuery(
            name: "Test",
            reminderEnabled: true,
            reminderTime: reminderTime,
            reminderWeekday: nil
        )

        #expect(query.reminderEnabled == true)
        #expect(query.reminderTime == reminderTime)
        #expect(query.reminderWeekday == nil)
    }

    @Test("SavedGitHubQuery reminder can have weekly schedule")
    func savedQueryReminderWeeklySchedule() {
        let reminderTime = Date()
        let query = SavedGitHubQuery(
            name: "Test",
            reminderEnabled: true,
            reminderTime: reminderTime,
            reminderWeekday: 2  // Monday
        )

        #expect(query.reminderEnabled == true)
        #expect(query.reminderTime == reminderTime)
        #expect(query.reminderWeekday == 2)
    }

    @Test("SavedGitHubQuery reminder encodes and decodes correctly")
    func savedQueryReminderEncodesDecodes() throws {
        let reminderTime = Date()
        let original = SavedGitHubQuery(
            name: "Reminder Query",
            reminderEnabled: true,
            reminderTime: reminderTime,
            reminderWeekday: 5  // Thursday
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(SavedGitHubQuery.self, from: data)

        #expect(decoded.reminderEnabled == true)
        #expect(decoded.reminderWeekday == 5)
        #expect(decoded.reminderTime != nil)
    }

    @Test("SavedGitHubQuery reminder disabled encodes and decodes correctly")
    func savedQueryReminderDisabledEncodesDecodes() throws {
        let original = SavedGitHubQuery(
            name: "No Reminder Query",
            reminderEnabled: false,
            reminderTime: nil,
            reminderWeekday: nil
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(SavedGitHubQuery.self, from: data)

        #expect(decoded.reminderEnabled == false)
        #expect(decoded.reminderTime == nil)
        #expect(decoded.reminderWeekday == nil)
    }

    // MARK: - StructuredFields Tests

    @Test("StructuredFields equality with same values")
    func structuredFieldsEqualitySameValues() {
        let fields1 = SavedGitHubQuery.StructuredFields(
            repoPath: "example-org/sample-ios",
            ticketPrefix: "MEDIA",
            states: [.merged],
            timeValue: 2,
            timeUnit: "weeks"
        )
        let fields2 = SavedGitHubQuery.StructuredFields(
            repoPath: "example-org/sample-ios",
            ticketPrefix: "MEDIA",
            states: [.merged],
            timeValue: 2,
            timeUnit: "weeks"
        )

        #expect(fields1 == fields2)
    }

    @Test("StructuredFields inequality with different repo")
    func structuredFieldsInequalityDifferentRepo() {
        let fields1 = SavedGitHubQuery.StructuredFields(
            repoPath: "example-org/sample-ios",
            ticketPrefix: "MEDIA",
            states: [.merged],
            timeValue: 2,
            timeUnit: "weeks"
        )
        let fields2 = SavedGitHubQuery.StructuredFields(
            repoPath: "example-org/sample-android",
            ticketPrefix: "MEDIA",
            states: [.merged],
            timeValue: 2,
            timeUnit: "weeks"
        )

        #expect(fields1 != fields2)
    }

    @Test("StructuredFields inequality with different state")
    func structuredFieldsInequalityDifferentState() {
        let fields1 = SavedGitHubQuery.StructuredFields(
            repoPath: "example-org/sample-ios",
            ticketPrefix: "MEDIA",
            states: [.merged],
            timeValue: 2,
            timeUnit: "weeks"
        )
        let fields2 = SavedGitHubQuery.StructuredFields(
            repoPath: "example-org/sample-ios",
            ticketPrefix: "MEDIA",
            states: [.open],
            timeValue: 2,
            timeUnit: "weeks"
        )

        #expect(fields1 != fields2)
    }

    @Test("StructuredFields inequality with different timeValue")
    func structuredFieldsInequalityDifferentTimeValue() {
        let fields1 = SavedGitHubQuery.StructuredFields(
            repoPath: "example-org/sample-ios",
            ticketPrefix: "MEDIA",
            states: [.merged],
            timeValue: 2,
            timeUnit: "weeks"
        )
        let fields2 = SavedGitHubQuery.StructuredFields(
            repoPath: "example-org/sample-ios",
            ticketPrefix: "MEDIA",
            states: [.merged],
            timeValue: 4,
            timeUnit: "weeks"
        )

        #expect(fields1 != fields2)
    }

    // MARK: - QueryState.from() Tests

    @Test("QueryState.from converts all ParsedQuery states correctly")
    func queryStateFromConvertsCorrectly() {
        #expect(SavedGitHubQuery.QueryState.from(.all) == .all)
        #expect(SavedGitHubQuery.QueryState.from(.merged) == .merged)
        #expect(SavedGitHubQuery.QueryState.from(.open) == .open)
        #expect(SavedGitHubQuery.QueryState.from(.closed) == .closed)
    }

    @Test("QueryState round-trip conversion is lossless")
    func queryStateRoundTripLossless() {
        let states: [SavedGitHubQuery.QueryState] = [.all, .merged, .open, .closed]

        for state in states {
            let converted = SavedGitHubQuery.QueryState.from(state.toQueryState)
            #expect(converted == state)
        }
    }

    // MARK: - Multi-Select State Tests

    @Test("Build browser URL with empty states produces no state filter")
    func buildBrowserURLWithEmptyStates() {
        let query = SavedGitHubQuery(
            name: "All States",
            repoPath: "example-org/sample-ios",
            states: [],  // Empty = All
            timeValue: 1,
            timeUnit: "weeks"
        )

        let url = query.buildBrowserURL()

        #expect(url != nil)
        #expect(!url!.absoluteString.contains("is:merged"))
        #expect(!url!.absoluteString.contains("is:open"))
        #expect(!url!.absoluteString.contains("is:closed"))
        // URL encodes >= as %3E=
        #expect(url!.absoluteString.contains("created:%3E=") || url!.absoluteString.contains("created:>="))
    }

    @Test("Build browser URL with single state works as before")
    func buildBrowserURLWithSingleState() {
        let query = SavedGitHubQuery(
            name: "Single State",
            repoPath: "example-org/sample-ios",
            states: [.merged],
            timeValue: 1,
            timeUnit: "weeks"
        )

        let url = query.buildBrowserURL()

        #expect(url != nil)
        #expect(url!.absoluteString.contains("is:merged"))
        // URL encodes >= as %3E=
        #expect(url!.absoluteString.contains("merged:%3E=") || url!.absoluteString.contains("merged:>="))
    }

    @Test("Build browser URL with multiple states uses first state")
    func buildBrowserURLWithMultipleStates() {
        // GitHub doesn't support OR for is: filters, so we use the first state (sorted)
        let query = SavedGitHubQuery(
            name: "Multiple States",
            repoPath: "example-org/sample-ios",
            states: [.open, .closed, .merged],  // Sorted: closed, merged, open
            timeValue: 1,
            timeUnit: "weeks"
        )

        let url = query.buildBrowserURL()

        #expect(url != nil)
        // Should use first state alphabetically: "Closed"
        #expect(url!.absoluteString.contains("is:closed"))
        // URL encodes >= as %3E=
        #expect(url!.absoluteString.contains("closed:%3E=") || url!.absoluteString.contains("closed:>="))
    }

    @Test("toParsedQuery with empty states converts to .all")
    func toParsedQueryWithEmptyStates() {
        let query = SavedGitHubQuery(
            name: "All States Query",
            repoPath: "example-org/sample-ios",
            states: [],
            timeValue: 1,
            timeUnit: "weeks"
        )

        let parsed = query.toParsedQuery()

        #expect(parsed.state == .all)
        #expect(parsed.source == .github)
    }

    @Test("toParsedQuery with single state converts correctly")
    func toParsedQueryWithSingleState() {
        let query = SavedGitHubQuery(
            name: "Single State Query",
            repoPath: "example-org/sample-ios",
            states: [.open],
            timeValue: 1,
            timeUnit: "weeks"
        )

        let parsed = query.toParsedQuery()

        #expect(parsed.state == .open)
    }

    @Test("toParsedQuery with multiple states fetches all and keeps the chosen ones")
    func toParsedQueryWithMultipleStates() {
        // ParsedQuery only supports single state, so we use first (sorted)
        let query = SavedGitHubQuery(
            name: "Multiple States Query",
            repoPath: "example-org/sample-ios",
            states: [.open, .merged],  // Sorted: merged, open
            timeValue: 1,
            timeUnit: "weeks"
        )

        let parsed = query.toParsedQuery()

        // Fetches every state and keeps the chosen two; the first state alone dropped the open PRs
        #expect(parsed.state == .all)
        #expect(parsed.states == [.open, .merged])
    }

    @Test("Migration from old state format to new states format")
    func migrationFromOldStateFormat() throws {
        // Simulate old format with single state property
        // Use numeric timestamps (seconds since 1970) for dates
        let oldFormatJSON = """
        {
            "id": "00000000-0000-0000-0000-000000000000",
            "name": "Old Query",
            "icon": "arrow.triangle.pull",
            "repoPath": "owner/repo",
            "state": "Merged",
            "timeValue": 2,
            "timeUnit": "weeks",
            "createdAt": 1704067200,
            "updatedAt": 1704067200,
            "reminderEnabled": false
        }
        """

        let data = oldFormatJSON.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(SavedGitHubQuery.self, from: data)

        #expect(decoded.states == [.merged])
        #expect(decoded.name == "Old Query")
    }

    @Test("Migration from old state format with All converts to empty set")
    func migrationFromOldStateAllConvertsToEmptySet() throws {
        // Old format with state = "All" should convert to empty states set
        // Use numeric timestamps (seconds since 1970) for dates
        let oldFormatJSON = """
        {
            "id": "00000000-0000-0000-0000-000000000000",
            "name": "All States Query",
            "icon": "arrow.triangle.pull",
            "repoPath": "owner/repo",
            "state": "All",
            "timeValue": 1,
            "timeUnit": "weeks",
            "createdAt": 1704067200,
            "updatedAt": 1704067200,
            "reminderEnabled": false
        }
        """

        let data = oldFormatJSON.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(SavedGitHubQuery.self, from: data)

        #expect(decoded.states.isEmpty)
        #expect(decoded.state == .all)  // Computed property should return .all
    }

    @Test("Migration with missing state property defaults to empty set")
    func migrationMissingStateDefaultsToEmptySet() throws {
        // Very old format with no state property at all
        // Use numeric timestamps (seconds since 1970) for dates
        let oldFormatJSON = """
        {
            "id": "00000000-0000-0000-0000-000000000000",
            "name": "Legacy Query",
            "icon": "arrow.triangle.pull",
            "repoPath": "owner/repo",
            "timeValue": 1,
            "timeUnit": "weeks",
            "createdAt": 1704067200,
            "updatedAt": 1704067200,
            "reminderEnabled": false
        }
        """

        let data = oldFormatJSON.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(SavedGitHubQuery.self, from: data)

        #expect(decoded.states.isEmpty)
        #expect(decoded.state == .all)
    }

    @Test("New format encodes states, not state")
    func newFormatEncodesStates() throws {
        let query = SavedGitHubQuery(
            name: "New Format",
            repoPath: "owner/repo",
            states: [.merged, .open]
        )

        let data = try JSONEncoder().encode(query)
        let jsonString = String(data: data, encoding: .utf8)!

        // Should encode "states" array, not old "state" string
        #expect(jsonString.contains("\"states\""))
        #expect(!jsonString.contains("\"state\":\""))
    }

    @Test("Deprecated state property getter with empty states returns all")
    func deprecatedStatePropertyGetterEmptyStates() {
        let query = SavedGitHubQuery(
            name: "Test",
            states: []
        )

        #expect(query.state == .all)
    }

    @Test("Deprecated state property getter with single state returns that state")
    func deprecatedStatePropertyGetterSingleState() {
        let query = SavedGitHubQuery(
            name: "Test",
            states: [.merged]
        )

        #expect(query.state == .merged)
    }

    @Test("Deprecated state property getter with multiple states returns all")
    func deprecatedStatePropertyGetterMultipleStates() {
        let query = SavedGitHubQuery(
            name: "Test",
            states: [.merged, .open]
        )

        #expect(query.state == .all)
    }

    @Test("Deprecated state property setter with all converts to empty set")
    func deprecatedStatePropertySetterAll() {
        var query = SavedGitHubQuery(name: "Test")
        query.state = .all

        #expect(query.states.isEmpty)
    }

    @Test("Deprecated state property setter with specific state converts to single-item set")
    func deprecatedStatePropertySetterSpecificState() {
        var query = SavedGitHubQuery(name: "Test")
        query.state = .merged

        #expect(query.states == [.merged])
    }
}

// MARK: - GitHub ViewModel Modification Tracking Tests

@Suite("GitHub ViewModel Modification Tracking Tests")
@MainActor
struct GitHubViewModelModificationTests {

    @Test("ViewModel isModifiedFromSaved is false when no active query")
    func noActiveQueryNotModified() {
        let viewModel = createGitHubViewModel()

        #expect(viewModel.isModifiedFromSaved == false)
    }

    @Test("ViewModel isModifiedFromSaved is false immediately after applying query")
    func applyQueryNotModified() async {
        let viewModel = createGitHubViewModel()
        let query = SavedGitHubQuery(
            name: "Test",
            repoPath: "example-org/sample-ios",
            ticketPrefix: "MEDIA",
            states: [.merged],
            timeValue: 2,
            timeUnit: "weeks"
        )

        await viewModel.applySavedQuery(query)

        #expect(viewModel.isModifiedFromSaved == false)
    }

    @Test("ViewModel isModifiedFromSaved is true after changing repo")
    func changeRepoIsModified() async {
        let viewModel = createGitHubViewModel()
        let query = SavedGitHubQuery(
            name: "Test",
            repoPath: "example-org/sample-ios",
            ticketPrefix: "MEDIA",
            states: [.merged],
            timeValue: 2,
            timeUnit: "weeks"
        )

        await viewModel.applySavedQuery(query)
        viewModel.selectedRepoPath = "example-org/sample-android"

        #expect(viewModel.isModifiedFromSaved == true)
    }

    @Test("ViewModel isModifiedFromSaved is true after changing state")
    func changeStateIsModified() async {
        let viewModel = createGitHubViewModel()
        let query = SavedGitHubQuery(
            name: "Test",
            repoPath: "example-org/sample-ios",
            states: [.merged],
            timeValue: 2,
            timeUnit: "weeks"
        )

        await viewModel.applySavedQuery(query)
        viewModel.prState = .open

        #expect(viewModel.isModifiedFromSaved == true)
    }

    @Test("ViewModel isModifiedFromSaved is true after changing timeValue")
    func changeTimeValueIsModified() async {
        let viewModel = createGitHubViewModel()
        let query = SavedGitHubQuery(
            name: "Test",
            repoPath: "example-org/sample-ios",
            states: [.merged],
            timeValue: 2,
            timeUnit: "weeks"
        )

        await viewModel.applySavedQuery(query)
        viewModel.timeValue = 4

        #expect(viewModel.isModifiedFromSaved == true)
    }

    @Test("ViewModel clearActiveSavedQuery clears active query")
    func clearActiveQueryWorks() async {
        let viewModel = createGitHubViewModel()
        let query = SavedGitHubQuery(name: "Test")

        await viewModel.applySavedQuery(query)
        #expect(viewModel.activeSavedQuery != nil)

        viewModel.clearActiveSavedQuery()
        #expect(viewModel.activeSavedQuery == nil)
        #expect(viewModel.isModifiedFromSaved == false)
    }

    @Test("ViewModel buildUpdatedSavedQuery returns nil when no active query")
    func buildUpdatedReturnsNilWhenNoActive() {
        let viewModel = createGitHubViewModel()

        let updated = viewModel.buildUpdatedSavedQuery()

        #expect(updated == nil)
    }

    @Test("ViewModel buildUpdatedSavedQuery returns query with updated values")
    func buildUpdatedReturnsQueryWithUpdatedValues() async {
        let viewModel = createGitHubViewModel()
        let query = SavedGitHubQuery(
            name: "Test",
            repoPath: "example-org/sample-ios",
            ticketPrefix: "MEDIA",
            states: [.merged],
            timeValue: 2,
            timeUnit: "weeks"
        )

        await viewModel.applySavedQuery(query)
        viewModel.selectedRepoPath = "example-org/sample-android"
        viewModel.prState = .open
        viewModel.timeValue = 4

        let updated = viewModel.buildUpdatedSavedQuery()

        #expect(updated != nil)
        #expect(updated?.repoPath == "example-org/sample-android")
        #expect(updated?.states == [.open])
        #expect(updated?.timeValue == 4)
        #expect(updated?.id == query.id)  // Same ID
    }

    @Test("ViewModel tracks and updates requested teams")
    func requestedTeamsAreTracked() async {
        let viewModel = createGitHubViewModel()
        let query = SavedGitHubQuery(name: "Team", requestedTeamPaths: ["example/ios"])

        await viewModel.applySavedQuery(query)
        #expect(viewModel.requestedTeamPaths == ["example/ios"])
        #expect(viewModel.isModifiedFromSaved == false)

        viewModel.requestedTeamPaths = ["example/android"]
        #expect(viewModel.isModifiedFromSaved == true)
        #expect(viewModel.buildUpdatedSavedQuery()?.requestedTeamPaths == ["example/android"])
    }
}

@Suite("GitHub Team Review Filter Tests")
struct GitHubTeamReviewFilterTests {
    private func item(reviewRequests: [String]) -> WorkItem {
        item("#1", reviewRequests: reviewRequests)
    }

    private func item(_ id: String, reviewRequests: [String]) -> WorkItem {
        var item = WorkItem(
            id: id,
            title: "A pull request",
            source: .github,
            author: "author",
            createdAt: Date(),
            url: URL(string: "https://github.com/example/repo/pull/\(id.dropFirst())")!,
            status: "open",
            description: nil
        )
        item.reviewRequests = reviewRequests
        return item
    }

    @Test("Matches full team paths and slug-only GitHub responses")
    func matchesGitHubTeamFormats() {
        let selected: Set<String> = ["example/ios-reviewers"]

        #expect(GitHubTeamReviewFilter.matches("example/ios-reviewers", requestedTeamPaths: selected))
        #expect(GitHubTeamReviewFilter.matches("ios-reviewers", requestedTeamPaths: selected))
        #expect(!GitHubTeamReviewFilter.matches("android-reviewers", requestedTeamPaths: selected))
    }

    @Test("Same-named teams in two organisations stay distinct when both are selected")
    func sameNamedTeamsAcrossOrganisations() {
        let both: Set<String> = ["org-a/reviewers", "org-b/reviewers"]

        // Either selected organisation's team matches a PR that requests it...
        #expect(GitHubTeamReviewFilter.matches("org-a/reviewers", requestedTeamPaths: both))
        #expect(GitHubTeamReviewFilter.matches("org-b/reviewers", requestedTeamPaths: both))
        // ...and GitHub's slug-only form matches while the slug is ambiguous between the two.
        #expect(GitHubTeamReviewFilter.matches("reviewers", requestedTeamPaths: both))
        // A third organisation's same-named team was not selected and must not match.
        #expect(!GitHubTeamReviewFilter.matches("org-c/reviewers", requestedTeamPaths: both))
        #expect(!GitHubTeamReviewFilter.matches("org-c/reviewers", requestedTeamPaths: ["org-a/reviewers"]))
        // A legacy bare-slug selection still matches a prefixed request with that slug.
        #expect(GitHubTeamReviewFilter.matches("org-c/reviewers", requestedTeamPaths: ["reviewers"]))
    }

    @Test("Filtering keeps only the selected organisation's same-named team")
    func filteringSameNamedTeams() {
        let items = [
            item("#1", reviewRequests: ["org-a/reviewers"]),
            item("#2", reviewRequests: ["org-b/reviewers"]),
            item("#3", reviewRequests: ["org-c/reviewers"])
        ]

        #expect(GitHubTeamReviewFilter.filter(items, requestedTeamPaths: ["org-a/reviewers"]).map(\.id) == ["#1"])
        #expect(GitHubTeamReviewFilter.filter(items, requestedTeamPaths: ["org-a/reviewers", "org-b/reviewers"]).map(\.id) == ["#1", "#2"])
    }

    @Test("Empty selection passes all PRs; selected teams narrow results")
    func filtersItems() {
        let ios = item(reviewRequests: ["ios-reviewers"])
        let android = item(reviewRequests: ["example/android-reviewers"])
        let items = [ios, android]

        #expect(GitHubTeamReviewFilter.filter(items, requestedTeamPaths: []).count == 2)
        #expect(GitHubTeamReviewFilter.filter(items, requestedTeamPaths: ["example/ios-reviewers"]) == [ios])
    }
}

@Suite("Team filter labels")
struct TeamFilterLabelTests {
    private let teams = [
        GitHubTeam(organization: "org-a", slug: "reviewers", name: "Reviewers"),
        GitHubTeam(organization: "org-b", slug: "reviewers", name: "Reviewers"),
        GitHubTeam(organization: "org-a", slug: "ios", name: "iOS"),
    ]

    @Test("A unique team name is shown as-is")
    func uniqueNameStaysShort() {
        #expect(TeamFilterLabel.label(for: "org-a/ios", in: teams) == "iOS")
    }

    @Test("Same-named teams in two organisations are qualified so rows stay distinct")
    func duplicateNamesAreQualified() {
        let a = TeamFilterLabel.label(for: "org-a/reviewers", in: teams)
        let b = TeamFilterLabel.label(for: "org-b/reviewers", in: teams)
        #expect(a == "Reviewers (org-a)")
        #expect(b == "Reviewers (org-b)")
        #expect(a != b)
    }

    @Test("An unknown team path falls back to its slug")
    func unknownFallsBackToSlug() {
        #expect(TeamFilterLabel.label(for: "org-z/ghosts", in: teams) == "ghosts")
    }
}

@Suite("Two or more PR states")
struct MultipleStateQueryTests {
    private func item(_ id: String, status: String) -> WorkItem {
        WorkItem(id: id, title: "PR \(id)", source: .github, author: "author", createdAt: Date(),
                 url: URL(string: "https://github.com/example/repo/pull/\(id.dropFirst())")!,
                 status: status, description: nil)
    }

    @Test("A saved query with Open and Merged fetches all states and keeps only those two")
    func savedQueryKeepsChosenStates() {
        var query = SavedGitHubQuery(name: "Open and merged")
        query.states = [.open, .merged]
        let parsed = query.toParsedQuery()
        #expect(parsed.state == .all, "the first state alone (Merged) used to be fetched")
        #expect(parsed.states == [.open, .merged])

        let items = [item("#1", status: "OPEN"), item("#2", status: "MERGED"), item("#3", status: "CLOSED")]
        let kept = GitHubQueryResultFilter.filter(items, ticketPrefix: nil, involvement: .any,
                                                  requestedTeamPaths: [], identity: nil, states: parsed.states)
        #expect(kept.map(\.id) == ["#1", "#2"])
    }

    @Test("One state is fetched as asked and filters nothing locally")
    func singleStateIsServerSide() {
        var query = SavedGitHubQuery(name: "Merged")
        query.states = [.merged]
        let parsed = query.toParsedQuery()
        #expect(parsed.state == .merged)
        #expect(parsed.states.isEmpty)
    }
}

@Suite("Optional query filter flags")
struct OptionalQueryFilterFlagTests {
    private func item(_ id: String, title: String, requests: [String]) -> WorkItem {
        var item = WorkItem(
            id: id,
            title: title,
            source: .github,
            author: "author",
            createdAt: Date(),
            url: URL(string: "https://github.com/example/repo/pull/\(id.dropFirst())")!,
            status: "open",
            description: nil
        )
        item.reviewRequests = requests
        return item
    }

    @Test("Turning an optional filter off ignores it but keeps the saved values")
    func disabledFiltersAreIgnoredAndRestored() {
        let items = [
            item("#1", title: "[APP-1] Fix reader", requests: ["org/ios-reviewers"]),
            item("#2", title: "[MEDIA-2] Update player", requests: ["org/android-reviewers"])
        ]
        let savedTeams: Set<String> = ["org/ios-reviewers"]

        // Hiding both filters resolves to "no constraint" while the saved values are untouched.
        let off = GitHubQueryResultFilter.effectiveOptionalFilters(
            ticketPrefix: "APP", requestedTeamPaths: savedTeams, prefixEnabled: false, teamsEnabled: false
        )
        #expect(off.ticketPrefix == nil)
        #expect(off.requestedTeamPaths.isEmpty)
        #expect(GitHubQueryResultFilter.filter(items, ticketPrefix: off.ticketPrefix, involvement: .any,
                                               requestedTeamPaths: off.requestedTeamPaths, identity: nil).count == 2)

        // Re-enabling returns the exact saved constraint, so the same rows narrow again.
        let on = GitHubQueryResultFilter.effectiveOptionalFilters(
            ticketPrefix: "APP", requestedTeamPaths: savedTeams, prefixEnabled: true, teamsEnabled: true
        )
        #expect(on.ticketPrefix == "APP")
        #expect(on.requestedTeamPaths == savedTeams)
        #expect(GitHubQueryResultFilter.filter(items, ticketPrefix: on.ticketPrefix, involvement: .any,
                                               requestedTeamPaths: on.requestedTeamPaths, identity: nil).map(\.id) == ["#1"])
    }
}

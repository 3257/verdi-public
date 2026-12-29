import Testing
import Foundation
@testable import Verdi

/// Unit tests for SavedQuery unified type
@Suite("Saved Query Unified Tests")
struct SavedQueryTests {

    // MARK: - Type Detection Tests

    @Test("isGitHub returns true for GitHub queries")
    func isGitHubReturnsTrueForGitHub() {
        let gitHubQuery = SavedGitHubQuery(name: "Test")
        let query = SavedQuery.github(gitHubQuery)

        #expect(query.isGitHub == true)
    }

    // MARK: - Property Access Tests

    @Test("Name property returns underlying query name")
    func namePropertyReturnsUnderlyingName() {
        let gitHubQuery = SavedGitHubQuery(name: "GitHub Test")

        let github = SavedQuery.github(gitHubQuery)

        #expect(github.name == "GitHub Test")
    }

    @Test("Icon property returns underlying query icon")
    func iconPropertyReturnsUnderlyingIcon() {
        let gitHubQuery = SavedGitHubQuery(name: "Test", icon: "bolt")

        let github = SavedQuery.github(gitHubQuery)

        #expect(github.icon == "bolt")
    }

    @Test("ID property returns underlying query ID")
    func idPropertyReturnsUnderlyingId() {
        let gitHubQuery = SavedGitHubQuery(name: "Test")

        let github = SavedQuery.github(gitHubQuery)

        #expect(github.id == gitHubQuery.id)
    }

    // MARK: - Source Icon Tests

    @Test("Source icon for GitHub is arrow.triangle.pull")
    func sourceIconForGitHub() {
        let query = SavedQuery.github(SavedGitHubQuery(name: "Test"))
        #expect(query.sourceIcon == "arrow.triangle.pull")
    }

    // MARK: - Source Type Name Tests

    @Test("Source type name for GitHub is GitHub")
    func sourceTypeNameForGitHub() {
        let query = SavedQuery.github(SavedGitHubQuery(name: "Test"))
        #expect(query.sourceTypeName == "GitHub")
    }

    // MARK: - Underlying Query Access Tests

    @Test("gitHubQuery returns underlying GitHub query")
    func gitHubQueryReturnsUnderlying() {
        let original = SavedGitHubQuery(name: "Test")
        let query = SavedQuery.github(original)

        #expect(query.gitHubQuery?.id == original.id)
    }

    // MARK: - Reminder Properties Tests

    @Test("reminderEnabled returns false for GitHub query without reminder")
    func reminderEnabledFalseForGitHubWithoutReminder() {
        let gitHubQuery = SavedGitHubQuery(name: "Test", reminderEnabled: false)
        let query = SavedQuery.github(gitHubQuery)

        #expect(query.reminderEnabled == false)
    }

    @Test("reminderEnabled returns true for GitHub query with reminder")
    func reminderEnabledTrueForGitHubWithReminder() {
        let gitHubQuery = SavedGitHubQuery(
            name: "Test",
            reminderEnabled: true,
            reminderTime: Date()
        )
        let query = SavedQuery.github(gitHubQuery)

        #expect(query.reminderEnabled == true)
    }

    @Test("reminderTime returns time from GitHub query")
    func reminderTimeFromGitHubQuery() {
        let time = Date()
        let gitHubQuery = SavedGitHubQuery(
            name: "Test",
            reminderEnabled: true,
            reminderTime: time
        )
        let query = SavedQuery.github(gitHubQuery)

        #expect(query.reminderTime == time)
    }

    @Test("reminderWeekday returns weekday from GitHub query")
    func reminderWeekdayFromGitHubQuery() {
        let gitHubQuery = SavedGitHubQuery(
            name: "Test",
            reminderEnabled: true,
            reminderTime: Date(),
            reminderWeekday: 2
        )
        let query = SavedQuery.github(gitHubQuery)

        #expect(query.reminderWeekday == 2)
    }

    @Test("reminderWeekday returns nil for daily reminders")
    func reminderWeekdayNilForDaily() {
        let gitHubQuery = SavedGitHubQuery(
            name: "Test",
            reminderEnabled: true,
            reminderTime: Date(),
            reminderWeekday: nil
        )
        let query = SavedQuery.github(gitHubQuery)

        #expect(query.reminderWeekday == nil)
    }

    // MARK: - Codable Tests

    @Test("SavedQuery GitHub variant encodes and decodes")
    func savedQueryGitHubEncodesDecodes() throws {
        let gitHubQuery = SavedGitHubQuery(
            name: "GitHub Test",
            reminderEnabled: true,
            reminderTime: Date(),
            reminderWeekday: 5
        )
        let original = SavedQuery.github(gitHubQuery)

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(SavedQuery.self, from: data)

        #expect(decoded.isGitHub == true)
        #expect(decoded.name == "GitHub Test")
        #expect(decoded.reminderEnabled == true)
        #expect(decoded.reminderWeekday == 5)
    }

    // MARK: - Mutating Tests

    @Test("updateName changes query name")
    func updateNameChangesQueryName() {
        let gitHubQuery = SavedGitHubQuery(name: "Original")
        var query = SavedQuery.github(gitHubQuery)

        query.updateName("Updated")

        #expect(query.name == "Updated")
    }

    @Test("updateIcon changes query icon")
    func updateIconChangesQueryIcon() {
        let gitHubQuery = SavedGitHubQuery(name: "Test", icon: "star")
        var query = SavedQuery.github(gitHubQuery)

        query.updateIcon("bolt")

        #expect(query.icon == "bolt")
    }

    // MARK: - Date Property Tests

    @Test("createdAt returns underlying query createdAt")
    func createdAtReturnsUnderlying() {
        let gitHubQuery = SavedGitHubQuery(name: "Test")
        let query = SavedQuery.github(gitHubQuery)

        #expect(query.createdAt == gitHubQuery.createdAt)
    }

    @Test("updatedAt returns underlying query updatedAt")
    func updatedAtReturnsUnderlying() {
        let gitHubQuery = SavedGitHubQuery(name: "Test")
        let query = SavedQuery.github(gitHubQuery)

        #expect(query.updatedAt == gitHubQuery.updatedAt)
    }
}

// MARK: - Selection Identity

@Suite("Saved query selection identity")
struct SavedQuerySelectionIdentityTests {
    @Test("A saved query stays selected after an update stamps a new value")
    func savedQuerySelectionComparesById() {
        let query = SavedGitHubQuery(name: "Query", repoPath: "o/r")
        var edited = query
        edited.name = "Edited"
        edited.updatedAt = query.updatedAt.addingTimeInterval(60)

        let before = SidebarSelection.savedQuery(.github(query))
        let after = SidebarSelection.savedQuery(.github(edited))
        #expect(before == after)
        #expect(before.hashValue == after.hashValue)
        #expect(before != .savedQuery(.github(SavedGitHubQuery(name: "Query", repoPath: "o/r"))))
        #expect(before != .reviewedPRs)
    }

    @Test("Only a change other than the timestamp counts as an edit")
    func timestampInsensitiveComparison() {
        let query = SavedGitHubQuery(name: "Query", repoPath: "o/r")
        var restamped = query
        restamped.updatedAt = query.updatedAt.addingTimeInterval(5)
        #expect(!SavedGitHubQuery.differsIgnoringTimestamp(restamped, query))
        restamped.timeValue = 7
        #expect(SavedGitHubQuery.differsIgnoringTimestamp(restamped, query))
    }

    @Test("A rename keeps the form; a filter change reloads the results")
    func renameDoesNotChangeResults() {
        let query = SavedGitHubQuery(name: "Query", repoPath: "o/r")
        var renamed = query
        renamed.name = "Renamed"
        renamed.reminderEnabled = true
        #expect(!SavedGitHubQuery.changesResults(renamed, comparedTo: query))
        renamed.states = [.merged]
        #expect(SavedGitHubQuery.changesResults(renamed, comparedTo: query))
    }
}

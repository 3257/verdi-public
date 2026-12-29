import Testing
import Foundation
@testable import Verdi

/// Unit tests for SavedQueryStore persistence
@Suite("Saved Query Store Tests", .serialized)
@MainActor
struct SavedQueryStoreTests {
    final class ReminderProbe: QueryReminderScheduling {
        var scheduled: [UUID] = []
        var cancelled: [UUID] = []
        func scheduleQueryReminder(for query: SavedQuery) async throws { scheduled.append(query.id) }
        func cancelQueryReminder(for queryId: UUID) { cancelled.append(queryId) }
    }

    @Test("Reminder updates use the injected service, without a system notification center")
    func injectedReminders() async {
        let reminders = ReminderProbe()
        let store = SavedQueryStore(storage: InMemoryStorage(), reminders: reminders)
        var query = createTestGitHubQuery()
        query.reminderEnabled = true
        store.add(query)
        for _ in 0..<100 where reminders.scheduled.isEmpty { await Task.yield() }
        #expect(reminders.scheduled == [query.id])
        store.delete(query)
        #expect(reminders.cancelled == [query.id])
    }

    // MARK: - In-Memory Mock Storage

    /// A simple in-memory storage provider for testing
    final class InMemoryStorage: StorageProvider, @unchecked Sendable {
        var storedData: Data?

        func load() throws -> Data? {
            storedData
        }

        func save(_ data: Data) throws {
            storedData = data
        }
    }

    // MARK: - Helper to create test store

    /// Creates a store with clean in-memory storage
    private func createTestStore() -> SavedQueryStore {
        SavedQueryStore(storage: InMemoryStorage())
    }

    private func createTestGitHubQuery(name: String = "Test GitHub Query") -> SavedGitHubQuery {
        SavedGitHubQuery(
            name: name,
            repoPath: "owner/repo",
            states: [.merged],
            timeValue: 2,
            timeUnit: "weeks"
        )
    }

    // MARK: - Add Tests

    @Test("Add query to empty store")
    func addQueryToEmptyStore() {
        let store = createTestStore()
        let query = createTestGitHubQuery()

        store.add(query)

        #expect(store.savedQueries.count == 1)
        #expect(store.savedQueries.first?.name == "Test GitHub Query")
    }

    @Test("Add multiple queries")
    func addMultipleQueries() {
        let store = createTestStore()

        store.add(createTestGitHubQuery(name: "Query 1"))
        store.add(createTestGitHubQuery(name: "Query 2"))
        store.add(createTestGitHubQuery(name: "Query 3"))

        #expect(store.savedQueries.count == 3)
        #expect(store.savedQueries.map(\.name) == ["Query 1", "Query 2", "Query 3"])
    }

    // MARK: - Update Tests

    @Test("Update query name")
    func updateQueryName() {
        let store = createTestStore()
        var query = createTestGitHubQuery(name: "Original Name")
        store.add(query)

        query.name = "Updated Name"
        store.update(query)

        #expect(store.savedQueries.first?.name == "Updated Name")
    }

    @Test("Update query icon")
    func updateQueryIcon() {
        let store = createTestStore()
        var query = createTestGitHubQuery()
        store.add(query)

        query.icon = "star.fill"
        store.update(query)

        #expect(store.savedQueries.first?.icon == "star.fill")
    }

    @Test("Update sets updatedAt")
    func updateSetsUpdatedAt() {
        let store = createTestStore()
        var query = createTestGitHubQuery()
        store.add(query)

        let originalUpdatedAt = store.savedQueries.first?.updatedAt

        // Wait a tiny bit to ensure time difference
        Thread.sleep(forTimeInterval: 0.01)

        query.name = "New Name"
        store.update(query)

        let newUpdatedAt = store.savedQueries.first?.updatedAt
        #expect(newUpdatedAt != nil)
        #expect(newUpdatedAt! > originalUpdatedAt!)
    }

    @Test("Update non-existent query does nothing")
    func updateNonExistentQuery() {
        let store = createTestStore()
        store.add(createTestGitHubQuery(name: "Existing"))

        let nonExistent = createTestGitHubQuery(name: "Non-existent")
        store.update(nonExistent)

        #expect(store.savedQueries.count == 1)
        #expect(store.savedQueries.first?.name == "Existing")
    }

    // MARK: - Delete Tests

    @Test("Delete query by reference")
    func deleteQueryByReference() {
        let store = createTestStore()
        let query = createTestGitHubQuery()
        store.add(query)

        store.delete(query)

        #expect(store.savedQueries.isEmpty)
    }

    @Test("Delete one of multiple queries")
    func deleteOneOfMultiple() {
        let store = createTestStore()
        let query1 = createTestGitHubQuery(name: "Query 1")
        let query2 = createTestGitHubQuery(name: "Query 2")
        let query3 = createTestGitHubQuery(name: "Query 3")

        store.add(query1)
        store.add(query2)
        store.add(query3)

        store.delete(query2)

        #expect(store.savedQueries.count == 2)
        #expect(store.savedQueries.map(\.name) == ["Query 1", "Query 3"])
    }

    @Test("Delete at index set")
    func deleteAtIndexSet() {
        let store = createTestStore()
        store.add(createTestGitHubQuery(name: "Query 0"))
        store.add(createTestGitHubQuery(name: "Query 1"))
        store.add(createTestGitHubQuery(name: "Query 2"))

        store.delete(at: IndexSet(integer: 1))

        #expect(store.savedQueries.count == 2)
        #expect(store.savedQueries.map(\.name) == ["Query 0", "Query 2"])
    }

    @Test("Delete multiple at index set")
    func deleteMultipleAtIndexSet() {
        let store = createTestStore()
        store.add(createTestGitHubQuery(name: "Query 0"))
        store.add(createTestGitHubQuery(name: "Query 1"))
        store.add(createTestGitHubQuery(name: "Query 2"))
        store.add(createTestGitHubQuery(name: "Query 3"))

        store.delete(at: IndexSet([0, 2]))

        #expect(store.savedQueries.count == 2)
        #expect(store.savedQueries.map(\.name) == ["Query 1", "Query 3"])
    }

    // MARK: - Move Tests

    @Test("Move query forward")
    func moveQueryForward() {
        let store = createTestStore()
        store.add(createTestGitHubQuery(name: "A"))
        store.add(createTestGitHubQuery(name: "B"))
        store.add(createTestGitHubQuery(name: "C"))

        store.move(from: IndexSet(integer: 0), to: 3)

        #expect(store.savedQueries.map(\.name) == ["B", "C", "A"])
    }

    @Test("Move query backward")
    func moveQueryBackward() {
        let store = createTestStore()
        store.add(createTestGitHubQuery(name: "A"))
        store.add(createTestGitHubQuery(name: "B"))
        store.add(createTestGitHubQuery(name: "C"))

        store.move(from: IndexSet(integer: 2), to: 0)

        #expect(store.savedQueries.map(\.name) == ["C", "A", "B"])
    }

    // MARK: - Lookup Tests

    @Test("Find query by ID")
    func findQueryById() {
        let store = createTestStore()
        let query1 = createTestGitHubQuery(name: "Query 1")
        let query2 = createTestGitHubQuery(name: "Query 2")
        store.add(query1)
        store.add(query2)

        let found = store.query(withId: query2.id)

        #expect(found?.name == "Query 2")
    }

    @Test("Return nil for non-existent ID")
    func returnNilForNonExistentId() {
        let store = createTestStore()
        store.add(createTestGitHubQuery())

        let found = store.query(withId: UUID())

        #expect(found == nil)
    }

    // MARK: - Init Tests

    @Test("New store starts empty")
    func newStoreStartsEmpty() {
        let store = createTestStore()

        #expect(store.savedQueries.isEmpty)
    }

    // MARK: - Persistence Tests

    @Test("Data persists across store instances with same storage")
    func dataPersistsAcrossStoreInstances() {
        let sharedStorage = InMemoryStorage()

        // Create first store and add data
        let store1 = SavedQueryStore(storage: sharedStorage)
        store1.add(createTestGitHubQuery(name: "Persistent Query"))

        // Create second store with same storage
        let store2 = SavedQueryStore(storage: sharedStorage)

        #expect(store2.savedQueries.count == 1)
        #expect(store2.savedQueries.first?.name == "Persistent Query")
    }

    @Test("Reload refreshes data from storage")
    func reloadRefreshesDataFromStorage() {
        let sharedStorage = InMemoryStorage()

        // Create store and add initial data
        let store1 = SavedQueryStore(storage: sharedStorage)
        store1.add(createTestGitHubQuery(name: "Initial Query"))

        // Create second store with same storage - it loads the initial data
        let store2 = SavedQueryStore(storage: sharedStorage)
        #expect(store2.savedQueries.count == 1)

        // Add more data via first store (simulating external changes)
        store1.add(createTestGitHubQuery(name: "New Query"))

        // Store2 still has old data
        #expect(store2.savedQueries.count == 1)

        // After reload, store2 should see the new data
        store2.reload()
        #expect(store2.savedQueries.count == 2)
        #expect(store2.savedQueries.map(\.name).contains("New Query"))
    }

    // MARK: - GitHub Query Tests

    @Test("Add GitHub query to store")
    func addGitHubQueryToStore() {
        let store = createTestStore()
        let query = createTestGitHubQuery()

        store.add(query)

        #expect(store.savedQueries.count == 1)
        #expect(store.savedQueries.first?.name == "Test GitHub Query")
        #expect(store.savedQueries.first?.isGitHub == true)
    }

    @Test("Update GitHub query")
    func updateGitHubQuery() {
        let store = createTestStore()
        var query = createTestGitHubQuery(name: "Original")
        store.add(query)

        query.name = "Updated"
        store.update(query)

        #expect(store.savedQueries.first?.name == "Updated")
    }

    @Test("Delete GitHub query")
    func deleteGitHubQuery() {
        let store = createTestStore()
        let query = createTestGitHubQuery()
        store.add(query)

        store.delete(query)

        #expect(store.savedQueries.isEmpty)
    }

    @Test("Deleting a GitHub query from storage persists across store instances")
    func deleteGitHubQueryPersists() {
        let sharedStorage = InMemoryStorage()

        let store1 = SavedQueryStore(storage: sharedStorage)
        let query = createTestGitHubQuery(name: "To Delete")
        store1.add(query)
        store1.delete(query)

        let store2 = SavedQueryStore(storage: sharedStorage)
        #expect(store2.savedQueries.isEmpty, "The deletion must be written through, not only in memory")
    }

    @Test("Find GitHub query by ID")
    func findGitHubQueryById() {
        let store = createTestStore()
        let query = createTestGitHubQuery(name: "Find Me")
        store.add(query)

        let found = store.query(withId: query.id)

        #expect(found?.name == "Find Me")
        #expect(found?.isGitHub == true)
    }

    @Test("GitHub query persists across store instances")
    func gitHubQueryPersistsAcrossInstances() {
        let sharedStorage = InMemoryStorage()

        let store1 = SavedQueryStore(storage: sharedStorage)
        store1.add(createTestGitHubQuery(name: "Persistent GitHub"))

        let store2 = SavedQueryStore(storage: sharedStorage)

        #expect(store2.savedQueries.count == 1)
        #expect(store2.savedQueries.first?.name == "Persistent GitHub")
        #expect(store2.savedQueries.first?.isGitHub == true)
    }
}

import Foundation
import Observation

/// Manages persistence of saved queries using file-based storage in Application Support
@MainActor
@Observable
final class SavedQueryStore {
    /// Default storage configuration
    private static let defaultSubdirectory = "Verdi"
    private static let defaultFilename = "savedQueries.json"
    /// Envelope version of savedQueries.json
    static let schemaVersion: StorageSchema.Version = 1

    private let storage: StorageProvider
    private let reminders: (any QueryReminderScheduling)?
    /// The saved file exists but could not be decoded; saving is refused so it is never replaced
    private(set) var readFailed = false
    /// Changes in this session that are not on disk
    private(set) var hasUnsavedChanges = false
    var savedQueries: [SavedQuery] = []

    /// The app's one store. Every window must share it: each save writes the whole list, so a
    /// window holding its own copy deleted queries another window had added.
    static let shared = SavedQueryStore()

    /// Initialize with default Application Support storage
    convenience init() {
        let storage = fixtureAwareStorage(
            subdirectory: Self.defaultSubdirectory,
            filename: Self.defaultFilename
        )
        self.init(storage: storage, reminders: NotificationManagerFactory.makeShared())
    }

    /// Explicit storage and optional reminder service, independent of application startup.
    init(storage: StorageProvider, reminders: (any QueryReminderScheduling)? = nil) {
        self.storage = storage
        self.reminders = reminders
        loadQueries()
    }

    // MARK: - CRUD Operations

    /// Add a unified SavedQuery
    func add(_ query: SavedQuery) {
        savedQueries.append(query)
        saveQueries()
        scheduleReminderIfNeeded(for: query)
    }

    /// Add a GitHub query (convenience wrapper)
    func add(_ query: SavedGitHubQuery) {
        add(.github(query))
    }

    /// Update a unified SavedQuery
    func update(_ query: SavedQuery) {
        if let index = savedQueries.firstIndex(where: { $0.id == query.id }) {
            savedQueries[index] = query
            saveQueries()
            updateReminder(for: query)
        }
    }

    /// Update a GitHub query (convenience wrapper)
    func update(_ query: SavedGitHubQuery) {
        if let index = savedQueries.firstIndex(where: { $0.id == query.id }) {
            var updated = query
            updated.updatedAt = Date()
            let savedQuery = SavedQuery.github(updated)
            savedQueries[index] = savedQuery
            saveQueries()
            updateReminder(for: savedQuery)
        }
    }

    /// Delete a unified SavedQuery
    func delete(_ query: SavedQuery) {
        cancelReminder(for: query.id)
        savedQueries.removeAll { $0.id == query.id }
        saveQueries()
    }

    /// Delete a GitHub query (convenience wrapper)
    func delete(_ query: SavedGitHubQuery) {
        cancelReminder(for: query.id)
        savedQueries.removeAll { $0.id == query.id }
        saveQueries()
    }

    func delete(at offsets: IndexSet) {
        // Cancel reminders for queries being deleted
        for index in offsets {
            cancelReminder(for: savedQueries[index].id)
        }
        savedQueries.remove(atOffsets: offsets)
        saveQueries()
    }

    func move(from source: IndexSet, to destination: Int) {
        savedQueries.move(fromOffsets: source, toOffset: destination)
        saveQueries()
    }

    // MARK: - Lookup

    func query(withId id: UUID) -> SavedQuery? {
        savedQueries.first { $0.id == id }
    }

    func gitHubQuery(withId id: UUID) -> SavedGitHubQuery? {
        savedQueries.first { $0.id == id }?.gitHubQuery
    }

    // MARK: - Persistence

    private func loadQueries() {
        do {
            guard let data = try storage.load() else {
                savedQueries = []
                readFailed = false
                return
            }
            savedQueries = try StorageSchema.decode([SavedQuery].self, from: data, version: Self.schemaVersion)
            readFailed = false
        } catch {
            Logger.error("SavedQueryStore", "Failed to load saved queries", error: error)
            storage.preserveUnreadableData()
            savedQueries = []
            readFailed = true
        }
    }

    private func saveQueries() {
        // A file this version cannot read (corrupt, or written by a newer Verdi) stays untouched;
        // queries added meanwhile live in memory until a reload reads it.
        guard !readFailed else {
            hasUnsavedChanges = true
            Logger.warning("SavedQueryStore", "Not saving queries: the saved file could not be read")
            return
        }
        do {
            let data = try StorageSchema.encode(savedQueries, version: Self.schemaVersion)
            try storage.save(data)
            hasUnsavedChanges = false
        } catch {
            hasUnsavedChanges = true
            Logger.error("SavedQueryStore", "Failed to save queries", error: error)
        }
    }

    // MARK: - Reminder Scheduling

    /// Schedule reminder if the query has reminder enabled
    private func scheduleReminderIfNeeded(for query: SavedQuery) {
        guard query.reminderEnabled, let reminders else { return }
        Task {
            do {
                try await reminders.scheduleQueryReminder(for: query)
            } catch {
                Logger.error("SavedQueryStore", "Failed to schedule reminder", error: error, context: ["query": query.name])
            }
        }
    }

    /// Update reminder - cancel existing and reschedule if still enabled
    private func updateReminder(for query: SavedQuery) {
        guard let reminders else { return }
        // Always cancel existing first
        reminders.cancelQueryReminder(for: query.id)

        // Reschedule if enabled
        if query.reminderEnabled {
            Task {
                do {
                    try await reminders.scheduleQueryReminder(for: query)
                } catch {
                    Logger.error("SavedQueryStore", "Failed to reschedule reminder", error: error, context: ["query": query.name])
                }
            }
        }
    }

    /// Cancel reminder for a query
    private func cancelReminder(for queryId: UUID) {
        reminders?.cancelQueryReminder(for: queryId)
    }

    /// Reload queries from disk (useful when data may have changed externally)
    func reload() {
        loadQueries()
    }

    /// Reschedule all reminders (call on app launch)
    func rescheduleAllReminders() {
        guard let reminders else { return }
        Task {
            for query in savedQueries where query.reminderEnabled {
                do {
                    try await reminders.scheduleQueryReminder(for: query)
                } catch {
                    Logger.error("SavedQueryStore", "Failed to reschedule reminder", error: error, context: ["query": query.name])
                }
            }
        }
    }
}

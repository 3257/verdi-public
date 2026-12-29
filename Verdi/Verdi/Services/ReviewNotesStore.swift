import Foundation

/// The notes the app has collected, kept as one JSON file in Application Support.
/// The store is the source of truth; `ReviewNotesSync` mirrors it into a git repository.
@MainActor
@Observable
final class ReviewNotesStore {
    static let shared = ReviewNotesStore()

    private static let defaultSubdirectory = "Verdi"
    private static let defaultFilename = "reviewNotes.json"
    nonisolated static let schemaVersion: StorageSchema.Version = 1

    private let storage: StorageProvider
    /// Every note, tombstones included; use `notes(for:)` to read the live ones
    private(set) var all: [ReviewNote] = []
    private(set) var persistenceError: String?
    private(set) var hasUnsavedChanges = false
    private var readFailed = false

    convenience init() {
        self.init(storage: fixtureAwareStorage(subdirectory: Self.defaultSubdirectory, filename: Self.defaultFilename))
    }

    init(storage: StorageProvider) {
        self.storage = storage
        load()
    }

    // MARK: Reading

    /// Live notes, newest first
    var live: [ReviewNote] { all.filter { !$0.isDeleted }.sorted { $0.updatedAt > $1.updatedAt } }

    /// Live notes for one repository, plus the ones that apply everywhere
    func notes(for repoPath: String?) -> [ReviewNote] {
        live.filter { note in
            guard let scope = note.repoPath else { return true }
            guard let repoPath else { return false }
            return scope.caseInsensitiveCompare(repoPath) == .orderedSame
        }
    }

    /// The notes a review of these files should carry
    func applicable(repoPath: String, changedFiles: [String]) -> [ReviewNote] {
        live.filter { $0.applies(toRepo: repoPath, changedFiles: changedFiles) }
    }

    // MARK: Writing

    func add(_ note: ReviewNote) {
        if let index = all.firstIndex(where: { $0.id == note.id }) { all[index] = note }
        else { all.append(note) }
        save()
    }

    func update(_ note: ReviewNote) {
        guard let index = all.firstIndex(where: { $0.id == note.id }) else { return }
        var updated = note
        updated.updatedAt = Date()
        all[index] = updated
        save()
    }

    /// Tombstones the note rather than dropping it, so a later import cannot bring it back
    func delete(id: UUID) {
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        all[index].deletedAt = Date()
        all[index].updatedAt = Date()
        save()
    }

    /// Records that a finding citing this note was posted, which is what keeps it alive
    func markUseful(id: UUID, at date: Date = Date()) {
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        all[index].lastUsefulAt = date
        save()
    }

    func replaceAll(_ notes: [ReviewNote]) {
        all = notes
        save()
    }

    // MARK: Merging

    /// Fold incoming notes in: unseen ones are added, known ones win on `updatedAt`. A tombstone
    /// is just another update, so a delete on either side survives the merge.
    @discardableResult
    func merge(_ incoming: [ReviewNote]) -> (added: Int, updated: Int) {
        let result = Self.merged(existing: all, incoming: incoming)
        all = result.notes
        save()
        return (result.added, result.updated)
    }

    nonisolated static func merged(existing: [ReviewNote], incoming: [ReviewNote]) -> (notes: [ReviewNote], added: Int, updated: Int) {
        var byID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var added = 0
        var updated = 0
        for note in incoming {
            if let current = byID[note.id] {
                if note.updatedAt > current.updatedAt {
                    byID[note.id] = note
                    updated += 1
                }
            } else {
                byID[note.id] = note
                added += 1
            }
        }
        return (byID.values.sorted { $0.createdAt < $1.createdAt }, added, updated)
    }

    // MARK: Persistence

    private func load() {
        do {
            guard let data = try storage.load(), !data.isEmpty else { return }
            all = try StorageSchema.decode([ReviewNote].self, from: data, version: Self.schemaVersion)
        } catch {
            persistenceError = "Could not read saved notes. Your existing file has been kept."
            readFailed = true
        }
    }

    func retrySave() {
        if readFailed {
            do {
                let saved: [ReviewNote]
                if let data = try storage.load(), !data.isEmpty {
                    saved = try StorageSchema.decode([ReviewNote].self, from: data, version: Self.schemaVersion)
                } else { saved = [] }
                all = Self.merged(existing: saved, incoming: all).notes
                readFailed = false
            } catch {
                persistenceError = "Could not read saved notes. Your existing file and pending edits have been kept."
                return
            }
        }
        save()
    }

    private func save() {
        guard !readFailed else {
            hasUnsavedChanges = true
            persistenceError = "The saved notes file could not be read. New edits remain in this session; the existing file has not been overwritten."
            return
        }
        do {
            try storage.save(StorageSchema.encode(all, version: Self.schemaVersion))
            hasUnsavedChanges = false
            persistenceError = nil
        } catch {
            hasUnsavedChanges = true
            persistenceError = "Notes have unsaved changes. They remain available in this session; check storage and retry before quitting."
        }
    }
}

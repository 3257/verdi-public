import Foundation
import Testing
@testable import Verdi

@Suite("Storage Schema")
struct StorageSchemaTests {
    private struct Item: Codable, Equatable {
        var name: String
        var count = 0
    }

    private func data(_ json: String) -> Data { Data(json.utf8) }

    @Test("Legacy bare payloads read as version 0 and decode unchanged")
    func legacyPayload() throws {
        let legacy = data(#"[{"name":"a","count":0},{"name":"b","count":2}]"#)
        #expect(StorageSchema.version(of: legacy) == nil)
        let items = try StorageSchema.decode([Item].self, from: legacy, version: 1)
        #expect(items == [Item(name: "a"), Item(name: "b", count: 2)])
    }

    @Test("Encode writes the envelope and decode reads it back")
    func roundTrip() throws {
        let items = [Item(name: "x", count: 3)]
        let encoded = try StorageSchema.encode(items, version: 2)
        #expect(StorageSchema.version(of: encoded) == 2)
        let json = try #require(String(data: encoded, encoding: .utf8))
        #expect(json.contains("\"schemaVersion\" : 2"))
        #expect(json.contains("\"payload\""))
        #expect(try StorageSchema.decode([Item].self, from: encoded, version: 2) == items)
    }

    @Test("Object payloads and custom coders round-trip")
    func objectPayloadWithDates() throws {
        struct Stamped: Codable, Equatable { var at: Date; var label: String }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let value = Stamped(at: Date(timeIntervalSince1970: 1_700_000_000), label: "one")
        let encoded = try StorageSchema.encode(value, version: 1, encoder: encoder)
        #expect(try StorageSchema.decode(Stamped.self, from: encoded, version: 1, decoder: decoder) == value)
    }

    @Test("Migrations run once per version step on the payload JSON")
    func migrations() throws {
        // Version 0 stored a bare list of strings; version 1 wrapped each in an object
        let legacy = data(#"["a","b"]"#)
        var steps: [Int] = []
        let items = try StorageSchema.decode([Item].self, from: legacy, version: 2) { from, payload in
            steps.append(from)
            switch from {
            case 0:
                let names = try JSONDecoder().decode([String].self, from: payload)
                return try JSONEncoder().encode(names.map { Item(name: $0) })
            case 1:
                var items = try JSONDecoder().decode([Item].self, from: payload)
                for index in items.indices { items[index].count = 1 }
                return try JSONEncoder().encode(items)
            default:
                return payload
            }
        }
        #expect(steps == [0, 1])
        #expect(items == [Item(name: "a", count: 1), Item(name: "b", count: 1)])
    }

    @Test("A newer file still loads when its payload decodes")
    func newerButCompatible() throws {
        let newer = data(#"{"schemaVersion":5,"payload":[{"name":"a","count":1,"extra":true}]}"#)
        #expect(try StorageSchema.decode([Item].self, from: newer, version: 1) == [Item(name: "a", count: 1)])
    }

    @Test("A newer file whose payload no longer decodes reports the versions")
    func newerAndIncompatible() {
        let newer = data(#"{"schemaVersion":5,"payload":[{"title":"renamed"}]}"#)
        #expect(throws: StorageSchema.Error.newerThanSupported(found: 5, supported: 1)) {
            try StorageSchema.decode([Item].self, from: newer, version: 1)
        }
    }

    @Test("An envelope without a payload is rejected")
    func malformed() {
        #expect(throws: StorageSchema.Error.malformedEnvelope) {
            try StorageSchema.decode([Item].self, from: data(#"{"schemaVersion":1}"#), version: 1)
        }
    }

    @Test("Stores accept their pre-envelope files and rewrite them enveloped")
    @MainActor
    func storesUpgradeLegacyFiles() throws {
        final class Memory: StorageProvider, @unchecked Sendable {
            var data: Data?
            func load() throws -> Data? { data }
            func save(_ data: Data) throws { self.data = data }
        }
        let memory = Memory()
        func preset(_ name: String) -> ReviewPreset {
            ReviewPreset(id: UUID(), name: name, description: "", isBuiltIn: false, basePromptTemplate: "Review {url}",
                         enabledFocusAreas: [.bugs], customInstructions: "", createdAt: Date(), updatedAt: Date())
        }
        memory.data = try JSONEncoder().encode([preset("Legacy")])
        let store = ReviewPresetStore(storage: memory, defaults: UserDefaults(suiteName: "StorageSchemaTests")!)
        #expect(store.presets.contains { $0.name == "Legacy" })
        // Any save writes the envelope
        store.addPreset(preset("Extra"))
        #expect(StorageSchema.version(of: try #require(memory.data)) == ReviewPresetStore.schemaVersion)
        // And the journal helper does the same for its file
        let url = FileManager.default.temporaryDirectory.appending(path: "schema-\(UUID().uuidString).json")
        WatcherJournal.save([], to: url)
        #expect(StorageSchema.version(of: try Data(contentsOf: url)) == WatcherJournal.schemaVersion)
        let queueURL = FileManager.default.temporaryDirectory.appending(path: "watch-queue-\(UUID().uuidString).json")
        let item = QueuedWatchReview(prNumber: "42", prTitle: "Fixture", repoPath: "owner/repo",
                                     prURL: URL(string: "https://github.com/owner/repo/pull/42")!, isIncremental: true)
        WatcherQueueStore.save([item], to: queueURL)
        #expect(StorageSchema.version(of: try Data(contentsOf: queueURL)) == WatcherQueueStore.schemaVersion)
        #expect(WatcherQueueStore.load(from: queueURL) == [item])

        let interruptedURL = FileManager.default.temporaryDirectory.appending(path: "interrupted-\(UUID().uuidString).json")
        let interrupted = InterruptedReviewRecord(sessionId: "session-1", prNumber: "42", prTitle: "Fixture",
            author: "author", repoPath: "owner/repo", prURL: item.prURL, providerType: .claudeCode,
            workingDirectory: URL(fileURLWithPath: "/tmp/worktree"), headSha: "abc123", createdAt: Date())
        InterruptedReviewStore.save(interrupted, to: interruptedURL)
        let loadedInterrupted = try #require(InterruptedReviewStore.load(from: interruptedURL).first)
        #expect(loadedInterrupted.sessionId == interrupted.sessionId)
        #expect(loadedInterrupted.prURL == interrupted.prURL)
        #expect(loadedInterrupted.workingDirectory == interrupted.workingDirectory)
        #expect(loadedInterrupted.headSha == interrupted.headSha)
        #expect(StorageSchema.version(of: try Data(contentsOf: interruptedURL)) == InterruptedReviewStore.schemaVersion)
        InterruptedReviewStore.removeAll(prNumber: "42", repoPath: "owner/repo", from: interruptedURL)
        #expect(InterruptedReviewStore.load(from: interruptedURL).isEmpty)
    }

    @Test("Recovery offers the newest interrupted review whose PR is not running, and knows multi-agent runs")
    func interruptedReviewOffer() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "interrupted-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        func record(_ id: String, number: String, age: TimeInterval, agents: Int? = nil) -> InterruptedReviewRecord {
            InterruptedReviewRecord(sessionId: id, prNumber: number, prTitle: "Fixture", author: "author",
                repoPath: "owner/repo", prURL: URL(string: "https://github.com/owner/repo/pull/\(number)")!,
                providerType: .claudeCode, workingDirectory: URL(fileURLWithPath: "/tmp/slot-1"),
                headSha: "head", createdAt: Date(timeIntervalSinceNow: -age), agentCount: agents)
        }
        let records = [record("old", number: "1", age: 300), record("live", number: "2", age: 10),
                       record("newest-idle", number: "3", age: 60, agents: 2)]
        let offered = InterruptedReviewStore.recordToOffer(from: records) { $0.prNumber == "2" }
        #expect(offered?.sessionId == "newest-idle")
        #expect(InterruptedReviewStore.recordToOffer(from: records) { _ in true } == nil)

        InterruptedReviewStore.save(records[0], to: url)
        InterruptedReviewStore.save(records[2], to: url)
        let loaded = Dictionary(uniqueKeysWithValues: InterruptedReviewStore.load(from: url).map { ($0.sessionId, $0) })
        #expect(loaded["old"]?.agentCount == nil && loaded["old"]?.isMultiAgent == false)
        #expect(loaded["newest-idle"]?.isMultiAgent == true)
        #expect(record("single", number: "4", age: 0, agents: 1).isMultiAgent == false)

        // Both stores resolve through the same storage seam as the watcher journal
        let directory = WatcherJournal.fileURL.deletingLastPathComponent()
        #expect(InterruptedReviewStore.fileURL.deletingLastPathComponent() == directory)
        #expect(WatcherQueueStore.fileURL.deletingLastPathComponent() == directory)
    }

    @Test("A resumed interrupted review keeps the reviewed comparison that Investigate needs")
    func resumedReviewKeepsMergeBase() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "interrupted-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        func record(sessionId: String, baseBranch: String?, mergeBaseSha: String?) -> InterruptedReviewRecord {
            InterruptedReviewRecord(sessionId: sessionId, prNumber: "42", prTitle: "Fixture", author: "author",
                repoPath: "owner/repo", prURL: URL(string: "https://github.com/owner/repo/pull/42")!,
                providerType: .claudeCode, workingDirectory: URL(fileURLWithPath: "/tmp/slot-1"),
                headSha: "head123", createdAt: Date(), baseBranch: baseBranch, mergeBaseSha: mergeBaseSha)
        }
        // A record written before the fields existed has no keys for them
        InterruptedReviewStore.save(record(sessionId: "old", baseBranch: nil, mergeBaseSha: nil), to: url)
        InterruptedReviewStore.save(record(sessionId: "new", baseBranch: "main", mergeBaseSha: "base456"), to: url)
        let loaded = Dictionary(uniqueKeysWithValues: InterruptedReviewStore.load(from: url).map { ($0.sessionId, $0) })
        #expect(loaded["old"]?.mergeBaseSha == nil)
        let saved = try #require(loaded["new"])
        #expect(saved.baseBranch == "main")
        #expect(saved.mergeBaseSha == "base456")

        let pack = HeadlessPRReview.resumedReviewPack(for: saved, sessionId: "resumed")
        #expect(pack.mergeBaseSha == "base456")
        #expect(pack.baseBranch == "main")
        #expect(pack.headSha == "head123")
        #expect(pack.workingDirectory == "/tmp/slot-1")
        #expect(pack.agents.map(\.sessionId) == ["resumed"])
    }

    /// Backups `preserveUnreadableData` wrote beside `fileURL`, oldest name first.
    private func unreadableBackups(of fileURL: URL) throws -> [Data] {
        let directory = fileURL.deletingLastPathComponent()
        return try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix(fileURL.lastPathComponent + ".unreadable") }
            .sorted()
            .map { try Data(contentsOf: directory.appending(path: $0)) }
    }

    private func makeTemporaryStorage(_ filename: String) throws -> (ApplicationSupportStorage, URL) {
        let base = FileManager.default.temporaryDirectory.appending(path: "storage-preserve-\(UUID().uuidString)")
        let storage = ApplicationSupportStorage(subdirectory: "Tests", filename: filename, baseDirectory: base)
        let directory = storage.fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (storage, base)
    }

    @Test("Every distinct unreadable version is kept, and the same bytes are not copied twice")
    func unreadableFilePreserved() throws {
        let (storage, base) = try makeTemporaryStorage("reviewedPRs.json")
        defer { try? FileManager.default.removeItem(at: base) }
        let fileURL = storage.fileURL
        let first = Data(#"{"schemaVersion":99,"payload":[{"renamed":true}]}"#.utf8)
        try first.write(to: fileURL)

        storage.preserveUnreadableData()
        storage.preserveUnreadableData()
        #expect(try unreadableBackups(of: fileURL) == [first], "a repeated failed load does not churn copies")

        let second = Data(#"{"schemaVersion":100,"payload":[]}"#.utf8)
        try second.write(to: fileURL)
        storage.preserveUnreadableData()
        let backups = try unreadableBackups(of: fileURL)
        #expect(backups.count == 2)
        #expect(Set(backups) == [first, second], "a later failure never replaces the first copy")
    }

    @Test("Presets that cannot be read are not replaced by the built-ins")
    @MainActor
    func unreadablePresetsNotOverwritten() throws {
        let (storage, base) = try makeTemporaryStorage("reviewPresets.json")
        defer { try? FileManager.default.removeItem(at: base) }
        let newer = Data(#"{"schemaVersion":99,"payload":{"presets":"a newer shape"}}"#.utf8)
        try newer.write(to: storage.fileURL)
        let suite = "test.unreadablePresets.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = ReviewPresetStore(storage: storage, defaults: defaults)

        #expect(!store.presets.isEmpty, "the built-ins are still usable in this session")
        #expect(store.readFailed)
        #expect(store.hasUnsavedChanges)
        #expect(try Data(contentsOf: storage.fileURL) == newer)
        #expect(try unreadableBackups(of: storage.fileURL) == [newer])
    }

    @Test("A review index that cannot be read is not replaced when a review is added")
    @MainActor
    func unreadableReviewIndexNotOverwritten() throws {
        let (storage, base) = try makeTemporaryStorage("reviewedPRs.json")
        defer { try? FileManager.default.removeItem(at: base) }
        let newer = Data(#"{"schemaVersion":99,"payload":[{"renamed":true}]}"#.utf8)
        try newer.write(to: storage.fileURL)
        let store = ReviewedPRStore(storage: storage, reviewsDirectory: base.appending(path: "reviews"))

        store.add(ReviewedPR(
            prNumber: "1", prTitle: "T", prURL: try #require(URL(string: "https://github.com/o/r/pull/1")),
            repoPath: "o/r", author: "a", reviewedAt: Date(), reviewFilePath: "r.md",
            commitSha: "abc", postedRecommendationIds: [], usage: nil, effort: nil,
            findingOutcomes: nil, carriedRecommendationIds: nil, conversation: nil
        ))

        #expect(store.reviewedPRs.count == 1, "the new review stays available in this session")
        #expect(store.hasUnsavedChanges)
        #expect(try Data(contentsOf: storage.fileURL) == newer)
    }

    @Test("After an unreadable index, Try Again keeps the reviews made meanwhile")
    @MainActor
    func unreadableReviewIndexRecovery() throws {
        let (storage, base) = try makeTemporaryStorage("reviewedPRs.json")
        defer { try? FileManager.default.removeItem(at: base) }
        let newer = Data(#"{"schemaVersion":99,"payload":[{"renamed":true}]}"#.utf8)
        try newer.write(to: storage.fileURL)
        let store = ReviewedPRStore(storage: storage, reviewsDirectory: base.appending(path: "reviews"))
        func review(_ number: String) throws -> ReviewedPR {
            ReviewedPR(prNumber: number, prTitle: "T",
                       prURL: try #require(URL(string: "https://github.com/o/r/pull/\(number)")),
                       repoPath: "o/r", author: "a", reviewedAt: Date(),
                       reviewFilePath: "r\(number).md", commitSha: "abc")
        }
        let meanwhile = try review("2")
        store.add(meanwhile)

        // Still unreadable: nothing changes and nothing is lost
        store.retryUnreadableFile()
        #expect(store.readFailed && store.reviewedPRs.map(\.id) == [meanwhile.id])

        // Restored by the reader: both the saved review and the one made meanwhile are kept and saved
        let saved = try review("1")
        try StorageSchema.encode([saved], version: ReviewedPRStore.schemaVersion).write(to: storage.fileURL)
        store.retryUnreadableFile()
        store.flushPendingWrites()
        #expect(!store.readFailed)
        #expect(Set(store.reviewedPRs.map(\.id)) == [saved.id, meanwhile.id])
        let reloaded = ReviewedPRStore(storage: storage, reviewsDirectory: base.appending(path: "reviews"))
        #expect(Set(reloaded.reviewedPRs.map(\.id)) == [saved.id, meanwhile.id])
    }

    @Test("Start New List saves the reviews made since, and the unreadable file stays beside it")
    @MainActor
    func unreadableReviewIndexStartNew() throws {
        let (storage, base) = try makeTemporaryStorage("reviewedPRs.json")
        defer { try? FileManager.default.removeItem(at: base) }
        let newer = Data(#"{"schemaVersion":99,"payload":[{"renamed":true}]}"#.utf8)
        try newer.write(to: storage.fileURL)
        let store = ReviewedPRStore(storage: storage, reviewsDirectory: base.appending(path: "reviews"))
        let meanwhile = ReviewedPR(prNumber: "2", prTitle: "T",
                                   prURL: try #require(URL(string: "https://github.com/o/r/pull/2")),
                                   repoPath: "o/r", author: "a", reviewedAt: Date(),
                                   reviewFilePath: "r2.md", commitSha: "abc")
        store.add(meanwhile)

        store.saveDespiteUnreadableFile()
        store.flushPendingWrites()

        #expect(!store.readFailed)
        let reloaded = ReviewedPRStore(storage: storage, reviewsDirectory: base.appending(path: "reviews"))
        #expect(reloaded.reviewedPRs.map(\.id) == [meanwhile.id])
        let folder = storage.fileURL.deletingLastPathComponent().path
        let backups = try FileManager.default.contentsOfDirectory(atPath: folder)
            .filter { $0.hasPrefix("reviewedPRs.json.unreadable") }
        #expect(backups.count == 1)
    }

    @Test("An unreadable watcher journal is preserved before the next save replaces it")
    func unreadableJournalPreserved() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "journal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "watcherEvents.json")
        let corrupt = Data("{not json".utf8)
        try corrupt.write(to: url)

        #expect(WatcherJournal.load(from: url).isEmpty)
        WatcherJournal.save([], to: url)

        #expect(try unreadableBackups(of: url) == [corrupt])
    }

    @Test("A store that cannot decode its payload preserves the bytes instead of overwriting them")
    @MainActor
    func failedDecodePreservesStoreBytes() {
        final class Recorder: StorageProvider, @unchecked Sendable {
            var data: Data?
            var preserved = 0
            func load() throws -> Data? { data }
            func save(_ data: Data) throws { self.data = data }
            func preserveUnreadableData() { preserved += 1 }
        }
        let recorder = Recorder()
        let malformed = Data(#"{"schemaVersion":99,"payload":[{"renamed":true}]}"#.utf8)
        recorder.data = malformed
        let store = ReviewedPRStore(
            storage: recorder,
            reviewsDirectory: FileManager.default.temporaryDirectory.appending(path: "reviews-\(UUID().uuidString)")
        )

        #expect(store.reviewedPRs.isEmpty)
        #expect(recorder.preserved == 1)
        #expect(recorder.data == malformed, "loading alone must not rewrite the unreadable file")
    }
}

@Suite("Stores keep a saved file they cannot read")
@MainActor
struct UnreadableStoreFileTests {
    /// A file a newer Verdi could have written: valid JSON this version refuses to decode
    private static let newer = Data(#"{"schemaVersion":99,"payload":[{"renamed":true}]}"#.utf8)

    private func unreadableStorage(_ filename: String, base: URL) throws -> ApplicationSupportStorage {
        let storage = ApplicationSupportStorage(subdirectory: "Tests", filename: filename, baseDirectory: base)
        let directory = storage.fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.newer.write(to: storage.fileURL)
        return storage
    }

    private func backups(of fileURL: URL) throws -> [Data] {
        let directory = fileURL.deletingLastPathComponent()
        return try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix(fileURL.lastPathComponent + ".unreadable") }
            .map { try Data(contentsOf: directory.appending(path: $0)) }
    }

    private func temporaryBase() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "unreadable-store-\(UUID().uuidString)")
    }

    @Test("Saved queries that cannot be read are not replaced when a query is added")
    func savedQueries() throws {
        let base = temporaryBase()
        defer { try? FileManager.default.removeItem(at: base) }
        let storage = try unreadableStorage("savedQueries.json", base: base)

        let store = SavedQueryStore(storage: storage)
        store.add(SavedGitHubQuery(name: "Mine", repoPath: "o/r", involvement: .needsMe))

        #expect(store.savedQueries.count == 1, "the new query stays available in this session")
        #expect(store.readFailed)
        #expect(store.hasUnsavedChanges)
        #expect(try Data(contentsOf: storage.fileURL) == Self.newer)
        #expect(try backups(of: storage.fileURL) == [Self.newer])
    }

    @Test("Feedback files that cannot be read are not replaced when feedback is recorded")
    func feedback() throws {
        let base = temporaryBase()
        defer { try? FileManager.default.removeItem(at: base) }
        let rejected = try unreadableStorage("rejectedRecommendations.json", base: base)
        let accepted = try unreadableStorage("acceptedRecommendations.json", base: base)

        let store = FeedbackStore(storage: rejected, acceptedStorage: accepted)
        store.addRejection(PRRecommendation(title: "No", comment: "c"))
        store.addAcceptance(PRRecommendation(title: "Yes", comment: "c"), repoPath: "o/r")

        #expect(store.rejectedReadFailed && store.acceptedReadFailed)
        #expect(store.hasUnsavedChanges)
        #expect(store.rejectedRecommendations.count == 1 && store.acceptedRecommendations.count == 1)
        #expect(try Data(contentsOf: rejected.fileURL) == Self.newer)
        #expect(try Data(contentsOf: accepted.fileURL) == Self.newer)
    }

    @Test("A readable feedback file still saves when the other one cannot be read")
    func feedbackOtherFileStillSaves() throws {
        let base = temporaryBase()
        defer { try? FileManager.default.removeItem(at: base) }
        let rejected = try unreadableStorage("rejectedRecommendations.json", base: base)
        let accepted = ApplicationSupportStorage(subdirectory: "Tests", filename: "acceptedRecommendations.json",
                                                 baseDirectory: base)

        let store = FeedbackStore(storage: rejected, acceptedStorage: accepted)
        store.addAcceptance(PRRecommendation(title: "Yes", comment: "c"), repoPath: "o/r")

        let saved = try StorageSchema.decode([AcceptedRecommendation].self,
                                             from: #require(try accepted.load()), version: FeedbackStore.schemaVersion)
        #expect(saved.count == 1)
        #expect(!store.hasUnsavedChanges)
        #expect(try Data(contentsOf: rejected.fileURL) == Self.newer)
    }

    @Test("Repositories that cannot be read are not replaced when a repository is added")
    func repositories() throws {
        let base = temporaryBase()
        defer { try? FileManager.default.removeItem(at: base); RepositoryOverrideIndex.update(from: []) }
        let storage = try unreadableStorage("repositories.json", base: base)

        let store = ConfigurationStore(repositoriesStorage: storage)
        store.load()
        store.addRepository(ConfiguredRepository(displayName: "App", owner: "acme", repoName: "app"))

        #expect(store.repositories.count == 1, "the new repository stays available in this session")
        #expect(store.readFailed)
        #expect(store.hasUnsavedChanges)
        #expect(try Data(contentsOf: storage.fileURL) == Self.newer)
        #expect(try backups(of: storage.fileURL) == [Self.newer])
    }
}

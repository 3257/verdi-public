import Testing
import Foundation
@testable import Verdi

// MARK: - Storage Provider Protocol Tests

/// Tests that verify the StorageProvider protocol contract.
/// These tests use a mock implementation to verify protocol behavior.
@Suite("Storage Provider Protocol Tests")
struct StorageProviderProtocolTests {

    // MARK: - Mock Storage Provider

    /// A mock storage provider for testing the protocol contract
    final class MockStorageProvider: StorageProvider, @unchecked Sendable {
        var storedData: Data?
        var loadError: Error?
        var saveError: Error?
        var loadCallCount = 0
        var saveCallCount = 0

        func load() throws -> Data? {
            loadCallCount += 1
            if let error = loadError {
                throw error
            }
            return storedData
        }

        func save(_ data: Data) throws {
            saveCallCount += 1
            if let error = saveError {
                throw error
            }
            storedData = data
        }
    }

    // MARK: - Protocol Contract Tests

    @Test("Load returns nil when no data exists")
    func loadReturnsNilWhenEmpty() throws {
        let provider = MockStorageProvider()

        let data = try provider.load()

        #expect(data == nil)
        #expect(provider.loadCallCount == 1)
    }

    @Test("Save stores data that can be loaded")
    func saveStoresDataThatCanBeLoaded() throws {
        let provider = MockStorageProvider()
        let testData = "test".data(using: .utf8)!

        try provider.save(testData)
        let loaded = try provider.load()

        #expect(loaded == testData)
        #expect(provider.saveCallCount == 1)
    }

    @Test("Load throws error when configured to fail")
    func loadThrowsErrorWhenConfigured() {
        let provider = MockStorageProvider()
        provider.loadError = StorageError.readFailed(underlying: NSError(domain: "test", code: 1))

        #expect(throws: StorageError.self) {
            _ = try provider.load()
        }
    }

    @Test("Save throws error when configured to fail")
    func saveThrowsErrorWhenConfigured() {
        let provider = MockStorageProvider()
        provider.saveError = StorageError.writeFailed(underlying: NSError(domain: "test", code: 1))

        #expect(throws: StorageError.self) {
            try provider.save(Data())
        }
    }

    @Test("Multiple saves overwrite previous data")
    func multipleSavesOverwritePreviousData() throws {
        let provider = MockStorageProvider()
        let data1 = "first".data(using: .utf8)!
        let data2 = "second".data(using: .utf8)!

        try provider.save(data1)
        try provider.save(data2)
        let loaded = try provider.load()

        #expect(loaded == data2)
        #expect(provider.saveCallCount == 2)
    }
}

// MARK: - Application Support Storage Tests

/// Tests for the concrete ApplicationSupportStorage implementation
@Suite("Application Support Storage Tests", .serialized)
struct ApplicationSupportStorageTests {

    /// Test directory within Application Support for isolated tests
    private static let testSubdirectory = "VerdiTests"
    private static let testFilename = "test-storage.json"

    /// Clean up test files after each test
    init() {
        cleanupTestFiles()
    }

    private func cleanupTestFiles() {
        let fileManager = FileManager.default
        if let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let testDir = appSupport.appendingPathComponent(Self.testSubdirectory)
            try? fileManager.removeItem(at: testDir)
        }
    }

    private func createTestStorage() -> ApplicationSupportStorage {
        ApplicationSupportStorage(
            subdirectory: Self.testSubdirectory,
            filename: Self.testFilename
        )
    }

    // MARK: - Basic Operations

    @Test("Load returns nil when file does not exist")
    func loadReturnsNilWhenFileDoesNotExist() throws {
        let storage = createTestStorage()

        let data = try storage.load()

        #expect(data == nil)
    }

    @Test("Save creates directory and file")
    func saveCreatesDirectoryAndFile() throws {
        let storage = createTestStorage()
        let testData = "test content".data(using: .utf8)!

        try storage.save(testData)

        let loaded = try storage.load()
        #expect(loaded == testData)
    }

    @Test("Save overwrites existing file")
    func saveOverwritesExistingFile() throws {
        let storage = createTestStorage()
        let firstData = "first".data(using: .utf8)!
        let secondData = "second".data(using: .utf8)!

        try storage.save(firstData)
        try storage.save(secondData)

        let loaded = try storage.load()
        #expect(loaded == secondData)
    }

    @Test("Save handles large data")
    func saveHandlesLargeData() throws {
        let storage = createTestStorage()
        // Create 1MB of data
        let largeData = Data(repeating: 0x42, count: 1024 * 1024)

        try storage.save(largeData)

        let loaded = try storage.load()
        #expect(loaded == largeData)
    }

    @Test("Save handles empty data")
    func saveHandlesEmptyData() throws {
        let storage = createTestStorage()
        let emptyData = Data()

        try storage.save(emptyData)

        let loaded = try storage.load()
        #expect(loaded == emptyData)
    }

    // MARK: - File Path Tests

    @Test("Storage creates file in correct location")
    func storageCreatesFileInCorrectLocation() throws {
        let storage = createTestStorage()
        let testData = "test".data(using: .utf8)!

        try storage.save(testData)

        let fileManager = FileManager.default
        guard let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            Issue.record("Could not get Application Support directory")
            return
        }

        let expectedPath = appSupport
            .appendingPathComponent(Self.testSubdirectory)
            .appendingPathComponent(Self.testFilename)

        #expect(fileManager.fileExists(atPath: expectedPath.path))
    }

    @Test("File URL property returns expected path")
    func fileURLReturnsExpectedPath() {
        let storage = createTestStorage()

        let fileURL = storage.fileURL

        #expect(fileURL.lastPathComponent == Self.testFilename)
        #expect(fileURL.pathComponents.contains(Self.testSubdirectory))
    }

    // MARK: - JSON Encoding/Decoding Integration

    @Test("Roundtrip SavedGitHubQuery array through storage")
    func roundtripSavedGitHubQueryArray() throws {
        let storage = createTestStorage()
        let queries = [
            SavedGitHubQuery(name: "Query 1", repoPath: "owner/repo1", states: [.merged], timeValue: 2, timeUnit: "weeks"),
            SavedGitHubQuery(name: "Query 2", repoPath: "owner/repo2", states: [.open], timeValue: 1, timeUnit: "days")
        ]

        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        let data = try encoder.encode(queries)
        try storage.save(data)

        let loadedData = try storage.load()
        #expect(loadedData != nil)

        let decoder = JSONDecoder()
        let loadedQueries = try decoder.decode([SavedGitHubQuery].self, from: loadedData!)

        #expect(loadedQueries.count == 2)
        #expect(loadedQueries[0].name == "Query 1")
        #expect(loadedQueries[1].name == "Query 2")
    }
}

import Foundation

/// DEBUG-only: Storage provider that reads/writes to the fixture directory.
/// Replaces ApplicationSupportStorage when FixtureContext is active.
final class FixtureStorageProvider: StorageProvider, @unchecked Sendable {
    private let subdirectory: String
    private let filename: String

    var fileURL: URL {
        let base = FixtureContext.shared?.fixtureRoot
            .appendingPathComponent("store")
        return base!
            .appendingPathComponent(subdirectory)
            .appendingPathComponent(filename)
    }

    nonisolated init(subdirectory: String, filename: String) {
        self.subdirectory = subdirectory
        self.filename = filename
    }

    func load() throws -> Data? {
        let url = fileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    func save(_ data: Data) throws {
        let url = fileURL
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        FixtureEvidence.record("storage.save", [
            "path": url.path,
            "bytes": String(data.count)
        ])
    }
}

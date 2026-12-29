import Foundation

// MARK: - Storage Provider Protocol

/// Protocol for abstracting storage operations, enabling dependency injection and testability
protocol StorageProvider: Sendable {
    /// Load data from storage
    /// - Returns: The stored data, or nil if no data exists
    /// - Throws: StorageError if loading fails
    func load() throws -> Data?

    /// Save data to storage
    /// - Parameter data: The data to save
    /// - Throws: StorageError if saving fails
    func save(_ data: Data) throws

    /// Called when stored data exists but cannot be decoded. A store uses this to keep the bytes
    /// it could not read instead of later overwriting them. The default does nothing, for stores
    /// that hold no file of their own (tests and fixture storage).
    func preserveUnreadableData()
}

extension StorageProvider {
    func preserveUnreadableData() {}
}

// MARK: - Storage Errors

/// Errors that can occur during storage operations
enum StorageError: Error, Equatable {
    case readFailed(underlying: NSError)
    case writeFailed(underlying: NSError)
    case directoryCreationFailed(underlying: NSError)

    static func == (lhs: StorageError, rhs: StorageError) -> Bool {
        switch (lhs, rhs) {
        case (.readFailed, .readFailed),
             (.writeFailed, .writeFailed),
             (.directoryCreationFailed, .directoryCreationFailed):
            return true
        default:
            return false
        }
    }
}

// MARK: - Application Support Storage

/// Concrete storage implementation using Application Support directory
final class ApplicationSupportStorage: StorageProvider {
    private let subdirectory: String
    private let filename: String
    /// Base to resolve under; nil means the user's Application Support. A test injects a temporary
    /// directory so it never reads or writes the developer's real stores.
    private let baseDirectory: URL?

    /// The full URL to the storage file
    var fileURL: URL {
        let base = baseDirectory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base
            .appendingPathComponent(AppIdentity.storageDirectory(for: subdirectory))
            .appendingPathComponent(filename)
    }

    /// Initialize with subdirectory and filename
    /// - Parameters:
    ///   - subdirectory: Subdirectory within Application Support (e.g., "Verdi")
    ///   - filename: Name of the storage file (e.g., "savedQueries.json")
    ///   - baseDirectory: Overrides Application Support, for tests
    init(subdirectory: String, filename: String, baseDirectory: URL? = nil) {
        self.subdirectory = subdirectory
        self.filename = filename
        self.baseDirectory = baseDirectory
    }

    func load() throws -> Data? {
        let url = fileURL
        let fileManager = FileManager.default

        guard fileManager.fileExists(atPath: url.path) else {
            return nil
        }

        do {
            return try Data(contentsOf: url)
        } catch let error as NSError {
            throw StorageError.readFailed(underlying: error)
        }
    }

    func save(_ data: Data) throws {
        let url = fileURL
        let fileManager = FileManager.default
        let directory = url.deletingLastPathComponent()

        // Create directory if needed
        if !fileManager.fileExists(atPath: directory.path) {
            do {
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch let error as NSError {
                throw StorageError.directoryCreationFailed(underlying: error)
            }
        }

        // Write data
        do {
            try data.write(to: url, options: .atomic)
        } catch let error as NSError {
            throw StorageError.writeFailed(underlying: error)
        }
    }

    /// Copy the unreadable file beside itself so a later save cannot destroy what it held. Each
    /// distinct unreadable version gets its own timestamped copy, so a second failure never loses
    /// the first; bytes already preserved are not copied again, so repeated failed loads of the
    /// same file do not churn backups.
    func preserveUnreadableData() {
        Self.preserveUnreadableFile(at: fileURL)
    }

    /// `preserveUnreadableData` for a store file that does not go through a `StorageProvider`.
    nonisolated static func preserveUnreadableFile(at source: URL) {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: source.path),
              let contents = try? Data(contentsOf: source) else { return }
        let directory = source.deletingLastPathComponent()
        let prefix = source.lastPathComponent + ".unreadable"
        let existing = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in existing where name.hasPrefix(prefix) {
            if (try? Data(contentsOf: directory.appending(path: name))) == contents { return }
        }
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true)
            .timeSeparator(.omitted).dateSeparator(.omitted))
        var backup = directory.appending(path: "\(prefix)-\(stamp)")
        if fileManager.fileExists(atPath: backup.path) {
            backup = directory.appending(path: "\(prefix)-\(stamp)-\(UUID().uuidString.prefix(8))")
        }
        do {
            try fileManager.copyItem(at: source, to: backup)
            Logger.warning("Storage", "Preserved an unreadable store file as \(backup.lastPathComponent)")
        } catch {
            Logger.error("Storage", "Could not preserve an unreadable store file", error: error)
        }
    }
}

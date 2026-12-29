import Foundation

/// Stable identifiers and the one-time migration from the original WorkSummary identity.
enum AppIdentity {
    static let currentBundleIdentifier = "com.verdi.app"
    static let legacyBundleIdentifier = "com.extras.WorkSummary"
    static let keychainService = "com.verdi.credentials"
    static let legacyKeychainService = "com.worksummary.credentials"

    // v2 rechecks an existing destination tree and merges missing files from the legacy folder.
    // v1 could leave a partially created directory (such as an empty `Verdi/reviews`) and then
    // mark the migration complete without copying its contents.
    private static let migrationKey = "identity.verdiMigration.v2"
    private static var legacyDefaults: UserDefaults? {
        UserDefaults(suiteName: legacyBundleIdentifier)
    }

    static func migrateBeforeStorageInitialization() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: migrationKey) else { return }

        if let old = legacyDefaults?.dictionaryRepresentation() {
            for (key, value) in old where defaults.object(forKey: key) == nil {
                defaults.set(value, forKey: key)
            }
        }

        guard migrateApplicationSupport() else { return }
        defaults.set(true, forKey: migrationKey)
    }

    /// Existing storage clients use this name until the copy has completed successfully.
    static func storageDirectory(for requested: String) -> String {
        storageDirectory(
            for: requested,
            migrationComplete: UserDefaults.standard.bool(forKey: migrationKey)
        )
    }

    static func storageDirectory(for requested: String, migrationComplete: Bool) -> String {
        guard requested == "Verdi", !migrationComplete else { return requested }
        return "WorkSummary"
    }

    static func mergedPreferences(current: [String: Any], legacy: [String: Any]) -> [String: Any] {
        legacy.reduce(into: current) { result, entry in
            if result[entry.key] == nil { result[entry.key] = entry.value }
        }
    }

    private static func migrateApplicationSupport() -> Bool {
        let fm = FileManager.default
        guard let root = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return false }
        let source = root.appending(path: "WorkSummary")
        let destination = root.appending(path: "Verdi")
        return copyLegacyApplicationSupport(from: source, to: destination)
    }

    @discardableResult
    static func copyLegacyApplicationSupport(from source: URL, to destination: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: source.path) else { return true }
        do {
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            try mergeMissingItems(from: source, to: destination, fileManager: fm)
            let oldWorktrees = source.appending(path: "worktrees")
            let newWorktrees = destination.appending(path: "worktrees")
            if fm.fileExists(atPath: oldWorktrees.path), !fm.fileExists(atPath: newWorktrees.path) {
                try fm.createSymbolicLink(at: newWorktrees, withDestinationURL: oldWorktrees)
            }
            return true
        } catch {
            return false
        }
    }

    /// Merge legacy files into existing destination directories without replacing newer files.
    private static func mergeMissingItems(
        from source: URL,
        to destination: URL,
        fileManager: FileManager
    ) throws {
        let entries = try fileManager.contentsOfDirectory(
            at: source,
            includingPropertiesForKeys: [.isDirectoryKey]
        )
        for entry in entries where entry.lastPathComponent != "worktrees" {
            let target = destination.appending(path: entry.lastPathComponent)
            guard fileManager.fileExists(atPath: target.path) else {
                try fileManager.copyItem(at: entry, to: target)
                continue
            }

            let sourceIsDirectory = try entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
            let targetIsDirectory = try target.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
            if sourceIsDirectory && targetIsDirectory {
                try mergeMissingItems(from: entry, to: target, fileManager: fileManager)
            }
        }
    }
}

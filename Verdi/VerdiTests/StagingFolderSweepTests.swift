import Testing
import Foundation
@testable import Verdi

// MARK: - Staging Folder Sweep Tests

/// A per-review staging folder (`VerdiReview/<repo>-<pr>-<uuid>`) is only removed on the
/// happy path; a crash or force-quit leaves it behind holding private file copies. The launch
/// sweep must remove folders older than a week while leaving fresh folders (and stray files)
/// alone.
@Suite("Staging Folder Sweep Tests")
struct StagingFolderSweepTests {

    @Test("Sweep removes stale staging folders and keeps fresh ones")
    func sweepRemovesOnlyStale() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appending(path: "SweepTests-\(UUID().uuidString)")
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        // A stale staging folder, last written 8 days ago
        let stale = root.appending(path: "owner__repo-1-stale")
        try fileManager.createDirectory(at: stale, withIntermediateDirectories: true)
        try fileManager.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-8 * Constants.secondsPerDay)],
            ofItemAtPath: stale.path
        )

        // A fresh staging folder, written just now
        let fresh = root.appending(path: "owner__repo-2-fresh")
        try fileManager.createDirectory(at: fresh, withIntermediateDirectories: true)

        // A stray file at the root is not a staging folder and must be left alone
        let strayFile = root.appending(path: "notes.txt")
        try Data("private".utf8).write(to: strayFile)

        let removed = HeadlessPRReview.sweepStaleStagingFolders(
            fileManager: fileManager,
            root: root,
            olderThan: 7 * Constants.secondsPerDay
        )

        #expect(removed == 1)
        #expect(!fileManager.fileExists(atPath: stale.path))
        #expect(fileManager.fileExists(atPath: fresh.path))
        #expect(fileManager.fileExists(atPath: strayFile.path))
    }

    @Test("Sweep is a no-op when the staging root does not exist")
    func missingRootSweepsNothing() {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appending(path: "NoSuchStagingRoot-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: root) }

        let removed = HeadlessPRReview.sweepStaleStagingFolders(
            fileManager: fileManager,
            root: root,
            olderThan: 7 * Constants.secondsPerDay
        )

        #expect(removed == 0)
    }
}

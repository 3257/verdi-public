import Foundation
import Testing
@testable import Verdi

@Suite("App identity migration")
struct AppIdentityTests {
    @Test("Current preferences take precedence over legacy values")
    func currentPreferencesWin() {
        let result = AppIdentity.mergedPreferences(
            current: ["theme": "dark", "currentOnly": true],
            legacy: ["theme": "light", "oldOnly": true]
        )
        #expect(result["theme"] as? String == "dark")
        #expect(result["oldOnly"] as? Bool == true)
        #expect(result["currentOnly"] as? Bool == true)
    }

    @Test("Storage keeps using the legacy path until copying completes")
    func storagePathFollowsMigrationState() {
        #expect(AppIdentity.legacyBundleIdentifier == "com.extras.WorkSummary")
        #expect(AppIdentity.legacyKeychainService == "com.worksummary.credentials")
        #expect(AppIdentity.storageDirectory(for: "Verdi", migrationComplete: false) == "WorkSummary")
        #expect(AppIdentity.storageDirectory(for: "Verdi", migrationComplete: true) == "Verdi")
        #expect(AppIdentity.storageDirectory(for: "custom", migrationComplete: false) == "custom")
    }

    @Test("Legacy data is copied without replacing newer files")
    func copiesFiles() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let old = root.appending(path: "WorkSummary")
        let new = root.appending(path: "Verdi")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: old.appending(path: "settings.json"))
        try Data("new".utf8).write(to: new.appending(path: "settings.json"))
        try Data("review".utf8).write(to: old.appending(path: "review.json"))
        let oldReviews = old.appending(path: "reviews")
        let newReviews = new.appending(path: "reviews")
        try FileManager.default.createDirectory(at: oldReviews, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: newReviews, withIntermediateDirectories: true)
        try Data("legacy review".utf8).write(to: oldReviews.appending(path: "pr-1.md"))
        try Data("newer review".utf8).write(to: oldReviews.appending(path: "pr-2.md"))
        try Data("current review".utf8).write(to: newReviews.appending(path: "pr-2.md"))

        #expect(AppIdentity.copyLegacyApplicationSupport(from: old, to: new))
        #expect(try String(contentsOf: new.appending(path: "settings.json"), encoding: .utf8) == "new")
        #expect(try String(contentsOf: new.appending(path: "review.json"), encoding: .utf8) == "review")
        #expect(try String(contentsOf: newReviews.appending(path: "pr-1.md"), encoding: .utf8) == "legacy review")
        #expect(try String(contentsOf: newReviews.appending(path: "pr-2.md"), encoding: .utf8) == "current review")
        #expect(FileManager.default.fileExists(atPath: old.appending(path: "settings.json").path))
    }

    @Test("Legacy worktrees stay at their original path and are linked")
    func linksWorktrees() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let old = root.appending(path: "WorkSummary")
        let new = root.appending(path: "Verdi")
        let worktrees = old.appending(path: "worktrees")
        try FileManager.default.createDirectory(at: worktrees, withIntermediateDirectories: true)
        try Data("lock".utf8).write(to: worktrees.appending(path: "slot.lock"))

        #expect(AppIdentity.copyLegacyApplicationSupport(from: old, to: new))
        let linked = new.appending(path: "worktrees")
        #expect((try FileManager.default.destinationOfSymbolicLink(atPath: linked.path)) == worktrees.path)
        #expect(FileManager.default.fileExists(atPath: linked.appending(path: "slot.lock").path))
    }
}

import Foundation
import Testing
@testable import Verdi

@Suite("Worktree pool: slots of another clone")
struct WorktreeSlotOwnershipTests {
    @Test("A slot that is a worktree of another existing clone is recognised, so it is not deleted")
    func otherCloneSlot() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "verdi-slot-owner-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let otherGitdir = root.appending(path: "old-clone/.git/worktrees/slot-1")
        try FileManager.default.createDirectory(at: otherGitdir, withIntermediateDirectories: true)
        let slot = root.appending(path: "slot-1")
        try FileManager.default.createDirectory(at: slot, withIntermediateDirectories: true)

        try Data("gitdir: \(otherGitdir.path)\n".utf8).write(to: slot.appending(path: ".git"))
        #expect(ReviewWorktreePool.isWorktreeOfAnotherClone(slot))

        // Its clone is gone: a stale folder the pool may recreate
        try Data("gitdir: \(root.appending(path: "deleted/.git/worktrees/slot-1").path)\n".utf8)
            .write(to: slot.appending(path: ".git"))
        #expect(!ReviewWorktreePool.isWorktreeOfAnotherClone(slot))
        #expect(!ReviewWorktreePool.isWorktreeOfAnotherClone(root.appending(path: "missing")))
    }
}

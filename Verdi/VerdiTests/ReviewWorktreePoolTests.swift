import Testing
import Foundation
@testable import Verdi

/// Unit tests for ReviewWorktreePool orchestration
@Suite("Review Worktree Pool Tests")
struct ReviewWorktreePoolTests {

    // MARK: - WorktreeListParser Tests

    @Test("WorktreeListParser parses porcelain output correctly")
    func worktreeListParser() {
        let output = """
        worktree /path/to/slot-1
        HEAD abc123
        branch refs/heads/main

        worktree /path/to/slot-2
        HEAD def456
        detached

        worktree /path/to/slot-3
        HEAD ghi789
        branch refs/heads/feature
        locked
        prunable
        """

        let entries = WorktreeListParser.parse(output)

        #expect(entries.count == 3)
        #expect(entries[0].path == "/path/to/slot-1")
        #expect(entries[0].headSha == "abc123")
        #expect(entries[0].branch == "refs/heads/main")
        #expect(entries[0].isDetached == false)

        #expect(entries[1].path == "/path/to/slot-2")
        #expect(entries[1].headSha == "def456")
        #expect(entries[1].isDetached == true)
        #expect(entries[1].branch == nil)

        #expect(entries[2].path == "/path/to/slot-3")
        #expect(entries[2].headSha == "ghi789")
        #expect(entries[2].branch == "refs/heads/feature")
        #expect(entries[2].isLocked == true)
        #expect(entries[2].isPrunable == true)
    }

    @Test("A git timeout does not keep the finished process alive until it expires")
    func timeoutTimerDoesNotRetainProcess() {
        weak var timed: Process?
        autoreleasepool {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            let timer = ReviewWorktreePool.groupTerminationTimer(for: process, after: 300)
            timer.cancel()
            timed = process
        }
        #expect(timed == nil)
    }

    @Test("WorktreeListParser handles empty output")
    func worktreeListParserEmpty() {
        let entries = WorktreeListParser.parse("")
        #expect(entries.isEmpty)
    }

    // MARK: - WorktreeLockReason Tests

    @Test("WorktreeLockReason makes and parses lock reasons")
    func worktreeLockReason() {
        let reason = WorktreeLockReason.make(pid: 12345, prNumber: "987")
        #expect(reason.hasPrefix("Verdi pid=12345 pr=987 at="))

        let pid = WorktreeLockReason.ownerPid(of: reason)
        #expect(pid == 12345)
        #expect(WorktreeLockReason.ownerPid(of: "WorkSummary pid=12345 pr=987 at=2026-01-01T00:00:00Z") == 12345)

        let foreignReason = "Other pid=999"
        #expect(WorktreeLockReason.ownerPid(of: foreignReason) == nil)
        #expect(WorktreeLockReason.ownerPid(of: nil) == nil)
    }

    @Test("unlockStaleLocks unlocks only our stale locks")
    func unlockStaleLocksOnlyOurs() async throws {
        // isStaleLock checks our prefix + dead process
        let entry = WorktreeEntry(
            path: "/path", headSha: "abc", branch: "main",
            isDetached: false, isLocked: true,
            lockReason: "Verdi pid=99999 pr=123 at=2024-01-01T00:00:00Z",
            isPrunable: false
        )
        // 99999 should be dead
        #expect(ReviewWorktreePool.isStaleLock(entry) == true)

        // Live process
        let liveEntry = WorktreeEntry(
            path: "/path", headSha: "abc", branch: "main",
            isDetached: false, isLocked: true,
            lockReason: "Verdi pid=\(ProcessInfo.processInfo.processIdentifier) pr=123 at=2024-01-01T00:00:00Z",
            isPrunable: false
        )
        #expect(ReviewWorktreePool.isStaleLock(liveEntry) == false)

        // Foreign lock
        let foreignEntry = WorktreeEntry(
            path: "/path", headSha: "abc", branch: "main",
            isDetached: false, isLocked: true,
            lockReason: "OtherTool pid=123",
            isPrunable: false
        )
        #expect(ReviewWorktreePool.isStaleLock(foreignEntry) == false)
    }

    // MARK: - Context Files Tests

    @Test("writeContextFiles writes pr.json, pr.diff, changed-files.txt")
    func writeContextFiles() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "test-context-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let metadata = Data("{\"number\": 123}".utf8)
        let diff = "diff --git a/file.swift b/file.swift\n+new line"
        let changedFiles = ["file.swift"]

        try ReviewWorktreePool.writeContextFiles(
            to: tempDir,
            metadataJSON: metadata,
            diff: diff,
            changedFiles: changedFiles
        )

        #expect(FileManager.default.fileExists(atPath: tempDir.appending(path: "pr.json").path))
        #expect(FileManager.default.fileExists(atPath: tempDir.appending(path: "pr.diff").path))
        #expect(FileManager.default.fileExists(atPath: tempDir.appending(path: "changed-files.txt").path))

        let readMetadata = try Data(contentsOf: tempDir.appending(path: "pr.json"))
        #expect(String(data: readMetadata, encoding: .utf8) == "{\"number\": 123}")

        let readDiff = try String(contentsOf: tempDir.appending(path: "pr.diff"), encoding: .utf8)
        #expect(readDiff == diff)

        let readFiles = try String(contentsOf: tempDir.appending(path: "changed-files.txt"), encoding: .utf8)
        #expect(readFiles == "file.swift")
    }

    @Test("writeContextFiles never writes through a .verdi or context-file symlink from the PR")
    func writeContextFilesReplacesSymlinks() throws {
        let fileManager = FileManager.default
        let base = fileManager.temporaryDirectory.appending(path: "test-context-links-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: base) }
        let worktree = base.appending(path: "slot-1")
        let elsewhere = base.appending(path: "elsewhere")
        try fileManager.createDirectory(at: worktree, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let victim = elsewhere.appending(path: "victim.txt")
        try "keep".write(to: victim, atomically: true, encoding: .utf8)

        // .verdi itself is a symlink to a directory outside the worktree
        let contextDir = worktree.appending(path: ReviewWorktreePool.contextFolderName)
        try fileManager.createSymbolicLink(atPath: contextDir.path, withDestinationPath: elsewhere.path)
        try ReviewWorktreePool.writeContextFiles(to: contextDir, metadataJSON: Data("{}".utf8),
                                                 diff: "d", changedFiles: ["a"])
        let type = try fileManager.attributesOfItem(atPath: contextDir.path)[.type] as? FileAttributeType
        #expect(type == .typeDirectory)
        #expect(!fileManager.fileExists(atPath: elsewhere.appending(path: "pr.json").path))
        #expect(try String(contentsOf: contextDir.appending(path: "pr.diff"), encoding: .utf8) == "d")

        // A real .verdi folder whose files are symlinks to a file outside it
        for name in ["pr.json", "pr.diff", "changed-files.txt"] {
            let link = contextDir.appending(path: name)
            try fileManager.removeItem(at: link)
            try fileManager.createSymbolicLink(atPath: link.path, withDestinationPath: victim.path)
        }
        try ReviewWorktreePool.writeContextFiles(to: contextDir, metadataJSON: Data("{\"n\":1}".utf8),
                                                 diff: "d2", changedFiles: ["b"])
        #expect(try String(contentsOf: victim, encoding: .utf8) == "keep")
        let jsonPath = contextDir.appending(path: "pr.json").path
        let jsonType = try fileManager.attributesOfItem(atPath: jsonPath)[.type] as? FileAttributeType
        #expect(jsonType == .typeRegular)
        #expect(try String(contentsOf: contextDir.appending(path: "changed-files.txt"), encoding: .utf8) == "b")
    }

    // MARK: - PRCheckoutTarget Tests

    @Test("PRCheckoutTarget is Sendable and Equatable")
    func checkoutTargetSendableEquatable() {
        let target = PRCheckoutTarget(prNumber: "123", headSha: "abc", headBranch: "main", baseBranch: "main")
        let target2 = PRCheckoutTarget(prNumber: "123", headSha: "abc", headBranch: "main", baseBranch: "main")
        #expect(target == target2)
        _ = target // Sendable check compiles
    }

    // MARK: - ReviewWorktreeLease Tests

    @Test("ReviewWorktreeLease summary includes preparation")
    func leaseSummary() {
        let lease = ReviewWorktreeLease(
            repoPath: "o/r", slot: 2, path: URL(fileURLWithPath: "/tmp/slot-2"),
            headSha: "abc", headBranch: "main", baseBranch: "main", mergeBaseSha: "base",
            preparation: .reusedSameBranch
        )
        #expect(lease.summary.contains("slot 2"))
        #expect(lease.summary.contains("reused, same branch"))

        let lease2 = ReviewWorktreeLease(
            repoPath: "o/r", slot: 3, path: URL(fileURLWithPath: "/tmp/slot-3"),
            headSha: "abc", headBranch: "feature", baseBranch: "main", mergeBaseSha: nil,
            preparation: .created
        )
        #expect(lease2.summary.contains("new"))
    }

    // MARK: - ReviewWorktreeError Tests

    @Test("Migration symlinks find missing slots and unlock only dead Verdi owners")
    func missingSlotsThroughMigrationAlias() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "verdi-slot-recovery-\(UUID())")
        let clone = root.appending(path: "clone")
        let physical = root.appending(path: "legacy-worktrees")
        let alias = root.appending(path: "verdi-worktrees")
        try FileManager.default.createDirectory(at: clone, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: physical, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: physical)
        defer { try? FileManager.default.removeItem(at: root) }

        func git(_ arguments: [String]) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = arguments
            process.currentDirectoryURL = clone
            process.environment = ["PATH": "/usr/bin:/bin", "HOME": root.path,
                                   "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            let result = try ExecutableFinder.runCapturingOutput(process)
            #expect(result.terminationStatus == 0)
            return String(decoding: result.stdout, as: UTF8.self)
        }

        _ = try git(["init", "--quiet"])
        _ = try git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "--allow-empty", "-m", "Fixture"])
        let reasons = [WorktreeLockReason.make(pid: 2_000_000_000, prNumber: "1"),
                       WorktreeLockReason.make(pid: ProcessInfo.processInfo.processIdentifier, prNumber: "2"),
                       "Foreign lock"]
        for (index, reason) in reasons.enumerated() {
            let slot = physical.appending(path: "fixture__repo/slot-\(index + 1)")
            _ = try git(["worktree", "add", "--detach", slot.path, "HEAD"])
            _ = try git(["worktree", "lock", "--reason", reason, slot.path])
            try FileManager.default.removeItem(at: slot)
            #expect(ReviewWorktreePool.samePath(slot.path, alias.appending(path: "fixture__repo/slot-\(index + 1)")))
        }
        let pool = ReviewWorktreePool(rootDirectory: alias)
        let recovered = try await pool.unlockStaleLocks(clonePath: clone.path, repoPath: "fixture/repo")
        #expect(recovered == 1)
        let entries = WorktreeListParser.parse(try git(["worktree", "list", "--porcelain"]))
        #expect(entries.first { $0.path.hasSuffix("slot-1") }?.isLocked == false)
        #expect(entries.first { $0.path.hasSuffix("slot-2") }?.isLocked == true)
        #expect(entries.first { $0.path.hasSuffix("slot-3") }?.isLocked == true)
    }

    @Test("Real worktree pool caps slots, returns released slots, and leaves dirty slots alone")
    func realPoolLifecycleAndDirtySlot() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "verdi-worktree-pool-\(UUID())")
        let remote = root.appending(path: "remotes/fixture/repo.git")
        let seed = root.appending(path: "seed")
        let clone = root.appending(path: "clones/repo")
        let poolRoot = root.appending(path: "pool")
        try FileManager.default.createDirectory(at: seed, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remote.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: clone.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        func git(_ arguments: [String], in directory: URL) throws -> String {
            try Self.fixtureGit(arguments, in: directory, home: root)
        }

        _ = try git(["init", "--bare", "--quiet", remote.path], in: root)
        _ = try git(["init", "--quiet", "-b", "main"], in: seed)
        try Data("fixture baseline\n".utf8).write(to: seed.appending(path: "README.md"))
        _ = try git(["add", "README.md"], in: seed)
        _ = try git(["-c", "commit.gpgsign=false", "commit", "--quiet", "-m", "Fixture baseline"], in: seed)
        _ = try git(["remote", "add", "origin", remote.path], in: seed)
        _ = try git(["push", "--quiet", "origin", "main"], in: seed)
        _ = try git(["push", "--quiet", "origin", "HEAD:refs/pull/42/head"], in: seed)
        let head = try git(["rev-parse", "HEAD"], in: seed)
        _ = try git(["clone", "--quiet", remote.path, clone.path], in: root)

        let pool = ReviewWorktreePool(rootDirectory: poolRoot)
        let target = PRCheckoutTarget(prNumber: "42", headSha: head,
                                      headBranch: "feature/fixture", baseBranch: "main")
        var leases: [ReviewWorktreeLease] = []
        for _ in 0..<ReviewWorktreePool.maxSlotsPerRepository {
            guard let lease = try await pool.acquire(clonePath: clone.path, repoPath: "fixture/repo", target: target) else {
                Issue.record("A free slot should be created until the configured capacity is reached")
                return
            }
            leases.append(lease)
        }
        #expect(Set(leases.map(\.slot)).count == ReviewWorktreePool.maxSlotsPerRepository)
        let full = try #require(await pool.slotSummary(clonePath: clone.path, repoPath: "fixture/repo"))
        #expect(full.existing == ReviewWorktreePool.maxSlotsPerRepository)
        #expect(full.leasedHere == ReviewWorktreePool.maxSlotsPerRepository)
        #expect(full.free == 0)
        #expect(try await pool.acquire(clonePath: clone.path, repoPath: "fixture/repo", target: target) == nil,
                "A fifth concurrent request must not steal a leased slot")

        let dirtyLease = try #require(leases.first)
        try Data("uncommitted fixture change\n".utf8).write(to: dirtyLease.path.appending(path: "README.md"))
        for lease in leases { await pool.release(lease, clonePath: clone.path) }
        await pool.release(dirtyLease, clonePath: clone.path) // release remains safe when repeated
        let afterRelease = try #require(await pool.slotSummary(clonePath: clone.path, repoPath: "fixture/repo"))
        #expect(afterRelease.free == ReviewWorktreePool.maxSlotsPerRepository - 1)

        guard let next = try await pool.acquire(clonePath: clone.path, repoPath: "fixture/repo", target: target) else {
            Issue.record("A clean released slot should remain available")
            return
        }
        #expect(next.path.path != dirtyLease.path.path, "A dirty worktree must not be reused")
        #expect(try String(contentsOf: dirtyLease.path.appending(path: "README.md"), encoding: .utf8)
                    == "uncommitted fixture change\n", "The pool must preserve user changes in a dirty slot")
        await pool.release(next, clonePath: clone.path)
        #expect(try await pool.removeAll(clonePath: clone.path, repoPath: "fixture/repo") == 3,
                "Cleanup should remove the three clean free slots and leave the dirty slot registered")
        let remaining = try git(["worktree", "list", "--porcelain"], in: clone)
        #expect(remaining.contains(dirtyLease.path.path))
        #expect(!remaining.contains(next.path.path))
    }

    @Test("GitHub fetch helper overrides stale credentials for one command and one host")
    func githubFetchCredentialsAreScoped() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "verdi-git-auth-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // The path deliberately includes shell metacharacters. No real accounts or network calls.
        let gh = directory.appending(path: "fake gh's helper")
        try """
        #!/bin/sh
        [ "$1" = auth ] && [ "$2" = git-credential ] && [ "$3" = get ] || exit 1
        printf 'username=selected-account\npassword=%s\n' "$GH_TOKEN"
        """.write(to: gh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: gh.path)

        func run(_ arguments: [String], input: String = "") throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = arguments
            process.currentDirectoryURL = directory
            process.environment = [
                "PATH": "/usr/bin:/bin", "HOME": directory.path,
                "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
                "GIT_TERMINAL_PROMPT": "0", "GH_TOKEN": "synthetic-selected-credential"
            ]
            let stdin = Pipe()
            process.standardInput = stdin
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            stdin.fileHandleForWriting.write(Data(input.utf8))
            try stdin.fileHandleForWriting.close()
            let capture = try ExecutableFinder.runCapturingOutput(process)
            #expect(capture.terminationStatus == 0)
            return String(decoding: capture.stdout, as: UTF8.self)
        }

        _ = try run(["init", "--quiet"])
        let inheritedHelper = "!printf 'username=stale-account\\npassword=stale-credential\\n'"
        _ = try run(["config", "credential.helper", inheritedHelper])
        let options = ReviewWorktreePool.githubCredentialArguments(gh: gh)
        let selected = try run(options + ["credential", "fill"], input: "protocol=https\nhost=github.com\n\n")
        #expect(selected.contains("username=selected-account"))
        #expect(selected.contains("password=synthetic-selected-credential"))
        #expect(!selected.contains("stale-credential"))
        let unrelated = try run(options + ["credential", "fill"], input: "protocol=https\nhost=other.invalid\n\n")
        #expect(unrelated.contains("password=stale-credential"))
        #expect(try run(["config", "--get-all", "credential.helper"]).trimmingCharacters(in: .whitespacesAndNewlines) == inheritedHelper)
        let subsequent = try run(["credential", "fill"], input: "protocol=https\nhost=github.com\n\n")
        #expect(subsequent.contains("password=stale-credential"))
    }

    @Test("ReviewWorktreeError descriptions")
    func worktreeErrorDescriptions() {
        #expect(ReviewWorktreeError.gitNotFound.errorDescription?.contains("git executable not found") == true)
        #expect(ReviewWorktreeError.notAGitRepository("/path").errorDescription?.contains("/path") == true)
        #expect(ReviewWorktreeError.unusableClone(path: "/path", reason: "bad").errorDescription?.contains("bad") == true)
        #expect(ReviewWorktreeError.gitFailed(command: "git fetch", output: "err").errorDescription?.contains("git fetch") == true)
    }

    @Test("Async git returns stdout and reports a failed command with its stderr")
    func asyncGit() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "async-git-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try await ReviewWorktreePool.gitAsync(["init", "--quiet"], in: directory)

        let inside = try await ReviewWorktreePool.gitAsync(["rev-parse", "--is-inside-work-tree"], in: directory)
        #expect(inside.trimmingCharacters(in: .whitespacesAndNewlines) == "true")
        await #expect(throws: ReviewWorktreeError.self) {
            try await ReviewWorktreePool.gitAsync(["rev-parse", "--verify", "no-such-ref"], in: directory)
        }
    }

    @Test("Pool checkouts never run hooks a PR ships through a relative core.hooksPath")
    func poolCheckoutSkipsPRHooks() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "verdi-worktree-hooks-\(UUID())")
        let remote = root.appending(path: "remotes/fixture/repo.git")
        let seed = root.appending(path: "seed")
        let clone = root.appending(path: "clones/repo")
        let marker = root.appending(path: "HOOK_RAN")
        let folders = [seed.appending(path: ".husky"), remote.deletingLastPathComponent(),
                       clone.deletingLastPathComponent()]
        for folder in folders {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }
        func git(_ arguments: [String], in directory: URL) throws -> String {
            try Self.fixtureGit(arguments, in: directory, home: root)
        }

        _ = try git(["init", "--bare", "--quiet", remote.path], in: root)
        _ = try git(["init", "--quiet", "-b", "main"], in: seed)
        let hook = seed.appending(path: ".husky/post-checkout")
        try Data("#!/bin/sh\ntouch '\(marker.path)'\n".utf8).write(to: hook)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        _ = try git(["add", ".husky"], in: seed)
        _ = try git(["-c", "commit.gpgsign=false", "commit", "--quiet", "-m", "PR ships a hook"], in: seed)
        _ = try git(["remote", "add", "origin", remote.path], in: seed)
        _ = try git(["push", "--quiet", "origin", "main"], in: seed)
        _ = try git(["push", "--quiet", "origin", "HEAD:refs/pull/7/head"], in: seed)
        let head = try git(["rev-parse", "HEAD"], in: seed)
        _ = try git(["clone", "--quiet", remote.path, clone.path], in: root)
        _ = try git(["config", "core.hooksPath", ".husky"], in: clone)

        let pool = ReviewWorktreePool(rootDirectory: root.appending(path: "pool"))
        let target = PRCheckoutTarget(prNumber: "7", headSha: head, headBranch: "feature/hook", baseBranch: "main")
        let created = try #require(try await pool.acquire(clonePath: clone.path, repoPath: "fixture/repo",
                                                           target: target))
        await pool.release(created, clonePath: clone.path)
        let reused = try #require(try await pool.acquire(clonePath: clone.path, repoPath: "fixture/repo",
                                                          target: target))
        await pool.release(reused, clonePath: clone.path)

        #expect(reused.path == created.path, "The second checkout should reuse the slot")
        #expect(!FileManager.default.fileExists(atPath: marker.path),
                "A post-checkout hook from the PR must not run on worktree add or checkout")
    }

    @Test("The fetch runs without hooks and cannot take a branch name as an option")
    func fetchArguments() {
        let target = PRCheckoutTarget(prNumber: "7", headSha: "abc", headBranch: "feature", baseBranch: "--upload-pack=x")
        #expect(ReviewWorktreePool.fetchArguments(for: target) == [
            "-c", "core.hooksPath=/dev/null", "fetch", "--quiet", "--end-of-options", "origin",
            "pull/7/head", "--upload-pack=x"
        ])
    }

    @Test("A base branch named like a git option is fetched as a ref and runs nothing")
    func optionShapedBaseBranchRunsNothing() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "verdi-worktree-option-\(UUID())")
        let remote = root.appending(path: "remotes/fixture/repo.git")
        let seed = root.appending(path: "seed")
        let clone = root.appending(path: "clones/repo")
        let marker = root.appending(path: "COMMAND_RAN")
        for folder in [seed, remote.deletingLastPathComponent(), clone.deletingLastPathComponent()] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }
        func git(_ arguments: [String], in directory: URL) throws -> String {
            try Self.fixtureGit(arguments, in: directory, home: root)
        }

        _ = try git(["init", "--bare", "--quiet", remote.path], in: root)
        _ = try git(["init", "--quiet", "-b", "main"], in: seed)
        try Data("fixture baseline\n".utf8).write(to: seed.appending(path: "README.md"))
        _ = try git(["add", "README.md"], in: seed)
        _ = try git(["-c", "commit.gpgsign=false", "commit", "--quiet", "-m", "Fixture baseline"], in: seed)
        _ = try git(["remote", "add", "origin", remote.path], in: seed)
        _ = try git(["push", "--quiet", "origin", "main"], in: seed)
        _ = try git(["push", "--quiet", "origin", "HEAD:refs/pull/7/head"], in: seed)
        let head = try git(["rev-parse", "HEAD"], in: seed)
        _ = try git(["clone", "--quiet", remote.path, clone.path], in: root)

        let pool = ReviewWorktreePool(rootDirectory: root.appending(path: "pool"))
        let target = PRCheckoutTarget(prNumber: "7", headSha: head, headBranch: "feature/option",
                                      baseBranch: "--upload-pack=touch '\(marker.path)';")
        await #expect(throws: ReviewWorktreeError.self) {
            _ = try await pool.acquire(clonePath: clone.path, repoPath: "fixture/repo", target: target)
        }
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    static func fixtureGit(_ arguments: [String], in directory: URL, home root: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = [
            "PATH": "/usr/bin:/bin", "HOME": root.path,
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_TERMINAL_PROMPT": "0", "GIT_AUTHOR_NAME": "Verdi Fixture",
            "GIT_AUTHOR_EMAIL": "fixture@example.invalid", "GIT_COMMITTER_NAME": "Verdi Fixture",
            "GIT_COMMITTER_EMAIL": "fixture@example.invalid"
        ]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        let result = try ExecutableFinder.runCapturingOutput(process)
        guard result.terminationStatus == 0 else {
            throw ReviewWorktreeError.gitFailed(command: arguments.joined(separator: " "),
                                                 output: String(bytes: result.stderr, encoding: .utf8) ?? "")
        }
        return (String(bytes: result.stdout, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

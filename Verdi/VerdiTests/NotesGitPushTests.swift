import Testing
import Foundation
@testable import Verdi

/// The push leg of notes sync: a disposable local bare remote stands in for a real one, so the
/// commit-and-push path is exercised end to end without a network or anyone's credentials.
@Suite("Notes Git push integration")
struct NotesGitPushIntegrationTests {
    private func git(_ arguments: [String], in directory: URL, home: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": home.path,
                               "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        let result = try ExecutableFinder.runCapturingOutput(process)
        guard result.terminationStatus == 0 else {
            throw NSError(domain: "NotesGitPushIntegrationTests", code: Int(result.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: String(decoding: result.stderr, as: UTF8.self)])
        }
        return String(decoding: result.stdout, as: UTF8.self)
    }

    @Test("Commit and push publishes the notes commit, and a no-change run pushes nothing")
    func pushesOnlyWhenSomethingChanged() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "verdi-notes-push-\(UUID())")
        let remote = root.appending(path: "remote.git")
        let work = root.appending(path: "work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        _ = try git(["init", "--bare", "--quiet", "-b", "main", remote.path], in: root, home: root)
        _ = try git(["init", "--quiet", "-b", "main"], in: work, home: root)
        _ = try git(["config", "user.name", "Fixture"], in: work, home: root)
        _ = try git(["config", "user.email", "fixture@example.invalid"], in: work, home: root)
        _ = try git(["remote", "add", "origin", remote.path], in: work, home: root)
        try Data("base\n".utf8).write(to: work.appending(path: "README.md"))
        _ = try git(["add", "README.md"], in: work, home: root)
        _ = try git(["commit", "--quiet", "-m", "fixture base"], in: work, home: root)
        _ = try git(["push", "--quiet", "-u", "origin", "main"], in: work, home: root)

        let notes = work.appending(path: ".review")
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        try Data("synced note\n".utf8).write(to: notes.appending(path: "repo.json"))

        let result = ReviewNotesSync.commitRecord(in: notes, push: true, encrypt: false, dedicated: false, password: nil)
        #expect(result.committed)
        #expect(result.pushed)
        #expect(result.problems.isEmpty)

        // The commit reached the remote, carrying only the notes folder
        let subject = try git(["--git-dir", remote.path, "log", "--format=%s", "-1"], in: root, home: root)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(subject == "Review notes: update from Verdi")
        let remoteFiles = try git(["--git-dir", remote.path, "ls-tree", "-r", "--name-only", "main"], in: root, home: root)
        #expect(remoteFiles.contains(".review/repo.json"))
        #expect(remoteFiles.contains("README.md"), "the base commit is still there")

        // Nothing new: no commit, so no push
        let noop = ReviewNotesSync.commitRecord(in: notes, push: true, encrypt: false, dedicated: false, password: nil)
        #expect(!noop.committed)
        #expect(!noop.pushed)
        #expect(noop.problems.isEmpty)
        let stillOne = try git(["--git-dir", remote.path, "rev-list", "--count", "main"], in: root, home: root)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(stillOne == "2", "base + notes, and the no-op run added nothing")
    }

    @Test("In your own repository, unpushed work holds the notes push back instead of going with it")
    func unpushedWorkIsNotPushed() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "verdi-notes-wip-\(UUID())")
        let remote = root.appending(path: "remote.git")
        let work = root.appending(path: "work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        _ = try git(["init", "--bare", "--quiet", "-b", "main", remote.path], in: root, home: root)
        _ = try git(["init", "--quiet", "-b", "main"], in: work, home: root)
        _ = try git(["config", "user.name", "Fixture"], in: work, home: root)
        _ = try git(["config", "user.email", "fixture@example.invalid"], in: work, home: root)
        _ = try git(["remote", "add", "origin", remote.path], in: work, home: root)
        try Data("base\n".utf8).write(to: work.appending(path: "README.md"))
        _ = try git(["add", "README.md"], in: work, home: root)
        _ = try git(["commit", "--quiet", "-m", "fixture base"], in: work, home: root)
        _ = try git(["push", "--quiet", "-u", "origin", "main"], in: work, home: root)
        // Work in progress the developer has not pushed
        try Data("draft\n".utf8).write(to: work.appending(path: "draft.txt"))
        _ = try git(["add", "draft.txt"], in: work, home: root)
        _ = try git(["commit", "--quiet", "-m", "wip"], in: work, home: root)

        let notes = work.appending(path: ".review")
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        try Data("synced note\n".utf8).write(to: notes.appending(path: "repo.json"))

        let result = ReviewNotesSync.commitRecord(in: notes, push: true, encrypt: false, dedicated: false,
                                                  password: nil)
        #expect(result.committed)
        #expect(!result.pushed)
        #expect(result.problems.first?.contains("1 unpushed commit of your own") == true)
        let remoteCount = try git(["--git-dir", remote.path, "rev-list", "--count", "main"], in: root, home: root)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(remoteCount == "1", "the wip commit stayed local")
    }
}

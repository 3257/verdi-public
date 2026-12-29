import Foundation
import Testing
@testable import Verdi

@Suite("GitHub repository clone")
struct GitHubRepositoryCloneServiceTests {
    @Test("clone uses gh repo clone and validates the resulting origin")
    func cloneCommandAndRegistrationTarget() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "CloneService-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appending(path: "repo")
        let runner = CloneProcessRunner(status: 0)
        let service = GitHubRepositoryCloneService(processRunner: runner, ghExecutable: { URL(fileURLWithPath: "/usr/bin/gh") })

        let clone = try await service.clone(repoPath: "owner/repo", to: destination)

        #expect(clone == destination)
        #expect(await runner.arguments == ["repo", "clone", "owner/repo", destination.path])
        #expect(LocalCloneLocator.validate(clonePath: destination.path, repoPath: "owner/repo").isValid)
    }

    @Test("failed clone returns safe guidance without exposing process output")
    func failedCloneIsRedacted() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "CloneService-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = GitHubRepositoryCloneService(
            processRunner: CloneProcessRunner(status: 1),
            ghExecutable: { URL(fileURLWithPath: "/usr/bin/gh") }
        )

        do {
            _ = try await service.clone(repoPath: "owner/repo", to: root.appending(path: "repo"))
            Issue.record("Expected clone failure")
        } catch let error as GitHubRepositoryCloneError {
            #expect(error == .failed)
            #expect(error.localizedDescription == "GitHub could not clone this repository. Check access and try again.")
        }
    }

    @Test("a failed or cancelled clone removes the partial folder it created, so a retry can start")
    func failedCloneRemovesPartialFolder() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "CloneService-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let ghPath: @Sendable () -> URL? = { URL(fileURLWithPath: "/usr/bin/gh") }

        let failed = root.appending(path: "failed")
        let failing = GitHubRepositoryCloneService(
            processRunner: CloneProcessRunner(status: 1, writesPartialClone: true), ghExecutable: ghPath)
        await #expect(throws: GitHubRepositoryCloneError.failed) {
            _ = try await failing.clone(repoPath: "owner/repo", to: failed)
        }
        #expect(!FileManager.default.fileExists(atPath: failed.path))

        let cancelled = root.appending(path: "cancelled")
        let cancelling = GitHubRepositoryCloneService(
            processRunner: CloneProcessRunner(status: 0, writesPartialClone: true, throwsCancellation: true),
            ghExecutable: ghPath)
        await #expect(throws: CancellationError.self) {
            _ = try await cancelling.clone(repoPath: "owner/repo", to: cancelled)
        }
        #expect(!FileManager.default.fileExists(atPath: cancelled.path))
    }

    @Test("a folder that already exists is never removed")
    func existingDestinationIsKept() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "CloneService-\(UUID().uuidString)")
        let existing = root.appending(path: "repo")
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = GitHubRepositoryCloneService(
            processRunner: CloneProcessRunner(status: 0), ghExecutable: { URL(fileURLWithPath: "/usr/bin/gh") })

        await #expect(throws: GitHubRepositoryCloneError.destinationExists) {
            _ = try await service.clone(repoPath: "owner/repo", to: existing)
        }
        #expect(FileManager.default.fileExists(atPath: existing.path))
    }
}

private actor CloneProcessRunner: ProcessRunning {
    let status: Int32
    /// Writes a folder without a valid origin first, as an interrupted `gh repo clone` would
    let writesPartialClone: Bool
    let throwsCancellation: Bool
    private(set) var arguments: [String] = []

    init(status: Int32, writesPartialClone: Bool = false, throwsCancellation: Bool = false) {
        self.status = status
        self.writesPartialClone = writesPartialClone
        self.throwsCancellation = throwsCancellation
    }

    func run(_ process: Process, input: Data?, timeout: TimeInterval?,
             onOutput: (@Sendable (Data) -> Void)?,
             onError: (@Sendable (Data) -> Void)?) async throws -> ProcessOutput {
        arguments = process.arguments ?? []
        if writesPartialClone, let destination = process.arguments?.last {
            try FileManager.default.createDirectory(
                at: URL(fileURLWithPath: destination).appending(path: ".git"), withIntermediateDirectories: true)
            if throwsCancellation { throw CancellationError() }
            return ProcessOutput(stdout: Data(), stderr: Data(), status: status)
        }
        if status == 0, let destination = process.arguments?.last {
            let git = URL(fileURLWithPath: destination).appending(path: ".git")
            try FileManager.default.createDirectory(at: git, withIntermediateDirectories: true)
            try "[remote \"origin\"]\n\turl = https://github.com/owner/repo.git\n"
                .write(to: git.appending(path: "config"), atomically: true, encoding: .utf8)
        }
        return ProcessOutput(stdout: Data(), stderr: Data("secret diagnostic".utf8), status: status)
    }
}

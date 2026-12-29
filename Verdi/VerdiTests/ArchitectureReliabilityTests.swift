import Foundation
import Testing
@testable import Verdi

@Suite("Architecture reliability")
struct ArchitectureReliabilityTests {
    private func command(_ script: String) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        return process
    }

    @Test("Concurrent pipe draining and streaming tolerate large stderr")
    func flooding() async throws {
        let output = try await AsyncProcessRunner.shared.run(command("dd if=/dev/zero bs=1024 count=256 1>&2 2>/dev/null; printf done"), timeout: 5)
        #expect(output.status == 0)
        #expect(String(decoding: output.stdout, as: UTF8.self) == "done")
        #expect(output.stderr.count == 262_144)
    }

    @Test("stdin, nonzero exit and streaming stdout are preserved")
    func inputAndStatus() async throws {
        let chunks = ChunkCollector()
        let output = try await AsyncProcessRunner.shared.run(command("cat; printf problem 1>&2; exit 7"), input: Data("body".utf8), onOutput: { chunks.append($0) })
        #expect(output.status == 7)
        #expect(output.stdout == Data("body".utf8))
        #expect(output.stderr == Data("problem".utf8))
        #expect(chunks.data == output.stdout)
    }

    @Test("A child that exits without reading a large stdin body does not kill the app with SIGPIPE")
    func unreadInputDoesNotRaiseSIGPIPE() async throws {
        let output = try await AsyncProcessRunner.shared.run(command("exit 3"), input: Data(count: 4_000_000))
        #expect(output.status == 3)
    }

    @Test("A finished process and its pipes are released before its timeout passes")
    func finishedProcessReleased() async throws {
        weak var finished: Process?
        do {
            let process = command("exit 0")
            finished = process
            _ = try await AsyncProcessRunner.shared.run(process, timeout: 300)
        }
        // The runner's last hop off its queue may still hold it for a moment, never for minutes
        for _ in 0..<100 where finished != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(finished == nil)
    }

    @Test("Timeout terminates the process")
    func timeout() async throws {
        let process = command("exec sleep 30")
        do {
            _ = try await AsyncProcessRunner.shared.run(process, timeout: 0.05)
            Issue.record("Expected timeout")
        } catch { #expect(error as? AsyncProcessRunner.Failure == .timedOut) }
        #expect(!process.isRunning)
    }

    @Test("Cancellation during execution stops the child")
    func cancellation() async throws {
        let process = command("exec sleep 30")
        let task = Task { try await AsyncProcessRunner.shared.run(process) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        do { _ = try await task.value; Issue.record("Expected cancellation") }
        catch { #expect(error is CancellationError) }
        #expect(!process.isRunning)
    }

    @Test("Cancelled callers never launch and launch failures propagate")
    func launchFailures() async {
        let process = command("exit 0")
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await AsyncProcessRunner.shared.run(process)
        }
        do { _ = try await task.value; Issue.record("Expected cancellation") }
        catch { #expect(error is CancellationError) }
        let missing = Process()
        missing.executableURL = URL(fileURLWithPath: "/nonexistent/verdi-test-command")
        do { _ = try await AsyncProcessRunner.shared.run(missing); Issue.record("Expected launch failure") }
        catch { #expect(!(error is CancellationError)) }
    }

    @Test("Concurrent investigation updates preserve every finding")
    func investigations() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "investigation-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "results.json")
        let archive = InvestigationArchive()
        let results = (0..<20).map { index in
            FindingInvestigation(recommendationId: UUID(), verdict: .confirmed, summary: "Finding \(index)",
                evidence: "file:1", fix: nil, usage: nil, sessionId: nil, model: "fake",
                resumedSession: false, createdAt: Date())
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for result in results { group.addTask { try await archive.save([result], to: url) } }
            try await group.waitForAll()
        }
        let saved = try FindingInvestigation.loadList(from: Data(contentsOf: url))
        #expect(Set(saved.map(\.recommendationId)) == Set(results.map(\.recommendationId)))
    }

    @Test("Progress consumer drains events in order before completion")
    @MainActor func events() async {
        let delivery = ReviewEventDelivery()
        let received = EventCollector()
        async let consumed: Void = delivery.consume { received.events.append($0) }
        for index in 0..<100 { delivery.send(.log("\(index)")) }
        delivery.finish()
        await consumed
        #expect(received.events == (0..<100).map { .log("\($0)") })
    }

    @Test("Notes stay in memory after failed save and retry succeeds")
    @MainActor func notesFailure() throws {
        let storage = FailingStorage()
        let store = ReviewNotesStore(storage: storage)
        store.add(ReviewNote(text: "Keep this edit"))
        #expect(store.hasUnsavedChanges && store.persistenceError != nil)
        #expect(store.live.count == 1)
        store.add(store.live[0])
        #expect(store.live.count == 1)
        storage.fail = false
        store.retrySave()
        #expect(!store.hasUnsavedChanges && store.persistenceError == nil)
        #expect(ReviewNotesStore(storage: storage).live.count == 1)
    }

    @Test("Corrupt notes are never overwritten by new edits")
    @MainActor func corruptNotes() {
        let storage = FailingStorage()
        storage.data = Data("damaged".utf8)
        storage.fail = false
        let store = ReviewNotesStore(storage: storage)
        store.add(ReviewNote(text: "An edit"))
        store.retrySave()
        #expect(store.hasUnsavedChanges && store.persistenceError != nil)
        #expect(storage.data == Data("damaged".utf8))
    }

    @Test("App-owned sessions survive presentation changes and Stop cancels the owner")
    @MainActor func sessionOwnership() async throws {
        let owner = ReviewSessionTasks()
        let key = "ownership-\(UUID())"
        let probe = SessionProbe()
        let processKey = ReviewProcessRegistry.key(prNumber: key, repoPath: "test")
        owner.start(key: key, processKey: processKey) { @MainActor in
            probe.calls += 1
            do { try await Task.sleep(for: .seconds(30)) }
            catch { probe.cancelled = true }
        }
        owner.start(key: key) { @MainActor in probe.calls += 1 }
        // Presentation has no cancellation hook: the task still belongs to the app owner.
        try await Task.sleep(for: .milliseconds(20))
        #expect(owner.count == 1 && probe.calls == 1 && !probe.cancelled)
        ReviewProcessRegistry.shared.cancel(prNumber: key, repoPath: "test")
        for _ in 0..<100 where owner.count != 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(owner.count == 0 && probe.cancelled)
    }

    @Test("A second start for a busy key is refused and runs neither operation nor completion")
    @MainActor func duplicateStartRefused() async throws {
        let owner = ReviewSessionTasks()
        let key = "duplicate-\(UUID())"
        let probe = SessionProbe()
        let first = owner.start(key: key) { @MainActor in
            do { try await Task.sleep(for: .seconds(30)) } catch { probe.cancelled = true }
        }
        let second = owner.start(key: key, onComplete: { probe.calls += 1 },
                                 operation: { @MainActor in probe.calls += 1 })
        #expect(first && !second)
        #expect(owner.isActive(key: key))
        owner.cancel(key: key)
        for _ in 0..<100 where owner.isActive(key: key) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!owner.isActive(key: key) && probe.cancelled && probe.calls == 0)
    }

    @Test("Retry merges recovered saved notes with pending edits")
    @MainActor func recoveredNotes() throws {
        let storage = FailingStorage()
        storage.data = Data("temporarily unreadable".utf8)
        storage.fail = false
        let store = ReviewNotesStore(storage: storage)
        store.add(ReviewNote(text: "Pending edit"))
        storage.data = try StorageSchema.encode([ReviewNote(text: "Saved note")], version: ReviewNotesStore.schemaVersion)
        store.retrySave()
        #expect(!store.hasUnsavedChanges && store.persistenceError == nil)
        #expect(Set(store.live.map(\.text)) == ["Pending edit", "Saved note"])
        #expect(ReviewNotesStore(storage: storage).live.count == 2)
    }
}

@MainActor private final class EventCollector { var events: [ReviewProgressEvent] = [] }
@MainActor private final class SessionProbe { var calls = 0; var cancelled = false }

/// Tests mutate the fixture only on MainActor; synchronous StorageProvider calls share that owner.
private final class FailingStorage: StorageProvider, @unchecked Sendable {
    var data: Data?
    var fail = true
    func load() throws -> Data? { data }
    func save(_ data: Data) throws {
        if fail { throw CocoaError(.fileWriteOutOfSpace) }
        self.data = data
    }
}

/// Streaming callbacks arrive on the pipe reader queue; observations occur after reader completion.
private final class ChunkCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Data()
    var data: Data { lock.withLock { value } }
    func append(_ data: Data) { lock.withLock { value.append(data) } }
}

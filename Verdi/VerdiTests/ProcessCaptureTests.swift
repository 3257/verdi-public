import Testing
import Foundation
@testable import Verdi

// MARK: - Process Capture Tests

/// Reading stdout to EOF before reading stderr deadlocks when a child floods stderr while
/// stdout stays open: the OS pipe buffers only ~64 KB, the child blocks writing stderr, and
/// the parent waits forever for a stdout EOF that never comes. `runCapturingOutput` drains
/// both pipes concurrently, so this child must finish quickly with both halves captured.
@Suite("Process Capture Tests")
struct ProcessCaptureTests {

    private final class ReentryFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var entered = false
        func mark() { lock.withLock { entered = true } }
        var value: Bool { lock.withLock { entered } }
    }

    @Test("Waiting on the main thread does not re-enter its run loop")
    @MainActor
    func doesNotReenterMainRunLoop() throws {
        let flag = ReentryFlag()
        RunLoop.main.perform { flag.mark() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["0.1"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        let result = try ExecutableFinder.runCapturingOutput(process)

        #expect(result.terminationStatus == 0)
        #expect(!flag.value)
    }

    @Test("Capture preserves an existing termination callback and a nonzero exit status")
    func preservesTerminationCallback() throws {
        let callback = DispatchSemaphore(value: 0)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/false")
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        process.terminationHandler = { _ in callback.signal() }

        let result = try ExecutableFinder.runCapturingOutput(process)

        #expect(result.terminationStatus == 1)
        #expect(callback.wait(timeout: .now() + 2) == .success)
        #expect(process.terminationHandler != nil)
    }

    private struct CaptureTimeout: Error {}

    @Test("Captures stdout and stderr when a child floods stderr while stdout stays open")
    func floodsStderrWithoutDeadlocking() async throws {
        let fileManager = FileManager.default
        let scriptURL = fileManager.temporaryDirectory.appending(path: "FloodStderr-\(UUID().uuidString).sh")
        let script = """
        #!/bin/bash
        # Keep stdout open while writing far more than the 64 KB pipe buffer to stderr. A
        # parent that reads stdout to EOF first never sees EOF (the child is stuck on stderr)
        # and hangs; a concurrent reader drains stderr, the child exits, everything lands.
        for i in $(seq 1 10000); do echo "stderr flood line $i" >&2; done
        sleep 1
        echo "the-real-output"
        exit 0
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        defer { try? fileManager.removeItem(at: scriptURL) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [scriptURL.path]
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err

        // Race capture against a generous deadline so a regression fails the test instead of
        // hanging the suite.
        let capture = Task { try ExecutableFinder.runCapturingOutput(process) }
        let result = try await withThrowingTaskGroup(of: ExecutableFinder.ProcessCapture.self) { group in
            group.addTask { try await capture.value }
            group.addTask {
                try await Task.sleep(for: .seconds(30))
                throw CaptureTimeout()
            }
            guard let first = try await group.next() else { throw CaptureTimeout() }
            group.cancelAll()
            return first
        }

        #expect(result.terminationStatus == 0)
        #expect(String(data: result.stdout, encoding: .utf8) == "the-real-output\n")
        let stderrText = String(data: result.stderr, encoding: .utf8) ?? ""
        #expect(stderrText.contains("stderr flood line 1"))
        #expect(stderrText.contains("stderr flood line 10000"))
    }

    @Test("Captures normal small output and exit status")
    func capturesSmallOutput() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/echo")
        process.arguments = ["hi"]
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err

        let result = try ExecutableFinder.runCapturingOutput(process)

        #expect(result.terminationStatus == 0)
        #expect(String(data: result.stdout, encoding: .utf8) == "hi\n")
        #expect(result.stderr.isEmpty)
    }
}

@Suite("Process group stop")
struct ProcessGroupStopTests {
    @Test("Stopping a process also stops the children it started, which would hold its pipes open")
    func terminateGroupReachesChildren() async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // The shell prints its background child's pid, then waits on it
        process.arguments = ["-c", "sleep 30 & echo $!; wait"]
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        let line = try #require(String(data: out.fileHandleForReading.availableData, encoding: .utf8))
        let child = try #require(pid_t(line.trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(kill(child, 0) == 0, "the child is running")

        process.terminateGroup()
        process.waitUntilExit()
        var alive = true
        for _ in 0..<50 where alive {
            alive = kill(child, 0) == 0
            if alive { try await Task.sleep(for: .milliseconds(20)) }
        }
        #expect(!alive, "the child died with its parent's group")
    }
}

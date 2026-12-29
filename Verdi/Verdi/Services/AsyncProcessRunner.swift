import Foundation
import Darwin

extension Process {
    /// SIGTERM to this process and everything it started. Foundation starts each child in a
    /// process group of its own, so the group reaches tool calls, MCP servers, ssh under git and
    /// shell children, which would otherwise outlive a Stop and hold its output pipes open.
    func terminateGroup() { signalGroup(SIGTERM) }

    /// SIGKILL to the same group, for a process that ignored SIGTERM
    func killGroup() { signalGroup(SIGKILL) }

    private func signalGroup(_ signal: Int32) {
        let pid = processIdentifier
        guard pid > 0 else { return }
        // The group id is the child's pid; if the group is gone, the process alone may remain
        if kill(-pid, signal) != 0 { kill(pid, signal) }
    }
}

struct ProcessOutput: Sendable {
    let stdout: Data
    let stderr: Data
    let status: Int32
}

protocol ProcessRunning: Sendable {
    func run(_ process: Process, input: Data?, timeout: TimeInterval?,
             onOutput: (@Sendable (Data) -> Void)?,
             onError: (@Sendable (Data) -> Void)?) async throws -> ProcessOutput
}

/// Blocking Foundation and pipe I/O stay on GCD/OperationQueue, outside Swift's cooperative pool.
/// Callers configure executable, arguments and the appropriate authentication environment.
struct AsyncProcessRunner: ProcessRunning {
    static let shared = AsyncProcessRunner()
    enum Failure: Error, Equatable { case timedOut }
    private static let operations: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Verdi subprocesses"
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        return queue
    }()

    func run(_ process: Process, input: Data? = nil, timeout: TimeInterval? = nil,
             onOutput: (@Sendable (Data) -> Void)? = nil,
             onError: (@Sendable (Data) -> Void)? = nil) async throws -> ProcessOutput {
        let state = State(process)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                Self.operations.addOperation {
                    do {
                        let output = Pipe(), error = Pipe()
                        let inputPipe = input.map { _ in Pipe() }
                        if let inputPipe {
                            // A child that exits before reading all of a large body (gh --input -)
                            // must fail the write with EPIPE, not kill the app with SIGPIPE
                            _ = fcntl(inputPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
                            process.standardInput = inputPipe
                        }
                        process.standardOutput = output
                        process.standardError = error
                        if process.standardInput == nil { process.standardInput = FileHandle.nullDevice }
                        let exited = DispatchSemaphore(value: 0)
                        let previous = process.terminationHandler
                        process.terminationHandler = { process in exited.signal(); previous?(process) }
                        defer { process.terminationHandler = previous }
                        try state.launch()
                        // Only the child retains write ends; even a failed command must produce EOF.
                        try? output.fileHandleForWriting.close()
                        try? error.fileHandleForWriting.close()
                        let readers = DispatchGroup()
                        let stdout = Buffer(), stderr = Buffer()
                        Self.drain(output.fileHandleForReading, into: stdout, group: readers, callback: onOutput)
                        Self.drain(error.fileHandleForReading, into: stderr, group: readers, callback: onError)
                        if let inputPipe, let input {
                            readers.enter()
                            DispatchQueue.global(qos: .userInitiated).async {
                                defer { try? inputPipe.fileHandleForWriting.close(); readers.leave() }
                                try? inputPipe.fileHandleForWriting.write(contentsOf: input)
                            }
                        }
                        var timer: DispatchWorkItem?
                        if let timeout {
                            // Weak: a cancelled item stays queued until its deadline, and a strong
                            // capture kept the finished process and its pipes alive until then
                            let item = DispatchWorkItem { [weak state] in state?.stop(timedOut: true) }
                            timer = item
                            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(0, timeout), execute: item)
                        }
                        exited.wait()
                        timer?.cancel()
                        readers.wait()
                        try state.checkCompletion()
                        continuation.resume(returning: ProcessOutput(stdout: stdout.data, stderr: stderr.data,
                                                                    status: process.terminationStatus))
                    } catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { state.stop(timedOut: false) }
    }

    private static func drain(_ handle: FileHandle, into buffer: Buffer, group: DispatchGroup,
                              callback: (@Sendable (Data) -> Void)?) {
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { try? handle.close(); group.leave() }
            while let chunk = try? handle.read(upToCount: 16_384), !chunk.isEmpty {
                buffer.append(chunk)
                callback?(chunk)
            }
        }
    }

    /// A pipe has one writer here; the reader's completion is synchronized by DispatchGroup.
    /// Locking also permits safe future observation without exposing mutable Data across queues.
    private final class Buffer: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Data()
        var data: Data { lock.withLock { value } }
        func append(_ chunk: Data) { lock.withLock { value.append(chunk) } }
    }

    /// Cancellation callbacks are synchronous, so launch/cancel/PID checks share this lock.
    /// Never signals an unlaunched process or a PID after this Process has exited.
    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private let process: Process
        private var launched = false
        private var stopped = false
        private var timedOut = false
        init(_ process: Process) { self.process = process }
        func launch() throws {
            try lock.withLock {
                guard !stopped else { throw CancellationError() }
                try process.run()
                launched = true
            }
        }
        func stop(timedOut: Bool) {
            lock.withLock {
                guard !stopped else { return }
                if launched, !process.isRunning { return }
                stopped = true
                self.timedOut = timedOut
                if launched { process.terminateGroup() }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) { [self] in
                lock.withLock {
                    if launched, stopped, process.isRunning { process.killGroup() }
                }
            }
        }
        func checkCompletion() throws {
            try lock.withLock {
                if timedOut { throw Failure.timedOut }
                if stopped { throw CancellationError() }
            }
        }
    }
}

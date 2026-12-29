import Foundation

/// Serves the `verdi` command line tool on a Unix-domain socket owned by the running app.
///
/// `accept`, `read` and `write` block, so the server runs on threads of its own: one accept
/// thread, and one short-lived thread per connection. They never block the main actor or Swift's
/// cooperative executor. The work is bounded: at most `maxConnections` at once, each with socket
/// timeouts, and every thread ends when its connection closes or `stop()` closes the listener.
///
/// Only processes of the same macOS user are answered: the peer's uid is checked on accept.
/// That user can already start reviews and edit settings in the app. `post`, `approve` and
/// `comment` write to GitHub, so they are also refused when the caller is a process the app
/// started: a review agent reads untrusted pull request text and runs as the same user. The
/// commands that change repositories, the watcher or saved reviews are refused for the same caller.
final class CLICommandServer: @unchecked Sendable {
    typealias Handler = @MainActor @Sendable (CLIRequest) async -> CLIResponse

    enum StartError: Error, Equatable, LocalizedError {
        /// Another Verdi process answers on this socket already
        case alreadyServed(String)

        var errorDescription: String? {
            switch self {
            case .alreadyServed(let path): "Another Verdi instance already serves \(path)"
            }
        }
    }

    static let shared = CLICommandServer()

    /// Seconds a connection may stay idle while sending its request or reading the response.
    /// Long work (listing many repositories) happens between the two and is not limited by it.
    static let ioTimeoutSeconds = 30
    let maxConnections: Int

    // Synchronization invariant: `lock` guards `wakeWriter`, `socketPath` and `activeConnections`.
    // They are read and written only while it is held; no blocking call is made while holding it.
    // The listening descriptor is never shared: only the accept thread uses and closes it, so a
    // descriptor number cannot be reused under a thread that still waits on it.
    private let lock = NSLock()
    /// Write end of the pipe that wakes the accept thread to stop; -1 when not running
    private var wakeWriter: Int32 = -1
    private var socketPath: String?
    private var activeConnections = 0

    private let appProcess: pid_t
    private let parentProcess: CLIPeerOrigin.ParentLookup

    init(maxConnections: Int = 8, appProcess: pid_t = getpid(),
         parentProcess: @escaping CLIPeerOrigin.ParentLookup = CLIPeerOrigin.parentProcess) {
        self.maxConnections = maxConnections
        self.appProcess = appProcess
        self.parentProcess = parentProcess
    }

    var isRunning: Bool { lock.withLock { wakeWriter >= 0 } }

    /// Binds the socket and starts accepting. A stale socket file from an earlier run is removed;
    /// a live one means another Verdi instance serves the tool, and this one stays silent.
    func start(socketPath path: String, handler: @escaping Handler) throws {
        guard !isRunning else { return }
        var address = try CLISocket.address(for: path)
        if let probe = try? CLISocket.connect(to: path) {
            close(probe)
            throw StartError.alreadyServed(path)
        }
        let folder = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        unlink(path)

        let descriptor = try CLISocket.makeSocket()
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(descriptor, 16) == 0 else {
            let code = errno
            close(descriptor)
            unlink(path)
            throw CLISocket.Failure.system(call: "bind/listen", code: code)
        }
        var wake: [Int32] = [-1, -1]
        guard pipe(&wake) == 0 else {
            let code = errno
            close(descriptor)
            unlink(path)
            throw CLISocket.Failure.system(call: "pipe", code: code)
        }
        lock.withLock {
            wakeWriter = wake[1]
            socketPath = path
        }
        let wakeReader = wake[0]
        let thread = Thread { [weak self] in
            self?.acceptLoop(descriptor, wakeReader: wakeReader, handler: handler)
            close(descriptor)
            close(wakeReader)
        }
        thread.name = "Verdi CLI server"
        thread.start()
    }

    /// Removes the socket file and wakes the accept thread, which closes the listener and ends
    func stop() {
        let (writer, path) = lock.withLock {
            defer { wakeWriter = -1; socketPath = nil }
            return (wakeWriter, socketPath)
        }
        guard writer >= 0 else { return }
        if let path { unlink(path) }
        // Closing the write end is the signal: the reader sees end of file
        close(writer)
    }

    /// Waits for a connection or the stop signal; never blocks in `accept` itself
    private func acceptLoop(_ descriptor: Int32, wakeReader: Int32, handler: @escaping Handler) {
        while true {
            var waits = [pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0),
                         pollfd(fd: wakeReader, events: Int16(POLLIN), revents: 0)]
            if poll(&waits, 2, -1) < 0 {
                if errno == EINTR { continue }
                return
            }
            if waits[1].revents != 0 { return } // stop() closed the pipe
            guard waits[0].revents & Int16(POLLIN) != 0 else { continue }
            let client = accept(descriptor, nil, nil)
            if client < 0 {
                if errno == EINTR || errno == ECONNABORTED || errno == EWOULDBLOCK { continue }
                return
            }
            guard Self.peerIsCurrentUser(client) else {
                close(client)
                continue
            }
            var option: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &option, socklen_t(MemoryLayout<Int32>.size))
            CLISocket.setTimeouts(client, seconds: Self.ioTimeoutSeconds)
            guard reserveConnection() else {
                Self.respond(.failure("Verdi is busy with other command line requests. Try again."), to: client)
                close(client)
                continue
            }
            let startedByApp = CLIPeerOrigin.isStartedByApp(
                peer: CLIPeerOrigin.peerProcess(of: client), app: appProcess, parent: parentProcess)
            let thread = Thread { [weak self] in
                Self.serve(client, startedByApp: startedByApp, handler: handler)
                close(client)
                self?.releaseConnection()
            }
            thread.name = "Verdi CLI connection"
            thread.start()
        }
    }

    private func reserveConnection() -> Bool {
        lock.withLock {
            guard activeConnections < maxConnections else { return false }
            activeConnections += 1
            return true
        }
    }

    private func releaseConnection() {
        lock.withLock { activeConnections -= 1 }
    }

    private static func peerIsCurrentUser(_ descriptor: Int32) -> Bool {
        var uid: uid_t = 0
        var gid: gid_t = 0
        return getpeereid(descriptor, &uid, &gid) == 0 && uid == getuid()
    }

    private static func serve(_ client: Int32, startedByApp: Bool, handler: @escaping Handler) {
        let request: CLIRequest
        do {
            let line = try CLISocket.readLine(from: client)
            request = try CLIProtocol.makeDecoder().decode(CLIRequest.self, from: line)
        } catch let failure as CLISocket.Failure {
            respond(.failure(failure.localizedDescription), to: client)
            return
        } catch {
            respond(.failure("The request is not valid: \(error.localizedDescription)"), to: client)
            return
        }
        guard request.version == CLIProtocol.version else {
            respond(.failure("This verdi tool speaks protocol \(request.version) and the app speaks "
                             + "\(CLIProtocol.version). Use the verdi tool inside the app bundle."), to: client)
            return
        }
        if let refusal = CLIPeerOrigin.refusal(of: request, startedByApp: startedByApp) {
            respond(.failure(refusal), to: client)
            return
        }
        let result = ResponseSlot()
        Task { @MainActor in result.fill(await handler(request)) }
        respond(result.wait(), to: client)
    }

    private static func respond(_ response: CLIResponse, to client: Int32) {
        guard var data = try? CLIProtocol.makeEncoder().encode(response) else { return }
        data.append(UInt8(ascii: "\n"))
        // The tool may have gone away; there is nobody left to tell
        try? CLISocket.writeAll(data, to: client)
    }
}

/// Tells a caller that the app started, such as a review agent, from the person's own terminal.
/// A process that detaches from its parent is adopted by launchd and is not recognized; the
/// Settings switch and `--confirm` still apply to it.
enum CLIPeerOrigin {
    typealias ParentLookup = @Sendable (pid_t) -> pid_t?

    static let refusalMessage = "Verdi does not post to GitHub for a process that it started, "
        + "such as a review agent. Run the command from your own terminal."

    /// Longest parent chain that is followed; a longer or unreadable chain counts as the app's
    static let maxDepth = 64

    static let settingsRefusalMessage = "Verdi does not change its repositories, its watcher or a saved "
        + "review for a process that it started, such as a review agent. Run the command from your own terminal."

    static func refusal(of request: CLIRequest, startedByApp: Bool) -> String? {
        guard startedByApp else { return nil }
        if request.command.writesToGitHub { return refusalMessage }
        return request.changesSettingsOrSavedState ? settingsRefusalMessage : nil
    }

    /// True when `peer` is the app or one of its descendants, and when that cannot be decided
    static func isStartedByApp(peer: pid_t?, app: pid_t, parent: ParentLookup) -> Bool {
        guard var current = peer, current > 0 else { return true }
        for _ in 0..<maxDepth {
            if current == app { return true }
            // launchd, or the kernel above it: the chain ended outside the app
            if current <= 1 { return false }
            guard let next = parent(current) else { return true }
            current = next
        }
        return true
    }

    static func peerProcess(of descriptor: Int32) -> pid_t? {
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0, pid > 0 else { return nil }
        return pid
    }

    static let parentProcess: ParentLookup = { pid in
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        // A process that has exited leaves the size at zero
        guard sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }
}

/// Hands the handler's answer from the main actor back to the connection's own thread.
/// Synchronization invariant: `condition` guards `response`; `wait` blocks only a connection
/// thread, never the main actor or the cooperative executor.
private final class ResponseSlot: @unchecked Sendable {
    private let condition = NSCondition()
    private var response: CLIResponse?

    func fill(_ value: CLIResponse) {
        condition.withLock {
            response = value
            condition.signal()
        }
    }

    func wait() -> CLIResponse {
        condition.withLock {
            while response == nil { condition.wait() }
            return response!
        }
    }
}

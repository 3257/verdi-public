import Foundation

/// Blocking Unix-domain socket calls shared by the app's server and the `verdi` tool. Every call
/// here can wait, so callers run it on a dedicated thread or in the command line process, never
/// on the main actor or Swift's cooperative executor.
enum CLISocket {
    enum Failure: Error, Equatable, LocalizedError {
        /// macOS keeps socket paths under 104 bytes
        case pathTooLong(String)
        case system(call: String, code: Int32)
        case messageTooLarge
        case closedEarly

        var errorDescription: String? {
            switch self {
            case .pathTooLong(let path): "The socket path is too long: \(path)"
            case .system(let call, let code): "\(call) failed: \(String(cString: strerror(code)))"
            case .messageTooLarge: "The message is larger than \(CLIProtocol.maxMessageBytes) bytes"
            case .closedEarly: "The connection closed before a full message arrived"
            }
        }

        /// Nothing listens at the path: the app is not running, or it left a stale file
        var meansNoServer: Bool {
            if case .system(_, let code) = self { return code == ENOENT || code == ECONNREFUSED }
            return false
        }
    }

    static func address(for path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        // One byte stays free for the terminating zero
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw Failure.pathTooLong(path) }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
        }
        return address
    }

    static func makeSocket() throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw Failure.system(call: "socket", code: errno) }
        // A peer that goes away must fail the write, not kill the process with SIGPIPE
        var enabled: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
        return descriptor
    }

    /// A connected socket, or `Failure.system` with ENOENT or ECONNREFUSED when nothing listens
    static func connect(to path: String) throws -> Int32 {
        var address = try address(for: path)
        let descriptor = try makeSocket()
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let code = errno
            close(descriptor)
            throw Failure.system(call: "connect", code: code)
        }
        return descriptor
    }

    static func setTimeouts(_ descriptor: Int32, seconds: Int) {
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        let size = socklen_t(MemoryLayout<timeval>.size)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, size)
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, size)
    }

    static func writeAll(_ data: Data, to descriptor: Int32) throws {
        try data.withUnsafeBytes { raw in
            guard var pointer = raw.baseAddress else { return }
            var remaining = raw.count
            while remaining > 0 {
                let written = write(descriptor, pointer, remaining)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw Failure.system(call: "write", code: errno)
                }
                remaining -= written
                pointer += written
            }
        }
    }

    /// The bytes before the first newline. A peer that closes after a complete message without
    /// a newline is accepted too.
    static func readLine(from descriptor: Int32, limit: Int = CLIProtocol.maxMessageBytes) throws -> Data {
        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                throw Failure.system(call: "read", code: errno)
            }
            if count == 0 {
                guard !received.isEmpty else { throw Failure.closedEarly }
                return received
            }
            let chunk = buffer[0..<count]
            if let newline = chunk.firstIndex(of: UInt8(ascii: "\n")) {
                received.append(contentsOf: chunk[..<newline])
                return received
            }
            received.append(contentsOf: chunk)
            guard received.count <= limit else { throw Failure.messageTooLarge }
        }
    }

    /// Sends one request and waits for its response
    static func send(_ request: CLIRequest, to path: String, timeoutSeconds: Int) throws -> CLIResponse {
        let descriptor = try connect(to: path)
        defer { close(descriptor) }
        setTimeouts(descriptor, seconds: timeoutSeconds)
        var line = try CLIProtocol.makeEncoder().encode(request)
        line.append(UInt8(ascii: "\n"))
        try writeAll(line, to: descriptor)
        let response = try readLine(from: descriptor)
        return try CLIProtocol.makeDecoder().decode(CLIResponse.self, from: response)
    }
}

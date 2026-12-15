import Darwin
import Foundation
import ProxySwitchApplication
import Synchronization

public enum SocketError: Error, Equatable, Sendable {
    /// sockaddr_un holds 104 bytes on macOS.
    case pathTooLong(String)
    /// Another process holds the owner lock: it is the running owner.
    case ownerAlreadyRunning
    case system(call: String, code: Int32)
}

/// The owner lock alone: an exclusive flock on the settings folder's lock
/// file. Whoever holds it may write the system proxy record; the system
/// drops it when the process ends.
public final class OwnerLock: Sendable {
    private let fd: Int32
    private let held = Mutex(true)

    private init(fd: Int32) {
        self.fd = fd
    }

    /// Tries again for up to `wait`; a lock still held elsewhere then is
    /// `ownerAlreadyRunning`. Blocks the calling thread meanwhile.
    public static func acquire(path: String, waiting wait: Duration = .zero) throws(SocketError) -> OwnerLock {
        let lock = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw .system(call: "open", code: errno) }
        let end = ContinuousClock.now + wait
        while flock(lock, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            guard code == EWOULDBLOCK, ContinuousClock.now < end else {
                close(lock)
                throw code == EWOULDBLOCK ? .ownerAlreadyRunning : .system(call: "flock", code: code)
            }
            usleep(50_000)
        }
        return OwnerLock(fd: lock)
    }

    public func release() {
        let first = held.withLock { value in defer { value = false }; return value }
        if first { close(fd) }
    }
}

/// Unix socket in the settings folder, one JSON request per line and one
/// response per line. Owner-only: the folder is 0700 and the socket 0600.
/// Requests from every connection run one at a time.
public final class ControlSocketServer: Sendable {
    public typealias Handler = @Sendable (ControlRequest) async -> ControlResponse

    static let lineLimit = 4 * 1024 * 1024

    private let socketPath: String
    private let lock: OwnerLock
    private let listenFD: Int32
    private let handler: Handler
    private let stopping = Mutex(false)
    private let stopped = DispatchSemaphore(value: 0)
    private let serial = NSLock()

    /// Takes the owner lock first: a live owner keeps it, so a second one is
    /// refused, and a socket file left by a dead owner is replaced.
    /// `lockWait`: see `OwnerLock.acquire(path:waiting:)`.
    public static func start(paths: ControlPaths, lockWait: Duration = .zero, handler: @escaping Handler) throws(SocketError) -> ControlSocketServer {
        guard paths.socket.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else { throw .pathTooLong(paths.socket) }
        var built = paths.directory.hasPrefix("/") ? "" : "."
        for component in paths.directory.split(separator: "/") {
            built += "/" + component
            if mkdir(built, 0o700) != 0, errno != EEXIST { throw .system(call: "mkdir", code: errno) }
        }
        guard chmod(paths.directory, 0o700) == 0 else { throw .system(call: "chmod", code: errno) }

        let lock = try OwnerLock.acquire(path: paths.ownerLock, waiting: lockWait)
        unlink(paths.socket)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            let code = errno
            lock.release()
            throw .system(call: "socket", code: code)
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var address = socketAddress(paths.socket)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(paths.socket, 0o600) == 0, listen(fd, 16) == 0 else {
            let code = errno
            close(fd)
            unlink(paths.socket)
            lock.release()
            throw .system(call: "bind", code: code)
        }
        let server = ControlSocketServer(socketPath: paths.socket, lock: lock, listenFD: fd, handler: handler)
        Thread.detachNewThread { server.acceptLoop() }
        return server
    }

    private init(socketPath: String, lock: OwnerLock, listenFD: Int32, handler: @escaping Handler) {
        self.socketPath = socketPath
        self.lock = lock
        self.listenFD = listenFD
        self.handler = handler
    }

    /// Stops accepting, removes the socket file and releases the owner lock.
    /// Requests already running finish. Call it after `Controller.shutdown()`
    /// has returned: until then the system settings are still this owner's.
    public func stop() {
        let first = stopping.withLock { value in defer { value = true }; return !value }
        guard first else { return }
        stopped.wait()
    }

    private func acceptLoop() {
        while !stopping.withLock({ $0 }) {
            var poller = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
            guard poll(&poller, 1, 200) > 0 else { continue }
            let client = accept(listenFD, nil, nil)
            guard client >= 0 else { continue }
            _ = fcntl(client, F_SETFD, FD_CLOEXEC)
            var one: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            Thread.detachNewThread { self.serve(client) }
        }
        close(listenFD)
        unlink(socketPath)
        lock.release()
        stopped.signal()
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        var reader = LineReader(fd: fd, limit: Self.lineLimit)
        while true {
            let line: Data
            switch reader.next() {
            case .line(let data): line = data
            case .end: return
            case .tooLong:
                _ = writeLine(fd, ControlResponse.failure(ControlError(.protocolError, "request line too long")).json.line())
                return
            }
            let response: ControlResponse
            switch ControlRequest.parse(line) {
            case .failure(let error):
                response = .failure(error)
            case .success(let request):
                serial.lock()
                let handler = self.handler
                response = blockingAwait { await handler(request) }
                serial.unlock()
            }
            guard writeLine(fd, response.json.line()) else { return }
        }
    }
}

/// Connects, sends one request, reads one response.
public struct ControlClient: Sendable {
    public enum Failure: Error, Equatable, Sendable {
        /// Nothing listens on the socket (no file, or a file nobody holds).
        case noOwner
        case failed(String)
    }

    public let socketPath: String
    public var timeout: Duration

    public init(socketPath: String, timeout: Duration = .seconds(120)) {
        self.socketPath = socketPath
        self.timeout = timeout
    }

    public func ownerIsListening() -> Bool {
        guard let fd = try? connectSocket() else { return false }
        close(fd)
        return true
    }

    public func send(_ request: ControlRequest) throws(Failure) -> ControlResponse {
        let fd = try connectSocket()
        defer { close(fd) }
        var time = timeval(tv_sec: Int(timeout.components.seconds), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
        guard writeLine(fd, JSONValue(encoding: request).line()) else { throw .failed("write: \(String(cString: strerror(errno)))") }
        var reader = LineReader(fd: fd, limit: ControlSocketServer.lineLimit)
        guard case .line(let data) = reader.next() else { throw .failed("the owner closed the connection without an answer") }
        guard let response = ControlResponse.parse(data) else {
            throw .failed("the owner's answer did not read as a protocol version \(ControlRequest.currentVersion) response; quit and reopen the app if it is older than this pxs")
        }
        return response
    }

    private func connectSocket() throws(Failure) -> Int32 {
        guard socketPath.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else { throw .failed("socket path too long") }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw .failed("socket: \(String(cString: strerror(errno)))") }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var address = socketAddress(socketPath)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0 else {
            let code = errno
            close(fd)
            if code == ENOENT || code == ECONNREFUSED { throw .noOwner }
            throw .failed("connect: \(String(cString: strerror(code)))")
        }
        return fd
    }
}

private func socketAddress(_ path: String) -> sockaddr_un {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
        for (index, byte) in bytes.enumerated() where index < buffer.count - 1 { buffer[index] = byte }
    }
    return address
}

private func writeLine(_ fd: Int32, _ text: String) -> Bool {
    let data = Array((text + "\n").utf8)
    var offset = 0
    while offset < data.count {
        let count = data[offset...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        if count < 0 {
            if errno == EINTR { continue }
            return false
        }
        offset += count
    }
    return true
}

private struct LineReader {
    enum Next { case line(Data), end, tooLong }

    let fd: Int32
    let limit: Int
    var buffer = Data()

    init(fd: Int32, limit: Int) {
        self.fd = fd
        self.limit = limit
    }

    mutating func next() -> Next {
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer = Data(buffer[buffer.index(after: newline)...])
                return .line(line)
            }
            guard buffer.count <= limit else { return .tooLong }
            let count = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return .end }
            buffer.append(contentsOf: chunk[0..<count])
        }
    }
}

/// Runs async work from a plain thread and waits for it. Only for threads
/// outside the concurrency pool, such as the socket's connection threads.
package func blockingAwait<T: Sendable>(_ body: @escaping @Sendable () async -> T) -> T {
    let box = Mutex<T?>(nil)
    let done = DispatchSemaphore(value: 0)
    Task {
        let value = await body()
        box.withLock { $0 = value }
        done.signal()
    }
    done.wait()
    return box.withLock { $0! }
}

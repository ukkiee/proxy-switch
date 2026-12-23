import Foundation
import NIOCore
import NIOPosix
import NIOSSL
import ProxySwitchCore
import Synchronization
import Testing
@testable import ProxySwitchEngine

enum TestFailure: Error, CustomStringConvertible {
    case timedOut(String)
    var description: String {
        switch self {
        case .timedOut(let what): "timed out: \(what)"
        }
    }
}

/// A test body's error with the engine's request log at the time it was
/// thrown: an engine answer such as a 502 says only that it failed, the
/// record's failure says why (`RequestFailure`).
struct FailureWithRequests: Error, CustomStringConvertible {
    let error: Error
    let requests: [RequestRecord]
    /// What holds [::1] at each local target's port, and whether fake servers
    /// lack it (`loopbackIPv6Probes`).
    var probes: [String] = []

    var description: String {
        let lines = requests.map { record in
            "\(record.method) \(record.url) -> \(record.target ?? "-") status \(record.status.map(String.init) ?? "-") "
                + "failure \(record.failure ?? "-") after \(record.durationMilliseconds)ms"
        }
        return "\(error)\nengine requests:\n" + (lines.isEmpty ? "(none)" : lines.joined(separator: "\n"))
            + (probes.isEmpty ? "" : "\n[::1] at local target ports:\n" + probes.joined(separator: "\n"))
    }
}

/// What holds [::1] at each local target's port. The engine tries ::1 before
/// 127.0.0.1 (`Endpoint.local`), so a listener there that is not a fake
/// server answers in the fake server's place: a 502 `badResponse` when it
/// closes or does not speak HTTP. A fake server on `.bothLoopbacks` holds
/// [::1] itself unless this Mac had no IPv6 loopback, which is said first.
func loopbackIPv6Probes(_ requests: [RequestRecord]) async -> [String] {
    let ports = Set(requests.compactMap { $0.target.flatMap(URLComponents.init(string:)) }
        .filter { $0.host == "localhost" }.compactMap(\.port))
    let (held, missing) = fakeListeners.withLock { ($0.held, $0.ipv6Missing) }
    var lines: [String] = []
    if let missing { lines.append("fake servers listen on 127.0.0.1 alone: ::1 could not be bound (\(missing))") }
    for port in ports.sorted() {
        if held.contains(Listener(ip: "::1", port: port)) {
            lines.append("[::1]:\(port) is a fake server's")
            continue
        }
        do {
            let channel = try await ClientBootstrap(group: group).connectTimeout(.seconds(1)).connect(host: "::1", port: port).get()
            try? await channel.close()
            lines.append("[::1]:\(port) accepts a connection, and no fake server holds it")
        } catch {
            lines.append("[::1]:\(port) \(error)")
        }
    }
    return lines
}

/// An address and port a fake server listens on.
struct Listener: Hashable {
    let ip: String
    let port: Int
}

/// Every address the open fake servers listen on, and why `.bothLoopbacks`
/// fell back to 127.0.0.1 alone if it ever did.
let fakeListeners = Mutex<(held: Set<Listener>, ipv6Missing: String?)>(([], nil))

/// Where a fake server listens.
enum Listen: Sendable {
    /// 127.0.0.1 and ::1 on one port, as a dev server reached through
    /// `Endpoint.local` may be: the engine tries ::1 first, so a stranger on
    /// [::1] at the same port would answer in the fake server's place. Falls
    /// back to 127.0.0.1 alone on a Mac without IPv6 loopback, noted in
    /// `fakeListeners`.
    case bothLoopbacks
    /// This address alone: for a test that needs one family or every address.
    case only(String)
}

/// `.bothLoopbacks` found ::1 taken at every port 127.0.0.1 offered.
struct LoopbackPortsTaken: Error, CustomStringConvertible {
    let attempts: Int
    var description: String { "no port free on both 127.0.0.1 and ::1 in \(attempts) attempts" }
}

/// Binds `listen` with a bootstrap from `make` per address. 127.0.0.1 picks
/// the port and ::1 must take the same number; when another socket holds it,
/// both are picked again.
func bindListeners(_ listen: Listen, _ make: () -> ServerBootstrap) async throws -> [Channel] {
    switch listen {
    case .only(let host):
        let channel = try await make().bind(host: host, port: 0).get()
        hold([channel])
        return [channel]
    case .bothLoopbacks:
        let attempts = 20
        for _ in 0..<attempts {
            let ipv4 = try await make().bind(to: try SocketAddress(ipAddress: "127.0.0.1", port: 0)).get()
            let port = try #require(ipv4.localAddress?.port)
            do {
                let ipv6 = try await make().bind(to: try SocketAddress(ipAddress: "::1", port: port)).get()
                hold([ipv4, ipv6])
                return [ipv4, ipv6]
            } catch let error as IOError where error.errnoCode == EADDRINUSE {
                try? await ipv4.close()
            } catch let error as IOError where error.errnoCode == EADDRNOTAVAIL || error.errnoCode == EAFNOSUPPORT {
                fakeListeners.withLock { $0.ipv6Missing = $0.ipv6Missing ?? "\(error)" }
                hold([ipv4])
                return [ipv4]
            } catch {
                try? await ipv4.close()
                throw error
            }
        }
        throw LoopbackPortsTaken(attempts: attempts)
    }
}

private func listeners(of channels: [Channel]) -> [Listener] {
    channels.compactMap { channel in
        guard let address = channel.localAddress, let ip = address.ipAddress, let port = address.port else { return nil }
        return Listener(ip: ip, port: port)
    }
}

private func hold(_ channels: [Channel]) {
    let held = listeners(of: channels)
    fakeListeners.withLock { $0.held.formUnion(held) }
}

private func release(_ channels: [Channel]) {
    let held = listeners(of: channels)
    fakeListeners.withLock { $0.held.subtract(held) }
}

/// The folders `temporaryDirectory()` made. Nothing that asks for one says when
/// it is done with it, so they are removed as the test process exits.
private final class TemporaryFolders: @unchecked Sendable {
    static let shared = TemporaryFolders()
    private let lock = NSLock()
    private var paths: [String] = []

    private init() {
        atexit { TemporaryFolders.shared.removeAll() }
    }

    func add(_ path: String) {
        lock.withLock { paths.append(path) }
    }

    private func removeAll() {
        let made = lock.withLock { () -> [String] in defer { paths = [] }; return paths }
        for path in made { try? FileManager.default.removeItem(atPath: path) }
    }
}

/// A fresh folder under the system temporary directory, removed when the tests end.
func temporaryDirectory() throws -> String {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("pxs-test-" + UUID().uuidString).path
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    TemporaryFolders.shared.add(path)
    return path
}

func writeConfig(_ rules: [Rule], to path: String) throws {
    try ConfigFile(rules: rules).encoded().write(to: URL(fileURLWithPath: path))
}

func rule(_ id: String, _ pattern: String, _ target: RuleTarget, rewriteOrigin: Bool = false, keepHost: Bool = false,
          headers: [HeaderSetting] = []) -> Rule {
    Rule(id: id, match: .pattern(pattern, stripPath: false), target: target, keepHost: keepHost, rewriteOrigin: rewriteOrigin, headers: headers)
}

let group = MultiThreadedEventLoopGroup.singleton

/// A request a fake server got: its request line and headers as sent.
struct ReceivedRequest: Sendable {
    let requestLine: String
    let headers: [(name: String, value: String)]

    var target: String {
        let parts = requestLine.split(separator: " ")
        return parts.count > 1 ? String(parts[1]) : ""
    }

    func header(_ name: String) -> String? {
        headers.first { $0.name.lowercased() == name.lowercased() }?.value
    }

    func hasHeader(_ name: String) -> Bool { header(name) != nil }
}

/// A target or "real" server on loopback. It reads the request head itself, so
/// a test sees exactly the bytes the engine sent.
final class FakeServer: @unchecked Sendable {
    enum Reply: Sendable {
        /// 200 with a length and `hello from <name>`.
        case text(String)
        /// 101, a greeting in the same write, then every byte echoed back.
        case webSocketEcho(greeting: String)
        /// 200 with a body of this many bytes, written only as fast as the
        /// connection takes it.
        case bulk(Int)
        /// Waits for the whole Content-Length body, then answers 200 with
        /// `body=<what came>`. A request without a body is answered after `delay`.
        case echoBody(delay: TimeAmount)
        /// Reads the request and never answers.
        case silent
        /// This status with a short body, keep-alive.
        case status(Int)
        /// "100 Continue" when the request asks for it, then `echoBody`.
        case expectContinue
        /// An event stream whose events the test sends with `push`.
        case pushedEvents
        /// This many 103 Early Hints heads, then nothing.
        case informational(Int)
        /// 200 with these header lines ("Name: value"), then this body with
        /// its length, keep-alive.
        case headers([String], body: String)
        /// `headers` with every "{port}" in the lines replaced by the port
        /// this server listens on, for a target that names itself.
        case headersNamingPort([String], body: String)
        /// These bytes as they are, the connection left open: a response the
        /// other replies cannot frame, such as chunks that never end. Counted
        /// in `activeStreams`.
        case raw(String)
    }

    /// One listening channel per address, all on `port`.
    let channels: [Channel]
    let port: Int
    private let received = Mutex<[ReceivedRequest]>([])
    private let accepted = Mutex(0)
    private let written = Mutex(0)
    fileprivate let streams = Mutex<[Channel]>([])

    private init(channels: [Channel], port: Int) {
        self.channels = channels
        self.port = port
    }

    static func start(on listen: Listen = .bothLoopbacks, tls: NIOSSLContext? = nil, reply: Reply) async throws -> FakeServer {
        let box = Mutex<FakeServer?>(nil)
        let channels = try await bindListeners(listen) {
            ServerBootstrap(group: group)
                .childChannelInitializer { channel in
                    box.withLock { $0?.accepted.withLock { $0 += 1 } }
                    do {
                        if let tls { try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: tls)) }
                        try channel.pipeline.syncOperations.addHandler(FakeHandler(reply: reply, onRequest: { request in
                            box.withLock { $0?.record(request) }
                        }, onWritten: { count in
                            box.withLock { $0?.written.withLock { $0 += count } }
                        }, onStream: { stream in
                            box.withLock { $0?.streams.withLock { $0.append(stream) } }
                        }))
                        return channel.eventLoop.makeSucceededVoidFuture()
                    } catch {
                        return channel.eventLoop.makeFailedFuture(error)
                    }
                }
        }
        let server = FakeServer(channels: channels, port: try #require(channels.first?.localAddress?.port))
        box.withLock { $0 = server }
        return server
    }

    private func record(_ request: ReceivedRequest) {
        received.withLock { $0.append(request) }
    }

    var requests: [ReceivedRequest] { received.withLock { $0 } }
    /// Connections taken, whether or not a request came over them.
    var connections: Int { accepted.withLock { $0 } }

    /// One event on every open `.pushedEvents` stream.
    func push(_ event: String) {
        for stream in streams.withLock({ $0 }) {
            stream.writeAndFlush(stream.allocator.buffer(string: "data: \(event)\n\n"), promise: nil)
        }
    }

    var openStreams: Int { streams.withLock { $0.count } }
    /// `.pushedEvents` and `.raw` connections still open, whichever side closes them.
    var activeStreams: Int { streams.withLock { $0.filter(\.isActive).count } }
    /// Body bytes of a `.bulk` reply the socket has taken so far.
    var bulkWritten: Int { written.withLock { $0 } }

    func stop() async {
        release(channels)
        for channel in channels { try? await channel.close() }
    }
}

private final class FakeHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    let reply: FakeServer.Reply
    let onRequest: (ReceivedRequest) -> Void
    let onWritten: (Int) -> Void
    let onStream: (Channel) -> Void
    var pending = ""
    var echoing = false
    var bulkLeft = 0
    /// Body bytes still owed by the request being read, and what came so far.
    var bodyLeft: Int?
    var body = ""

    init(reply: FakeServer.Reply, onRequest: @escaping (ReceivedRequest) -> Void, onWritten: @escaping (Int) -> Void,
         onStream: @escaping (Channel) -> Void) {
        self.reply = reply
        self.onRequest = onRequest
        self.onWritten = onWritten
        self.onStream = onStream
    }

    private func answerBody(_ context: ChannelHandlerContext) {
        let channel = context.channel
        let text = "body=" + body
        write(context, "HTTP/1.1 200 OK\r\nContent-Length: \(text.utf8.count)\r\nConnection: close\r\n\r\n" + text)
            .whenComplete { _ in channel.close(promise: nil) }
    }

    private func takeBody(_ context: ChannelHandlerContext, _ text: String) {
        guard let left = bodyLeft else { return }
        body += text
        bodyLeft = left - text.utf8.count
        if bodyLeft! <= 0 {
            bodyLeft = nil
            answerBody(context)
        }
    }

    func channelWritabilityChanged(context: ChannelHandlerContext) {
        pump(context)
        context.fireChannelWritabilityChanged()
    }

    private func pump(_ context: ChannelHandlerContext) {
        let onWritten = onWritten
        while bulkLeft > 0, context.channel.isWritable {
            let size = min(64 * 1024, bulkLeft)
            bulkLeft -= size
            let last = bulkLeft == 0
            let channel = context.channel
            context.writeAndFlush(wrapOutboundOut(channel.allocator.buffer(repeating: 0x61, count: size))).whenSuccess {
                onWritten(size)
                if last { channel.close(promise: nil) }
            }
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let bytes = unwrapInboundIn(data)
        if echoing {
            context.writeAndFlush(wrapOutboundOut(bytes), promise: nil)
            return
        }
        if bodyLeft != nil {
            takeBody(context, String(buffer: bytes))
            return
        }
        pending += String(buffer: bytes)
        guard let end = pending.range(of: "\r\n\r\n") else { return }
        let lines = pending[..<end.lowerBound].components(separatedBy: "\r\n")
        let rest = String(pending[end.upperBound...])
        pending = ""
        let headers = lines.dropFirst().compactMap { line -> (name: String, value: String)? in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            return (String(line[..<colon]), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }
        let request = ReceivedRequest(requestLine: lines.first ?? "", headers: headers)
        onRequest(request)
        let channel = context.channel
        switch reply {
        case .text(let name):
            let body = "hello from \(name) \(request.target)"
            write(context, "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body)
                .whenComplete { _ in channel.close(promise: nil) }
        case .bulk(let size):
            _ = write(context, "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: \(size)\r\nConnection: close\r\n\r\n")
            bulkLeft = size
            pump(context)
        case .echoBody(let delay):
            let length = Int(request.header("Content-Length") ?? "") ?? 0
            if length == 0 {
                context.eventLoop.scheduleTask(in: delay) {
                    let text = "no body"
                    channel.writeAndFlush(channel.allocator.buffer(string: "HTTP/1.1 200 OK\r\nContent-Length: \(text.utf8.count)\r\nConnection: close\r\n\r\n" + text))
                        .whenComplete { _ in channel.close(promise: nil) }
                }
            } else {
                bodyLeft = length
                takeBody(context, rest)
            }
        case .silent:
            break
        case .status(let code):
            let text = "status \(code)"
            _ = write(context, "HTTP/1.1 \(code) Status\r\nContent-Length: \(text.utf8.count)\r\n\r\n" + text)
        case .expectContinue:
            if request.header("Expect")?.lowercased() == "100-continue" { _ = write(context, "HTTP/1.1 100 Continue\r\n\r\n") }
            bodyLeft = Int(request.header("Content-Length") ?? "") ?? 0
            takeBody(context, rest)
        case .headers(let lines, let body):
            _ = write(context, "HTTP/1.1 200 OK\r\n" + lines.map { $0 + "\r\n" }.joined() + "Content-Length: \(body.utf8.count)\r\n\r\n" + body)
        case .headersNamingPort(let lines, let body):
            let port = String(context.channel.localAddress?.port ?? 0)
            let named = lines.map { $0.replacingOccurrences(of: "{port}", with: port) }
            _ = write(context, "HTTP/1.1 200 OK\r\n" + named.map { $0 + "\r\n" }.joined() + "Content-Length: \(body.utf8.count)\r\n\r\n" + body)
        case .informational(let count):
            for _ in 0..<count { _ = write(context, "HTTP/1.1 103 Early Hints\r\nLink: </a.css>; rel=preload\r\n\r\n") }
        case .pushedEvents:
            _ = write(context, "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n")
            onStream(channel)
        case .raw(let text):
            _ = write(context, text)
            onStream(channel)
        case .webSocketEcho(let greeting):
            echoing = true
            _ = write(context, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n" + greeting)
            if !rest.isEmpty { _ = write(context, rest) }
        }
    }

    @discardableResult
    private func write(_ context: ChannelHandlerContext, _ text: String) -> EventLoopFuture<Void> {
        context.writeAndFlush(wrapOutboundOut(context.channel.allocator.buffer(string: text)))
    }
}

/// An https server that accepts TCP at once but does not read a byte, so TLS
/// cannot finish, until `release()`. Then it counts the request body and
/// answers 200 once Content-Length bytes have come.
final class StallingTLSServer: @unchecked Sendable {
    let channel: Channel
    let port: Int
    private let tls: NIOSSLContext
    private let accepted = Mutex<[Channel]>([])
    private let bodyBytes = Mutex(0)

    private init(channel: Channel, port: Int, tls: NIOSSLContext) {
        self.channel = channel
        self.port = port
        self.tls = tls
    }

    static func start(tls: NIOSSLContext) async throws -> StallingTLSServer {
        let box = Mutex<StallingTLSServer?>(nil)
        let channel = try await ServerBootstrap(group: group)
            .childChannelOption(ChannelOptions.autoRead, value: false)
            .childChannelInitializer { channel in
                box.withLock { server in server?.accepted.withLock { $0.append(channel) } }
                return channel.eventLoop.makeSucceededVoidFuture()
            }
            .bind(host: "127.0.0.1", port: 0).get()
        let server = StallingTLSServer(channel: channel, port: try #require(channel.localAddress?.port), tls: tls)
        box.withLock { $0 = server }
        return server
    }

    var connections: Int { accepted.withLock { $0.count } }
    var received: Int { bodyBytes.withLock { $0 } }

    func release() async throws {
        for child in accepted.withLock({ $0 }) {
            let tls = tls
            let counter: @Sendable (Int) -> Void = { [weak self] count in self?.bodyBytes.withLock { $0 += count } }
            try await child.eventLoop.submit {
                try child.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: tls))
                try child.pipeline.syncOperations.addHandler(UploadSink(onBody: counter))
            }.get()
            try await child.setOption(ChannelOptions.autoRead, value: true).get()
            child.read()
        }
    }

    func stop() async {
        for child in accepted.withLock({ $0 }) { try? await child.close() }
        try? await channel.close()
    }
}

private final class UploadSink: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer
    let onBody: (Int) -> Void
    var head = ""
    var left: Int?

    init(onBody: @escaping (Int) -> Void) { self.onBody = onBody }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var bytes = unwrapInboundIn(data)
        if left == nil {
            head += bytes.readString(length: bytes.readableBytes) ?? ""
            guard let end = head.range(of: "\r\n\r\n") else { return }
            let lines = head[..<end.lowerBound].components(separatedBy: "\r\n")
            let length = lines.compactMap { line -> Int? in
                let parts = line.split(separator: ":", maxSplits: 1)
                guard parts.count == 2, parts[0].lowercased() == "content-length" else { return nil }
                return Int(parts[1].trimmingCharacters(in: .whitespaces))
            }.first ?? 0
            let rest = head[end.upperBound...].utf8.count
            left = length - rest
            onBody(rest)
        } else {
            left! -= bytes.readableBytes
            onBody(bytes.readableBytes)
        }
        if left! <= 0 {
            left = -1
            let channel = context.channel
            context.writeAndFlush(wrapOutboundOut(channel.allocator.buffer(string: "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok")))
                .whenComplete { _ in channel.close(promise: nil) }
        }
    }
}

/// Reads through to another file system and notes whether each read ran on
/// an event loop thread.
final class LoopNotingFileSystem: FileSystem, @unchecked Sendable {
    let base: any FileSystem
    private let notes = Mutex<[Bool]>([])
    init(_ base: any FileSystem) { self.base = base }
    var readsOnALoop: [Bool] { notes.withLock { $0 } }

    func read(_ path: String) throws(FileReadFailure) -> Data {
        notes.withLock { $0.append(MultiThreadedEventLoopGroup.currentEventLoop != nil) }
        return try base.read(path)
    }
    func write(_ data: Data, to path: String) throws(FileWriteFailure) { try base.write(data, to: path) }
    func rename(_ path: String, to destination: String) throws(FileWriteFailure) { try base.rename(path, to: destination) }
    func remove(_ path: String) { base.remove(path) }
    func createDirectory(_ path: String) throws(FileWriteFailure) { try base.createDirectory(path) }
}

/// Serves one file whose contents can change, and holds the first read until
/// `release()`.
final class GatedFileSystem: FileSystem, @unchecked Sendable {
    private let state = Mutex<(contents: Data, reads: Int)>((Data(), 0))
    private let gate = DispatchSemaphore(value: 0)
    init(_ contents: Data) { state.withLock { $0.contents = contents } }

    func set(_ contents: Data) { state.withLock { $0.contents = contents } }
    var reads: Int { state.withLock { $0.reads } }
    func release() { gate.signal() }

    func read(_ path: String) throws(FileReadFailure) -> Data {
        let (data, number) = state.withLock { state -> (Data, Int) in
            state.reads += 1
            return (state.contents, state.reads)
        }
        if number == 1 { gate.wait() }
        return data
    }
    func write(_ data: Data, to path: String) throws(FileWriteFailure) {}
    func rename(_ path: String, to destination: String) throws(FileWriteFailure) {}
    func remove(_ path: String) {}
    func createDirectory(_ path: String) throws(FileWriteFailure) {}
}

/// A raw client of the engine's port: sends bytes, keeps what comes back with
/// arrival times, and can start TLS mid-connection as a browser does after CONNECT.
final class TestClient: @unchecked Sendable {
    let channel: Channel
    fileprivate let state = Mutex<(chunks: [(at: UInt64, text: String)], kept: Int, count: Int, closed: Bool)>(([], 0, 0, false))

    private init(channel: Channel) {
        self.channel = channel
    }

    static func connect(port: Int, autoRead: Bool = true) async throws -> TestClient {
        let box = Mutex<TestClient?>(nil)
        let channel = try await ClientBootstrap(group: group)
            .channelInitializer { channel in
                // The client exists before the channel can fire anything: a
                // server that closes on arrival can be read as closed on the
                // event loop before the awaiting task resumes from connect.
                let client = TestClient(channel: channel)
                box.withLock { $0 = client }
                do {
                    try channel.pipeline.syncOperations.addHandler(CollectingHandler { event in client.record(event) })
                    return channel.eventLoop.makeSucceededVoidFuture()
                } catch {
                    return channel.eventLoop.makeFailedFuture(error)
                }
            }
            .channelOption(ChannelOptions.autoRead, value: autoRead)
            .connect(host: "127.0.0.1", port: port).get()
        return try #require(box.withLock { $0 }.flatMap { $0.channel === channel ? $0 : nil })
    }

    fileprivate func record(_ event: CollectingHandler.Event) {
        state.withLock { state in
            switch event {
            case .bytes(let text, let count):
                state.count += count
                // Only the start is kept as text; a bulk body is counted, not stored.
                if state.kept < 64 * 1024 {
                    state.chunks.append((DispatchTime.now().uptimeNanoseconds, text))
                    state.kept += count
                }
            case .closed: state.closed = true
            }
        }
    }

    func send(_ text: String) async throws {
        try await channel.writeAndFlush(channel.allocator.buffer(string: text)).get()
    }

    func send(bytes: [UInt8]) async throws {
        try await channel.writeAndFlush(channel.allocator.buffer(bytes: bytes)).get()
    }

    var text: String { state.withLock { $0.chunks.map(\.text).joined() } }
    var isClosed: Bool { state.withLock { $0.closed } }
    var byteCount: Int { state.withLock { $0.count } }

    func clear() {
        state.withLock {
            $0.chunks.removeAll()
            $0.kept = 0
        }
    }

    @discardableResult
    func waitFor(_ needle: String, timeout: Duration = .seconds(5)) async throws -> String {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            let current = text
            if current.contains(needle) { return current }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw TestFailure.timedOut("\(needle) in \(text)")
    }

    func waitClosed(timeout: Duration = .seconds(5)) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if isClosed { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw TestFailure.timedOut("close")
    }

    func startTLS(trusting roots: [NIOSSLCertificate], serverName: String) async throws {
        var configuration = TLSConfiguration.makeClientConfiguration()
        configuration.trustRoots = .certificates(roots)
        configuration.applicationProtocols = ["http/1.1"]
        let context = try NIOSSLContext(configuration: configuration)
        let channel = channel
        try await channel.eventLoop.submit {
            try channel.pipeline.syncOperations.addHandler(try NIOSSLClientHandler(context: context, serverHostname: serverName), position: .first)
        }.get()
    }

    func close() async {
        try? await channel.close()
    }
}

private final class CollectingHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    enum Event { case bytes(String, Int), closed }
    let onEvent: (Event) -> Void

    init(onEvent: @escaping (Event) -> Void) {
        self.onEvent = onEvent
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let buffer = unwrapInboundIn(data)
        onEvent(.bytes(String(buffer: buffer), buffer.readableBytes))
    }

    func channelInactive(context: ChannelHandlerContext) {
        onEvent(.closed)
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        context.close(promise: nil)
    }
}

/// A CA in a fresh folder, and its certificate as NIOSSL reads it.
struct TestCA {
    let directory: String
    let authority: CertificateAuthority
    let root: NIOSSLCertificate

    static func make() throws -> TestCA {
        let directory = try temporaryDirectory() + "/ca"
        let authority = try CertificateAuthority.create(in: directory)
        let root = try #require(try NIOSSLCertificate.fromPEMFile(CertificateAuthority.certificatePath(in: directory)).first)
        return TestCA(directory: directory, authority: authority, root: root)
    }

    /// A server context for `host` signed by this CA, for a fake real server.
    func serverContext(for host: String) throws -> NIOSSLContext {
        try LeafIssuer(authority: authority) { _ in true }.serverContext(for: host)
    }
}

/// An engine on a fresh config file and CA, stopped when `body` ends.
struct Harness {
    let engine: Engine
    let configPath: String
    let ca: TestCA

    static func with(_ rules: [Rule], options: EngineOptions = EngineOptions(), _ body: (Harness) async throws -> Void) async throws {
        let configPath = try temporaryDirectory() + "/settings.json"
        try writeConfig(rules, to: configPath)
        let ca = try TestCA.make()
        let engine = try await Engine.start(configPath: configPath, authority: ca.authority, options: options)
        do {
            try await body(Harness(engine: engine, configPath: configPath, ca: ca))
        } catch {
            let requests = engine.recentRequests()
            let probes = await loopbackIPv6Probes(requests)
            await engine.stop()
            throw FailureWithRequests(error: error, requests: requests, probes: probes)
        }
        await engine.stop()
    }

    func client() async throws -> TestClient {
        try await TestClient.connect(port: engine.port)
    }

    /// The recent requests once at least `count` are in. A request is logged
    /// when the engine is done with it, which can be after its client has
    /// read the whole answer.
    func requests(count: Int, timeout: Duration = .seconds(5)) async throws -> [RequestRecord] {
        let deadline = ContinuousClock.now + timeout
        while true {
            let records = engine.recentRequests()
            if records.count >= count { return records }
            guard ContinuousClock.now < deadline else { throw TestFailure.timedOut("\(count) requests, have \(records.map(\.url))") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// CONNECT, then TLS that trusts only this engine's CA.
    func tlsClient(host: String, port: Int = 443) async throws -> TestClient {
        let client = try await client()
        try await client.send("CONNECT \(host):\(port) HTTP/1.1\r\nHost: \(host):\(port)\r\n\r\n")
        try await client.waitFor("\r\n\r\n")
        #expect(client.text.hasPrefix("HTTP/1.1 200"))
        client.clear()
        try await client.startTLS(trusting: [ca.root], serverName: host)
        return client
    }
}

/// Maps names to fake servers, as the injected resolver.
func addresses(_ table: [String: Int]) -> @Sendable (String, Int) -> [SocketAddress] {
    { host, port in
        guard let fake = table["\(host):\(port)"], let address = try? SocketAddress(ipAddress: "127.0.0.1", port: fake) else { return [] }
        return [address]
    }
}

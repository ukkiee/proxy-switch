import Foundation
import NIOCore
import NIOPosix
import ProxySwitchCore
import Synchronization

public enum EngineStartError: Error, Equatable, Sendable {
    case config(ConfigLoadFailure)
    case tls(String)
    case listen(String)
}

/// The proxy on one loopback port: PAC file, plain proxy requests, CONNECT,
/// the reach check and the admin paths all share it. A second listener for
/// phones opens on a LAN address only when the owner asks (`PhoneListener`).
public final class Engine: @unchecked Sendable {
    public let port: Int
    public let identity: EngineIdentity
    private let proxy: ProxyContext
    private let group: MultiThreadedEventLoopGroup
    private let server: Channel

    private init(port: Int, proxy: ProxyContext, group: MultiThreadedEventLoopGroup, server: Channel) {
        self.port = port
        self.identity = proxy.identity
        self.proxy = proxy
        self.group = group
        self.server = server
    }

    public var pacURL: String { "http://127.0.0.1:\(port)" + identity.pacPath }
    public var rules: RuleBook { proxy.rules }

    public static func start(configPath: String, authority: CertificateAuthority, options: EngineOptions = EngineOptions(),
                             fileSystem: any FileSystem = LocalFileSystem()) async throws(EngineStartError) -> Engine {
        let (proxy, group, bootstrap) = try prepare(configPath: configPath, authority: authority, options: options, fileSystem: fileSystem)
        do {
            return try finish(proxy: proxy, group: group, server: try await bootstrap.bind(host: "127.0.0.1", port: 0).get())
        } catch let error as EngineStartError {
            try? await group.shutdownGracefully()
            throw error
        } catch {
            try? await group.shutdownGracefully()
            throw .listen(String(describing: error))
        }
    }

    /// For the command's synchronous main.
    public static func startBlocking(configPath: String, authority: CertificateAuthority, options: EngineOptions = EngineOptions(),
                                     fileSystem: any FileSystem = LocalFileSystem()) throws(EngineStartError) -> Engine {
        let (proxy, group, bootstrap) = try prepare(configPath: configPath, authority: authority, options: options, fileSystem: fileSystem)
        do {
            return try finish(proxy: proxy, group: group, server: try bootstrap.bind(host: "127.0.0.1", port: 0).wait())
        } catch let error as EngineStartError {
            try? group.syncShutdownGracefully()
            throw error
        } catch {
            try? group.syncShutdownGracefully()
            throw .listen(String(describing: error))
        }
    }

    private static func prepare(configPath: String, authority: CertificateAuthority, options: EngineOptions,
                                fileSystem: any FileSystem) throws(EngineStartError) -> (ProxyContext, MultiThreadedEventLoopGroup, ServerBootstrap) {
        let book: RuleBook
        switch loadRuleBook(path: configPath, fileSystem: fileSystem) {
        case .success(let loaded): book = loaded
        case .failure(let failure): throw .config(failure)
        }
        let group = MultiThreadedEventLoopGroup(numberOfThreads: max(1, options.eventLoopThreads))
        let proxy: ProxyContext
        do {
            proxy = try ProxyContext(configPath: configPath, book: book, authority: authority, options: options,
                                     identity: .random(), fileSystem: fileSystem, group: group)
        } catch {
            try? group.syncShutdownGracefully()
            throw .tls(String(describing: error))
        }
        let open = ConnectionCount(limit: options.maxClientConnections, reserve: options.reservedConnections)
        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.backlog, value: 256)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(ChannelOptions.socketOption(.tcp_nodelay), value: 1)
            .childChannelInitializer { channel in
                guard let slot = open.enter() else {
                    channel.close(promise: nil)
                    return channel.eventLoop.makeSucceededVoidFuture()
                }
                channel.closeFuture.whenComplete { _ in open.leave(slot) }
                do {
                    try channel.pipeline.syncOperations.addHandler(FirstByteRouter(proxy: proxy, mode: .listener(reserved: slot == .reserved)))
                    return channel.eventLoop.makeSucceededVoidFuture()
                } catch {
                    return channel.eventLoop.makeFailedFuture(error)
                }
            }
        return (proxy, group, bootstrap)
    }

    private static func finish(proxy: ProxyContext, group: MultiThreadedEventLoopGroup, server: Channel) throws(EngineStartError) -> Engine {
        guard let port = server.localAddress?.port else { throw .listen("no local port") }
        return Engine(port: port, proxy: proxy, group: group, server: server)
    }

    /// Reads the settings file again; a file that does not load keeps the
    /// running rules and comes back as the failure.
    public func reload() -> Result<RuleBook, ConfigLoadFailure> {
        proxy.reload()
    }

    /// Oldest first, at most `RequestLog.capacity`.
    public func recentRequests() -> [RequestRecord] {
        proxy.log.records()
    }

    /// Requests per rule id since this engine started; the log's ring does not limit it.
    public func ruleHits() -> [String: RuleHit] {
        proxy.log.ruleHits.snapshot()
    }

    /// The one line the engine prints on stdout once it listens.
    public var readyLine: String {
        let ready = ReadyLine(event: "ready", pid: Int(getpid()), port: port, pacURL: pacURL, engineID: identity.engineID,
                              verifyPath: identity.verifyPath, requestsURL: "http://127.0.0.1:\(port)" + identity.requestsPath,
                              reloadURL: "http://127.0.0.1:\(port)" + identity.reloadPath,
                              phoneURL: "http://127.0.0.1:\(port)" + identity.phonePath,
                              ruleHitsURL: "http://127.0.0.1:\(port)" + identity.ruleHitsPath)
        return AdminJSON.line(ready)
    }

    public func stop() async {
        try? await proxy.phone.close().get()
        try? await server.close()
        try? await group.shutdownGracefully()
    }

    public func stopBlocking() {
        try? proxy.phone.close().wait()
        try? server.close().wait()
        try? group.syncShutdownGracefully()
    }
}

/// Client connections open now, against `EngineOptions.maxClientConnections`
/// and, past it, `EngineOptions.reservedConnections`.
final class ConnectionCount: Sendable {
    enum Slot: Equatable, Sendable { case regular, reserved }

    private let limit: Int
    private let reserve: Int
    private let count = Mutex((regular: 0, reserved: 0))

    init(limit: Int, reserve: Int) {
        self.limit = limit
        self.reserve = reserve
    }

    /// nil when both are full; the caller then closes the connection.
    func enter() -> Slot? {
        count.withLock { count in
            if count.regular < limit {
                count.regular += 1
                return .regular
            }
            guard count.reserved < reserve else { return nil }
            count.reserved += 1
            return .reserved
        }
    }

    func leave(_ slot: Slot) {
        count.withLock { count in
            switch slot {
            case .regular: count.regular -= 1
            case .reserved: count.reserved -= 1
            }
        }
    }
}

struct ReadyLine: Encodable {
    let event: String
    let pid: Int
    let port: Int
    let pacURL: String
    let engineID: String
    let verifyPath: String
    let requestsURL: String
    let reloadURL: String
    let phoneURL: String
    let ruleHitsURL: String
}

/// JSON bodies of the engine's own answers.
enum AdminJSON {
    static func encode<T: Encodable>(_ value: T) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return (try? encoder.encode(value)) ?? Data("{}".utf8)
    }

    static func line<T: Encodable>(_ value: T) -> String {
        String(decoding: encode(value), as: UTF8.self)
    }

    static func requests(_ records: [RequestRecord]) -> Data {
        struct Body: Encodable { let requests: [RequestRecord] }
        return encode(Body(requests: records))
    }

    static func reloaded(ruleCount: Int) -> Data {
        struct Body: Encodable { let reloaded: Bool; let ruleCount: Int }
        return encode(Body(reloaded: true, ruleCount: ruleCount))
    }

    static func reloadFailed(_ failure: ConfigLoadFailure) -> Data {
        struct Body: Encodable { let reloaded: Bool; let error: FailureBody }
        return encode(Body(reloaded: false, error: FailureBody(failure)))
    }

    static func verified(engineID: String) -> Data {
        struct Body: Encodable { let app: String; let engineID: String }
        return encode(Body(app: "Proxy Switch", engineID: engineID))
    }
}

/// A config failure as JSON: a stable `kind` to branch on, the path, and a
/// detail for people.
struct FailureBody: Encodable {
    let kind: String
    let path: String
    let detail: String

    init(_ failure: ConfigLoadFailure) {
        switch failure {
        case .missing(let path): (kind, self.path, detail) = ("configMissing", path, "no file at this path")
        case .unreadable(let path, let code): (kind, self.path, detail) = ("configUnreadable", path, String(cString: strerror(code)))
        case .invalid(let path, let error): (kind, self.path, detail) = ("configInvalid", path, String(describing: error))
        case .ruleProblems(let path, let problems):
            (kind, self.path, detail) = ("configInvalid", path, problems.map { "rule \($0.index) (\($0.id)): \($0.reason)" }.joined(separator: "; "))
        }
    }

    init(kind: String, path: String, detail: String) {
        (self.kind, self.path, self.detail) = (kind, path, detail)
    }
}

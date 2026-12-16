import Foundation
import NIOCore
import NIOSSL
import ProxySwitchCore
import SwiftASN1
import X509
import Synchronization

/// The random names one engine run answers to. A new PAC path each run keeps
/// browsers from using a cached PAC file; the admin token keeps other local
/// pages and processes from reading the log or reloading the rules.
public struct EngineIdentity: Equatable, Sendable {
    public let engineID: String
    public let pacToken: String
    public let adminToken: String

    public var verifyPath: String { "/.well-known/proxy-switch/" + engineID }
    public var pacPath: String { "/" + pacToken + ".pac" }
    public var requestsPath: String { "/" + adminToken + "/requests" }
    public var reloadPath: String { "/" + adminToken + "/reload" }
    /// GET the requests per rule since this engine started (`RuleHits`).
    public var ruleHitsPath: String { "/" + adminToken + "/rule-hits" }
    /// GET the phone listener's state, PUT to open it, DELETE to close it.
    public var phonePath: String { "/" + adminToken + "/phone" }
    public var phonePairingPath: String { phonePath + "/" + PhoneLink.adminPairingComponent }
    public var phoneRevokePath: String { phonePath + "/" + PhoneLink.adminRevokeComponent }

    public static func random() -> EngineIdentity {
        EngineIdentity(engineID: randomHex(bytes: 16), pacToken: randomHex(bytes: 16), adminToken: randomHex(bytes: 16))
    }
}

public enum ConfigLoadFailure: Error, Equatable, Sendable {
    case missing(path: String)
    case unreadable(path: String, code: Int32)
    case invalid(path: String, error: ConfigFileError)
    case ruleProblems(path: String, problems: [RuleProblem])
}

/// Reads and checks the settings file the way the engine runs on it.
public func loadRuleBook(path: String, fileSystem: any FileSystem = LocalFileSystem()) -> Result<RuleBook, ConfigLoadFailure> {
    switch ConfigStore(fileSystem: fileSystem, path: path).load() {
    case .missing:
        return .failure(.missing(path: path))
    case .unreadable(.notFound):
        return .failure(.missing(path: path))
    case .unreadable(.failed(let code)):
        return .failure(.unreadable(path: path, code: code))
    case .invalid(let error):
        return .failure(.invalid(path: path, error: error))
    case .loaded(let config):
        do {
            return .success(try RuleBook(config))
        } catch {
            return .failure(.ruleProblems(path: path, problems: error.problems))
        }
    }
}

public struct EngineOptions: Sendable {
    public var eventLoopThreads = 2
    public var localConnectTimeout: TimeAmount = .seconds(3)
    public var remoteConnectTimeout: TimeAmount = .seconds(10)
    /// From a client connecting (or a CONNECT being answered) to its first
    /// request head; covers the client's TLS handshake inside a CONNECT.
    public var firstRequestTimeout: TimeAmount = .seconds(30)
    /// For an https target's TLS handshake, after TCP connected.
    public var tlsHandshakeTimeout: TimeAmount = .seconds(15)
    /// From the whole request being sent to the target's response head. Long:
    /// a dev server compiling a page on first load answers only when done.
    /// Nothing times out once the head is in: SSE and WebSocket stay open.
    public var responseHeadTimeout: TimeAmount = .seconds(180)
    /// Between requests on a kept-alive client connection.
    public var keepAliveIdleTimeout: TimeAmount = .seconds(60)
    /// While a request body is being read, the longest wait for its next
    /// bytes. Not counted while the engine itself holds reads back.
    public var requestBodyIdleTimeout: TimeAmount = .seconds(30)
    /// 1xx heads relayed for one request before the target is given up on.
    public var maxInformationalResponses = 10
    /// Client connections open at once; one more is closed on arrival. Each
    /// proxied one also holds an upstream socket, and the default open-file
    /// limit for a login session is 256.
    public var maxClientConnections = 100
    /// Let in past `maxClientConnections` for the engine's own paths only:
    /// the PAC file, the admin paths and the reach check. Any other first
    /// request on one closes it, and each carries one request. Streams that
    /// fill the limit would otherwise block the reach check after a wake, and
    /// a failed check stops the engine with those streams on it.
    public var reservedConnections = 4
    /// `PhoneLink.unpairedConnectionLifetime`; tests shorten it.
    public var unpairedPhoneConnectionLifetime: TimeAmount = .seconds(PhoneLink.unpairedConnectionLifetime.components.seconds)
    /// Where a server name resolves, for every host other than a local target.
    /// nil uses the system resolver. Tests point real-server names at fakes.
    public var realServerAddresses: (@Sendable (_ host: String, _ port: Int) -> [SocketAddress])?
    /// The roots upstream https certificates are checked against. Tests add a
    /// fake real server's root; verification itself cannot be turned off.
    public var upstreamTrustRoots: NIOSSLTrustRoots = .default
    /// Given the rules file's language on start and on every reload. Tests
    /// watch it here: the process-wide pick it sets by default is shared by
    /// every test running beside them.
    public var followLanguage: @Sendable (LanguageChoice) -> Void = { Language.follow($0) }

    public init() {}
}

/// What every connection's handlers share. Rules change on reload; the rest
/// is fixed for the run.
final class ProxyContext: @unchecked Sendable {
    let configPath: String
    let identity: EngineIdentity
    let options: EngineOptions
    let log = RequestLog()
    let upstreamTLS: NIOSSLContext
    let issuer: LeafIssuer
    /// The CA's public certificate, the one thing a phone downloads. Made
    /// from the loaded certificate, never read from a path.
    let certificateDER: [UInt8]
    let phone: PhoneListener
    private let book: RuleBox
    private let fileSystem: any FileSystem
    /// Held from reading the file to swapping the rules, so a reload that
    /// started earlier can never land after a later one.
    private let reloading = NSLock()

    init(configPath: String, book: RuleBook, authority: CertificateAuthority, options: EngineOptions,
         identity: EngineIdentity, fileSystem: any FileSystem, group: EventLoopGroup) throws {
        self.configPath = configPath
        var serializer = DER.Serializer()
        try serializer.serialize(authority.certificate)
        certificateDER = serializer.serializedBytes
        phone = PhoneListener(group: group)
        self.identity = identity
        self.options = options
        self.fileSystem = fileSystem
        options.followLanguage(book.config.language)
        let box = RuleBox(book)
        self.book = box
        var tls = TLSConfiguration.makeClientConfiguration()
        tls.trustRoots = options.upstreamTrustRoots
        tls.applicationProtocols = ["http/1.1"]
        upstreamTLS = try NIOSSLContext(configuration: tls)
        issuer = try LeafIssuer(authority: authority) { host in box.current.routes(host: host) }
    }

    var rules: RuleBook { book.current }

    /// A file that does not load leaves the running rules in place. Blocks on
    /// file reading and regex compiling: never call it on an event loop.
    func reload() -> Result<RuleBook, ConfigLoadFailure> {
        reloading.lock()
        defer { reloading.unlock() }
        let loaded = loadRuleBook(path: configPath, fileSystem: fileSystem)
        if case .success(let fresh) = loaded {
            options.followLanguage(fresh.config.language)
            book.replace(with: fresh)
            log.ruleHits.keep(only: Set(fresh.config.rules.map(\.id)))
        }
        return loaded
    }
}

/// The running rules, read by every request and swapped whole on reload.
final class RuleBox: Sendable {
    private let book: Mutex<RuleBook>
    init(_ book: RuleBook) { self.book = Mutex(book) }
    var current: RuleBook { book.withLock { $0 } }
    func replace(with fresh: RuleBook) { book.withLock { $0 = fresh } }
}

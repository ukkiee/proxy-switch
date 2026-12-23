import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import NIOTLS
import ProxySwitchCore

/// Where an upstream connection goes.
enum Endpoint {
    /// Tried in order; the first that connects is used.
    case addresses([SocketAddress])
    /// Resolved by NIO, which tries the name's addresses itself.
    case name(host: String, port: Int)

    struct NoAddress: Error {}
    /// Every address the target has is this Mac's own (`ThisMac`).
    struct OnThisMac: Error {}
    /// The socket connected to itself: nothing listened on the address, and
    /// the kernel picked the target port as the source port (TCP
    /// simultaneous open). Possible on any port in the ephemeral range.
    struct SelfConnected: Error {}

    /// A local target listens on IPv6, IPv4, or both: Vite's default is ::1 only.
    static func local(port: Int) -> Endpoint {
        .addresses(["::1", "127.0.0.1"].compactMap { try? SocketAddress(ipAddress: $0, port: port) })
    }

    static func realServer(host: String, port: Int, options: EngineOptions) -> Endpoint {
        if let resolve = options.realServerAddresses { return .addresses(resolve(host, port)) }
        return .name(host: host, port: port)
    }

    /// What the error page lists as tried.
    var tried: [String] {
        switch self {
        case .addresses(let list): list.compactMap(\.ipAddress)
        case .name: []
        }
    }

    /// `offMacOnly`: the addresses that reach this Mac itself are dropped
    /// before connecting. A name is then looked up here, not by NIO, so the
    /// addresses checked are the ones connected to, and they are tried in
    /// order rather than raced.
    func connect(on eventLoop: EventLoop, timeout: TimeAmount, autoRead: Bool = true, offMacOnly: Bool = false,
                 initializer: @escaping (Channel) -> EventLoopFuture<Void>) -> EventLoopFuture<Channel> {
        guard offMacOnly else { return connectNow(on: eventLoop, timeout: timeout, autoRead: autoRead, initializer: initializer) }
        return resolved(on: eventLoop).flatMap { found in
            guard !found.isEmpty else { return eventLoop.makeFailedFuture(NoAddress()) }
            let own = ThisMac.ownAddresses()
            let elsewhere = found.filter { !ThisMac.holds($0, own: own) }
            guard !elsewhere.isEmpty else { return eventLoop.makeFailedFuture(OnThisMac()) }
            return Endpoint.addresses(elsewhere).connectNow(on: eventLoop, timeout: timeout, autoRead: autoRead, initializer: initializer)
        }
    }

    private func resolved(on eventLoop: EventLoop) -> EventLoopFuture<[SocketAddress]> {
        switch self {
        case .addresses(let list):
            return eventLoop.makeSucceededFuture(list)
        case .name(let host, let port):
            if let literal = try? SocketAddress(ipAddress: host, port: port) { return eventLoop.makeSucceededFuture([literal]) }
            return NIOThreadPool.singleton.runIfActive(eventLoop: eventLoop) { try Self.lookUp(host: host, port: port) }
        }
    }

    /// The system resolver's TCP addresses for `host`, in its order. Blocks.
    static func lookUp(host: String, port: Int) throws -> [SocketAddress] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &result) == 0, let first = result else { throw NoAddress() }
        defer { freeaddrinfo(result) }
        var found: [SocketAddress] = []
        for entry in sequence(first: first, next: { $0.pointee.ai_next }) {
            guard let address = entry.pointee.ai_addr else { continue }
            switch Int32(address.pointee.sa_family) {
            case AF_INET:
                found.append(SocketAddress(UnsafeRawPointer(address).load(as: sockaddr_in.self), host: host))
            case AF_INET6:
                found.append(SocketAddress(UnsafeRawPointer(address).load(as: sockaddr_in6.self), host: host))
            default:
                continue
            }
        }
        return found
    }

    private func connectNow(on eventLoop: EventLoop, timeout: TimeAmount, autoRead: Bool,
                            initializer: @escaping (Channel) -> EventLoopFuture<Void>) -> EventLoopFuture<Channel> {
        func bootstrap() -> ClientBootstrap {
            ClientBootstrap(group: eventLoop)
                .connectTimeout(timeout)
                .channelOption(ChannelOptions.socketOption(.tcp_nodelay), value: 1)
                .channelOption(ChannelOptions.autoRead, value: autoRead)
                .channelInitializer { channel in
                    do {
                        try channel.pipeline.syncOperations.addHandler(SelfConnectGuard())
                    } catch {
                        return channel.eventLoop.makeFailedFuture(error)
                    }
                    return initializer(channel)
                }
        }
        switch self {
        case .name(let host, let port):
            return Self.rejectingSelfConnect(bootstrap().connect(host: host, port: port))
        case .addresses(let list):
            guard let first = list.first else { return eventLoop.makeFailedFuture(NoAddress()) }
            var attempt = Self.rejectingSelfConnect(bootstrap().connect(to: first))
            for address in list.dropFirst() {
                attempt = attempt.flatMapError { _ in Self.rejectingSelfConnect(bootstrap().connect(to: address)) }
            }
            return attempt
        }
    }

    /// A self-connected socket would read back its own request as the
    /// response, so it counts as a failed connect and the next address is
    /// tried. Runs on the channel's loop as soon as the connect completes,
    /// before the caller sees the channel.
    private static func rejectingSelfConnect(_ connected: EventLoopFuture<Channel>) -> EventLoopFuture<Channel> {
        connected.flatMapThrowing { channel in
            let operations = channel.pipeline.syncOperations
            let guardHandler = try operations.handler(type: SelfConnectGuard.self)
            if let local = channel.localAddress, local == channel.remoteAddress {
                guardHandler.rejected = true
                channel.close(promise: nil)
                throw SelfConnected()
            }
            operations.removeHandler(guardHandler, promise: nil)
            return channel
        }
    }
}

/// First on an upstream channel until its connect is checked. Once the
/// channel is rejected, its close and errors stop here: the handlers behind
/// it would take them for the target closing and answer the client.
private final class SelfConnectGuard: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer
    var rejected = false

    func channelActive(context: ChannelHandlerContext) {
        if !rejected { context.fireChannelActive() }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        if !rejected { context.fireChannelRead(data) }
    }

    func channelInactive(context: ChannelHandlerContext) {
        if !rejected { context.fireChannelInactive() }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        if !rejected { context.fireErrorCaught(error) }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if !rejected { context.fireUserInboundEventTriggered(event) }
    }
}

/// Addresses that reach this Mac itself: loopback, unspecified, link-local,
/// and those of its own interfaces, also inside an IPv4-mapped or NAT64
/// IPv6 address.
enum ThisMac {
    /// Every interface's address now, as raw bytes (4 or 16).
    static func ownAddresses() -> [[UInt8]] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var found: [[UInt8]] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let address = entry.pointee.ifa_addr else { continue }
            switch Int32(address.pointee.sa_family) {
            case AF_INET:
                let v4 = UnsafeRawPointer(address).load(as: sockaddr_in.self)
                found.append(withUnsafeBytes(of: v4.sin_addr) { Array($0) })
            case AF_INET6:
                let v6 = UnsafeRawPointer(address).load(as: sockaddr_in6.self)
                found.append(withUnsafeBytes(of: v6.sin6_addr) { Array($0) })
            default:
                continue
            }
        }
        return found
    }

    static func holds(_ address: SocketAddress, own: [[UInt8]]) -> Bool {
        switch address {
        case .v4(let v4): return holdsIPv4(withUnsafeBytes(of: v4.address.sin_addr) { Array($0) }, own: own)
        case .v6(let v6): return holdsIPv6(withUnsafeBytes(of: v6.address.sin6_addr) { Array($0) }, own: own)
        case .unixDomainSocket: return true
        }
    }

    private static func holdsIPv4(_ bytes: [UInt8], own: [[UInt8]]) -> Bool {
        // 0/8 includes 0.0.0.0, which a connect takes as this host.
        bytes[0] == 127 || bytes[0] == 0 || (bytes[0] == 169 && bytes[1] == 254) || own.contains(bytes)
    }

    private static func holdsIPv6(_ bytes: [UInt8], own: [[UInt8]]) -> Bool {
        let mapped: [UInt8] = Array(repeating: 0, count: 10) + [0xff, 0xff]
        let nat64: [UInt8] = [0x00, 0x64, 0xff, 0x9b] + Array(repeating: 0, count: 8)
        if Array(bytes[0..<12]) == mapped || Array(bytes[0..<12]) == nat64 { return holdsIPv4(Array(bytes[12...]), own: own) }
        // ::/96 holds :: and ::1 and the old IPv4-compatible form.
        if bytes[0..<12].allSatisfy({ $0 == 0 }) { return true }
        if bytes[0] == 0xfe, bytes[1] & 0xc0 == 0x80 { return true }
        return own.contains(bytes)
    }
}

/// Everything decided about one proxied request before connecting.
struct UpstreamPlan {
    let endpoint: Endpoint
    /// A phone's request to the host it named: `Endpoint.connect`'s `offMacOnly`.
    let offMacOnly: Bool
    let timeout: TimeAmount
    let tls: (context: NIOSSLContext, serverName: String?)?
    let head: HTTPRequestHead
    let isUpgrade: Bool
    let isLocal: Bool
    let kind: RequestRecord.Kind
    let rule: RequestRecord.RuleName?
    /// scheme://authority of where it goes, for the log and the error page.
    let target: String
    let logURL: String
    /// The rule's response changes, a forward or a passthrough rule's; nil
    /// when there are none.
    let response: ResponsePlan?
    /// The rule's body, sent in place of the client's (`HeaderPlan.body`);
    /// `head` already carries its framing.
    let requestBody: RequestBodyPlan?
    /// The rules that decided this request: a rewritten Location is checked
    /// against them (`RuleBook.responseHead`).
    let rules: RuleBook
    /// The browser's headers before the rule changed them, for CORS to
    /// judge the page that asked.
    let requestHeaders: [HTTPHeaderField]
    /// How long to wait before connecting, or before the forced answer.
    let delay: TimeAmount?
    /// The headers of the engine's own 204 to a CORS preflight, in place of
    /// the target's answer and of the forced one.
    let preflight: [HTTPHeaderField]?
    /// The engine's own answer in place of the target's.
    let forced: ForcedAnswer?
    /// What was known of the request's GraphQL name when this was decided.
    let graphQL: GraphQLRequestName

    struct ForcedAnswer {
        let status: HTTPResponseStatus
        let headers: [HTTPHeaderField]
        /// `Rule.forcedBody`; its length is already in `headers`.
        let body: String?
    }

    enum Routing {
        case upstream(UpstreamPlan)
        /// Nowhere to send it (`Decision.undecidable`); the caller answers it.
        case undecidable(RuleRef, Undecidable)
        /// The rules need the request's GraphQL name (`Decision.needsGraphQLName`);
        /// the caller finds it and asks again with the same rules.
        case needsGraphQLName(RuleRef)
    }

    /// `fromPhone`: the request came in on the phone listener. Where it goes
    /// to the host it names (a passthrough rule, or a rule host's path no
    /// rule matched), that host must not be this Mac: its services that
    /// listen on loopback only were never open to the LAN. A forward rule's
    /// target, localhost included, is chosen by the user and stays reachable.
    static func route(_ clientHead: HTTPRequestHead, url: RequestURL, graphQL name: GraphQLRequestName = .unread, rules: RuleBook, options: EngineOptions,
                      upstreamTLS: NIOSSLContext, fromPhone: Bool) -> Routing {
        let upgrade = url.scheme.isWebSocket
        var fields = requestFieldsWithoutHopByHop(clientHead.headers, keepUpgrade: upgrade)
        let asSent = fields
        var response: ResponsePlan?
        var requestBody: RequestBodyPlan?
        var scheme = url.scheme
        var host = url.host
        var port = url.port
        var path = url.path
        var query = url.query
        var kind = RequestRecord.Kind.noMatch
        var rule: RequestRecord.RuleName?
        var local = false
        var delay: TimeAmount?
        var preflight: [HTTPHeaderField]?
        var forced: ForcedAnswer?
        /// What a rule that took the request does with it, forward or passthrough.
        func take(_ forwarding: Forwarding) {
            fields = forwarding.headers.apply(to: fields)
            requestBody = forwarding.headers.body
            if !forwarding.response.changesNothing { response = forwarding.response }
            rule = RequestRecord.RuleName(id: forwarding.rule.id, name: forwarding.rule.name)
            delay = forwarding.delayMilliseconds.map { .milliseconds(Int64($0)) }
            switch forwarding.answer(method: clientHead.method.rawValue, requestHeaders: asSent) {
            case .preflight(let headers):
                preflight = headers
            case .forced(let status, let body):
                forced = ForcedAnswer(status: HTTPResponseStatus(statusCode: status),
                                      headers: forwarding.response.forcedAnswer(status: status, body: body, requestHeaders: asSent),
                                      body: body)
            case .target:
                break
            }
        }
        switch rules.decide(url, method: clientHead.method.rawValue, headers: asSent, graphQL: name) {
        case .forward(let forwarding):
            let destination = forwarding.destination
            take(forwarding)
            (scheme, host, port, path, query) = (destination.scheme, destination.host, destination.port, destination.path, destination.query)
            kind = .forward
            // Core names every local target "localhost"; a remote "localhost"
            // target is the same machine and gets the same two tries.
            local = destination.host == "localhost"
        case .passthrough(let forwarding):
            // Scheme, host, port, path and query stay the request's own.
            take(forwarding)
            kind = .passthrough
        case .noMatch:
            break
        case .undecidable(let ref, let why):
            return .undecidable(ref, why)
        case .needsGraphQLName(let ref):
            return .needsGraphQLName(ref)
        }
        if !fields.contains(where: { $0.name.lowercased() == "host" }) {
            fields.insert(HTTPHeaderField(name: "Host", value: url.authority), at: 0)
        }
        if requestBody == nil, let framing = bodyFraming(clientHead.headers) { fields.append(framing) }
        // One upstream connection per request: nothing to pool or to reuse wrongly.
        fields.append(HTTPHeaderField(name: "Connection", value: upgrade ? "Upgrade" : "close"))
        var uri = path
        if let query { uri += "?" + query }
        let head = HTTPRequestHead(version: .http1_1, method: clientHead.method, uri: uri,
                                   headers: HTTPHeaders(fields.map { ($0.name, $0.value) }))
        let authority = RequestURL(scheme: scheme, host: host, port: port)?.authority ?? host
        let endpoint = local ? Endpoint.local(port: port) : Endpoint.realServer(host: host, port: port, options: options)
        let isIP = (try? SocketAddress(ipAddress: host, port: port)) != nil
        return .upstream(UpstreamPlan(
            endpoint: endpoint,
            offMacOnly: fromPhone && (kind == .passthrough || kind == .noMatch),
            timeout: local ? options.localConnectTimeout : options.remoteConnectTimeout,
            tls: scheme.isSecure ? (upstreamTLS, isIP ? nil : host) : nil,
            head: head,
            isUpgrade: upgrade,
            isLocal: local,
            kind: kind,
            rule: rule,
            target: scheme.rawValue + "://" + authority,
            logURL: ProxySwitchEngine.logURL(url),
            response: response,
            requestBody: requestBody,
            rules: rules,
            requestHeaders: asSent,
            delay: delay,
            preflight: preflight,
            forced: forced,
            graphQL: name
        ))
    }
}

/// Hop-by-hop request headers (RFC 9110 7.6.1), those the Connection header
/// names, and the body framing, which `bodyFraming` writes anew.
func requestFieldsWithoutHopByHop(_ headers: HTTPHeaders, keepUpgrade: Bool) -> [HTTPHeaderField] {
    var drop: Set<String> = ["connection", "keep-alive", "proxy-connection", "proxy-authorization", "te", "trailer", "upgrade"]
    for token in headers[canonicalForm: "connection"] { drop.insert(token.lowercased()) }
    drop.remove("host")
    drop.formUnion(["content-length", "transfer-encoding"])
    if keepUpgrade { drop.remove("upgrade") }
    return headers.compactMap { drop.contains($0.name.lowercased()) ? nil : HTTPHeaderField(name: $0.name, value: $0.value) }
}

/// The framing the front decoder read the body with, as one header for the
/// target: a Transfer-Encoding means it read chunks, else Content-Length, else
/// no body. Only a plain "chunked" gets here (`hasOnlyChunkedCoding`): the
/// decoder takes the chunks off and leaves any other coding in the bytes.
/// The client's own text is never copied: NIO's encoder frames a GET as
/// chunked only when the value is exactly "chunked".
func bodyFraming(_ headers: HTTPHeaders) -> HTTPHeaderField? {
    if headers.contains(name: "transfer-encoding") { return HTTPHeaderField(name: "Transfer-Encoding", value: "chunked") }
    if let length = headers.first(name: "content-length") { return HTTPHeaderField(name: "Content-Length", value: length) }
    return nil
}

/// True with no Transfer-Encoding or with exactly one coding, chunked. Any
/// other list ("gzip, chunked") would reach the target as decoded chunks of
/// still-encoded bytes under a header that no longer names the coding.
func hasOnlyChunkedCoding(_ headers: HTTPHeaders) -> Bool {
    let codings = headers[canonicalForm: "transfer-encoding"]
    return codings.isEmpty || codings.map { $0.lowercased() } == ["chunked"]
}

func responseHeadersWithoutHopByHop(_ headers: HTTPHeaders, keepAlive: Bool) -> HTTPHeaders {
    var drop: Set<String> = ["connection", "keep-alive", "proxy-connection", "proxy-authenticate", "te", "trailer", "upgrade"]
    for token in headers[canonicalForm: "connection"] { drop.insert(token.lowercased()) }
    drop.subtract(["content-length", "transfer-encoding"])
    var out = HTTPHeaders(headers.compactMap { drop.contains($0.name.lowercased()) ? nil : ($0.name, $0.value) })
    if !keepAlive { out.add(name: "Connection", value: "close") }
    return out
}

/// One request sent upstream and its response streamed back. Response parts
/// are flushed as they arrive (SSE); when the client cannot take more, the
/// upstream is not read until it can, and the same holds the other way for a
/// request body.
final class ProxyExchange: Exchange {
    private weak var front: FrontHandler?
    private let plan: UpstreamPlan
    private let clientHead: HTTPRequestHead
    /// Some time ago when the body was held for a GraphQL name first.
    private let arrival: Arrival
    private let log: RequestLog
    private var upstream: Channel?
    private var upstreamHandler: UpstreamHandler?
    private var pending: [HTTPClientRequestPart] = []
    private var responseStarted = false
    private var upgraded = false
    private var done = false
    private var status: Int?
    /// False for an https target until its TLS handshake is done: NIOSSL keeps
    /// writes made before then in memory, out of reach of `isWritable`.
    private var upstreamReady: Bool
    /// Its last part was handed to the upstream channel, which may still hold it.
    private var requestSent = false
    /// The channel wrote it out: a TLS handshake that failed or never ended,
    /// or a failed write, leaves this false.
    private var requestDelivered = false
    /// The engine gave the client its "100 Continue".
    private var toldToSend: Bool
    private var keepClient: Bool
    private var handshakeTimer: Scheduled<Void>?
    private var responseTimer: Scheduled<Void>?
    /// The rule's delay, running before the connect starts.
    private var delayTimer: Scheduled<Void>?
    private var informationalCount = 0
    /// What `RuleBook.responseHead` made of the response body; nil until a
    /// response head came, or with no response plan.
    private var responseBody: ResponseBodyOutcome?

    struct TLSTimeout: Error {}
    struct NoResponse: Error {}
    struct TooManyInformational: Error {}

    /// `toldToSend`: the client already got its "100 Continue".
    init(front: FrontHandler, plan: UpstreamPlan, clientHead: HTTPRequestHead, arrival: Arrival, toldToSend: Bool = false) {
        self.front = front
        self.plan = plan
        self.clientHead = clientHead
        self.arrival = arrival
        self.toldToSend = toldToSend
        self.log = front.proxy.log
        self.upstreamReady = plan.tls == nil
        // A WebSocket request's decoder stopped at its end; unless it upgrades,
        // the connection cannot carry another request.
        self.keepClient = clientHead.isKeepAlive && !plan.isUpgrade
    }

    private var options: EngineOptions? { front?.proxy.options }

    private var isHEAD: Bool { clientHead.method == .HEAD }

    override var holdsClientReads: Bool {
        guard let upstream, upstreamReady else { return true }
        return !upstream.isWritable
    }

    /// The head goes into `pending` at once, so body parts that arrive
    /// during the rule's delay queue behind it; reads stay held until the
    /// upstream is up, which also stops the body clock for the wait.
    func connect(on eventLoop: EventLoop) {
        var head = plan.head
        // The client was told to send already: the body follows at once, and
        // a target has no say left in whether it should.
        if toldToSend { head.headers.remove(name: "expect") }
        pending.append(.head(head))
        // The target never sees this expectation (the rule replaces the body
        // or drops the header), so nothing else would tell the client to send
        // the body it holds back.
        if !toldToSend, clientHead.waitsForContinue, !plan.head.expectsContinue {
            toldToSend = true
            front?.sendContinue()
        }
        guard let delay = plan.delay else {
            startConnect(on: eventLoop)
            return
        }
        delayTimer = eventLoop.scheduleTask(in: delay) { [weak self] in
            guard let self, !self.done else { return }
            self.delayTimer = nil
            self.startConnect(on: eventLoop)
        }
    }

    private func startConnect(on eventLoop: EventLoop) {
        let tls = plan.tls
        plan.endpoint.connect(on: eventLoop, timeout: plan.timeout, offMacOnly: plan.offMacOnly) { [weak self] channel in
            let handler = UpstreamHandler(exchange: self)
            do {
                let operations = channel.pipeline.syncOperations
                if let tls {
                    try operations.addHandler(try NIOSSLClientHandler(context: tls.context, serverHostname: tls.serverName))
                }
                try operations.addHandler(HTTPRequestEncoder(), name: HandlerName.requestEncoder)
                try operations.addHandler(ByteToMessageHandler(HTTPResponseDecoder(leftOverBytesStrategy: .forwardBytes, informationalResponseStrategy: .forward, limitConfiguration: .init()), maximumBufferSize: nil),
                                          name: HandlerName.responseDecoder)
                try operations.addHandler(handler)
                return channel.eventLoop.makeSucceededVoidFuture()
            } catch {
                return channel.eventLoop.makeFailedFuture(error)
            }
        }.whenComplete { [weak self] result in
            guard let self, !self.done else {
                if case .success(let channel) = result { channel.close(promise: nil) }
                return
            }
            switch result {
            case .success(let channel): self.connected(channel)
            case .failure(let error): self.fail(error, connecting: true)
            }
        }
    }

    private func connected(_ channel: Channel) {
        upstream = channel
        upstreamHandler = try? channel.pipeline.syncOperations.handler(type: UpstreamHandler.self)
        send(pending, on: channel)
        pending.removeAll()
        if !upstreamReady, let timeout = options?.tlsHandshakeTimeout {
            handshakeTimer = channel.eventLoop.scheduleTask(in: timeout) { [weak self] in
                guard let self, !self.upstreamReady else { return }
                self.fail(TLSTimeout(), connecting: false)
            }
        }
        startResponseTimerIfDue()
        front?.resumeReads()
    }

    private func send(_ parts: [HTTPClientRequestPart], on channel: Channel) {
        for part in parts {
            guard case .end = part else {
                channel.write(part, promise: nil)
                continue
            }
            requestSent = true
            let written = channel.eventLoop.makePromise(of: Void.self)
            written.futureResult.whenSuccess { [weak self] in self?.requestDelivered = true }
            channel.write(part, promise: written)
        }
        channel.flush()
    }

    func upstreamHandshakeDone() {
        upstreamReady = true
        handshakeTimer?.cancel()
        handshakeTimer = nil
        front?.resumeReads()
    }

    /// Runs from the whole request being handed to the target until its
    /// response head; a target still reading a long upload is not timed.
    private func startResponseTimerIfDue() {
        guard requestSent, !responseStarted, responseTimer == nil, let upstream, let timeout = options?.responseHeadTimeout else { return }
        responseTimer = upstream.eventLoop.scheduleTask(in: timeout) { [weak self] in
            guard let self, !self.responseStarted else { return }
            self.fail(NoResponse(), connecting: false)
        }
    }

    private func stopTimers() {
        delayTimer?.cancel()
        delayTimer = nil
        handshakeTimer?.cancel()
        responseTimer?.cancel()
        handshakeTimer = nil
        responseTimer = nil
    }

    /// With a replaced body the client's body is read and dropped, and its
    /// end sends the rule's body: the client's request is then whole on the
    /// connection, which can carry the next one.
    override func clientPart(_ part: HTTPServerRequestPart) {
        let out: [HTTPClientRequestPart]
        switch (part, plan.requestBody) {
        case (.head, _): return
        case (.body, .some): return
        case (.body(let bytes), nil): out = [.body(.byteBuffer(bytes))]
        case (.end, .some(let body)): out = [.body(.byteBuffer(ByteBuffer(string: body.text))), .end(nil)]
        case (.end(let trailers), nil): out = [.end(trailers)]
        }
        guard let upstream else {
            pending += out
            return
        }
        send(out, on: upstream)
        startResponseTimerIfDue()
    }

    override func clientWritable() {
        upstreamHandler?.resume()
    }

    override func clientFailed(_ why: RequestFailure) -> Bool {
        guard !done, let front else { return false }
        done = true
        stopTimers()
        if !responseStarted { status = why.toClient.map { Int($0.status.code) } }
        record(failure: why)
        upstream?.close(promise: nil)
        if responseStarted {
            front.closeAfterWrites()
        } else {
            front.sendFailure(why)
        }
        return true
    }

    func upstreamWritable() {
        front?.resumeReads()
    }

    override func cancel() {
        guard !done else { return }
        done = true
        stopTimers()
        record(failure: .clientClosed)
        upstream?.close(promise: nil)
    }

    // MARK: Response

    func responseHead(_ head: HTTPResponseHead) {
        guard !done, let front else { return }
        let code = head.status.code
        if (100..<200).contains(code), code != 101 {
            informationalCount += 1
            if informationalCount > (options?.maxInformationalResponses ?? 0) {
                fail(TooManyInformational(), connecting: false)
                return
            }
            // "100 Continue" and the like: the client may be holding its body
            // back for it, unless the engine has told it to send already.
            guard clientHead.takesInterimAnswers, !(toldToSend && head.status == .continue) else { return }
            front.write(.head(HTTPResponseHead(version: .http1_1, status: head.status,
                                               headers: responseHeadersWithoutHopByHop(head.headers, keepAlive: true))), flush: true)
            return
        }
        status = Int(code)
        responseStarted = true
        responseTimer?.cancel()
        responseTimer = nil
        var out = head
        out.version = .http1_1
        if plan.isUpgrade, head.status == .switchingProtocols {
            // The 101 head passes as sent; a body the rule replaces is noted as kept.
            upgraded = true
            responseBody = plan.response?.bodyOutcome(status: Int(code))
        } else {
            out.headers = responseHeadersWithoutHopByHop(head.headers, keepAlive: keepClient)
            if let response = plan.response {
                let fields = out.headers.map { HTTPHeaderField(name: $0.name, value: $0.value) }
                let changed = plan.rules.responseHead(fields, status: Int(code), plan: response, requestHeaders: plan.requestHeaders)
                out.headers = HTTPHeaders(changed.headers.map { ($0.name, $0.value) })
                responseBody = changed.body
            }
        }
        guard case .replaced(let text)? = responseBody else {
            front.write(.head(out), flush: true)
            return
        }
        // The rule's body goes now, whatever the target's body is or whether
        // it ever ends (SSE); `finish` closes the target with it unread.
        front.write(.head(out), flush: false)
        if !isHEAD { front.write(.body(.byteBuffer(ByteBuffer(string: text))), flush: false) }
        front.write(.end(nil), flush: true)
        finish(failure: nil)
    }

    func responseBody(_ bytes: ByteBuffer) {
        guard !done, !upgraded, !isHEAD, let front else { return }
        front.write(.body(.byteBuffer(bytes)), flush: true)
        if !front.clientIsWritable { upstreamHandler?.pause() }
    }

    func responseEnd(_ trailers: HTTPHeaders?) {
        guard !done, let front else { return }
        if upgraded {
            splice()
            return
        }
        // A HEAD response has no body; its end would add a chunk terminator.
        if !isHEAD { front.write(.end(trailers), flush: true) }
        finish(failure: nil)
    }

    func upstreamFailed(_ error: Error?) {
        fail(error, connecting: false)
    }

    private func fail(_ error: Error?, connecting: Bool) {
        guard !done, let front else { return }
        stopTimers()
        guard !responseStarted else {
            done = true
            record(failure: .upstreamClosed)
            upstream?.close(promise: nil)
            front.closeAfterWrites()
            return
        }
        if connecting, error is Endpoint.OnThisMac {
            done = true
            status = Int(HTTPResponseStatus.forbidden.code)
            record(failure: .targetOnThisMac)
            front.sendPage(status: .forbidden, ErrorPage.targetOnThisMac(), keepAlive: keepClient)
            return
        }
        let page: Page
        let failure: RequestFailure
        var answer = HTTPResponseStatus.badGateway
        if connecting {
            page = ErrorPage.cannotConnect(to: plan.target, tried: plan.endpoint.tried, local: plan.isLocal)
            failure = .connectFailed
        } else if error is TLSTimeout {
            page = ErrorPage.tlsTimedOut(plan.target)
            failure = .tlsTimeout
        } else if error is NoResponse {
            page = ErrorPage.noResponse(plan.target, waitedMilliseconds: (options?.responseHeadTimeout.nanoseconds ?? 0) / 1_000_000)
            failure = .noResponse
            answer = .gatewayTimeout
        } else if error is TooManyInformational {
            page = ErrorPage.badUpstream(plan.target)
            failure = .tooManyInformational
        } else if error is NIOSSLError || error is BoringSSLError {
            page = ErrorPage.certificateRejected(for: plan.target)
            failure = .tlsFailed
        } else {
            page = ErrorPage.badUpstream(plan.target)
            failure = error == nil ? .closedWithoutResponse : .badResponse
        }
        done = true
        status = Int(answer.code)
        record(failure: failure)
        upstream?.close(promise: nil)
        front.sendPage(status: answer, page, keepAlive: keepClient)
    }

    private func finish(failure: RequestFailure?) {
        done = true
        stopTimers()
        record(failure: failure)
        upstream?.close(promise: nil)
        front?.finishExchange(keepAlive: keepClient)
    }

    private func record(failure: RequestFailure?) {
        var record = RequestRecord(time: arrival.time, method: clientHead.method.rawValue, url: plan.logURL, kind: plan.kind, rule: plan.rule,
                                   target: plan.target, status: status, durationMilliseconds: arrival.millisecondsSince, failure: failure?.rawValue)
        // Only once its end went out did the target get the rule's body. A
        // target that answered has a connection it went out on.
        if plan.requestBody != nil, requestSent, requestDelivered || responseStarted { record.requestBodyReplaced = true }
        if let responseBody { record.note(responseBody: responseBody) }
        log.append(record.with(graphQL: plan.graphQL))
    }

    /// After a 101 both connections carry raw bytes. Relays go in first and
    /// the encoders come out before the decoders: removing a decoder hands its
    /// buffered bytes to the relay, which writes them to the other side, and
    /// those writes must not meet an HTTP encoder.
    private func splice() {
        done = true
        stopTimers()
        record(failure: nil)
        guard let front, let frontContext = front.context, let upstream, let upstreamHandler else {
            upstream?.close(promise: nil)
            front?.closeAfterWrites()
            return
        }
        let client = frontContext.channel
        do {
            let clientOps = client.pipeline.syncOperations
            let upstreamOps = upstream.pipeline.syncOperations
            let clientEncoder = try clientOps.context(name: HandlerName.responseEncoder)
            let clientDecoder = try clientOps.context(name: HandlerName.requestDecoder)
            let upstreamEncoder = try upstreamOps.context(name: HandlerName.requestEncoder)
            let upstreamDecoder = try upstreamOps.context(name: HandlerName.responseDecoder)
            let upstreamContext = try upstreamOps.context(handler: upstreamHandler)
            let relays = RelayHandler.pair(client, upstream)
            try clientOps.addHandler(relays.onFirst)
            try upstreamOps.addHandler(relays.onSecond)
            client.pipeline.syncOperations.removeHandler(context: frontContext, promise: nil)
            upstream.pipeline.syncOperations.removeHandler(context: upstreamContext, promise: nil)
            client.pipeline.syncOperations.removeHandler(context: clientEncoder, promise: nil)
            upstream.pipeline.syncOperations.removeHandler(context: upstreamEncoder, promise: nil)
            client.pipeline.syncOperations.removeHandler(context: clientDecoder, promise: nil)
            upstream.pipeline.syncOperations.removeHandler(context: upstreamDecoder, promise: nil)
        } catch {
            client.close(promise: nil)
            upstream.close(promise: nil)
            return
        }
        client.read()
        upstream.read()
    }
}

/// The HTTP end of an upstream connection; passes what arrives to its exchange.
final class UpstreamHandler: ChannelDuplexHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPClientResponsePart
    typealias OutboundIn = HTTPClientRequestPart
    typealias OutboundOut = HTTPClientRequestPart

    private weak var exchange: ProxyExchange?
    private var context: ChannelHandlerContext?
    private var paused = false
    private var readPending = false

    init(exchange: ProxyExchange?) {
        self.exchange = exchange
    }

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        self.context = nil
    }

    func pause() {
        paused = true
    }

    func resume() {
        paused = false
        if readPending, let context {
            readPending = false
            context.read()
        }
    }

    func read(context: ChannelHandlerContext) {
        if paused { readPending = true } else { context.read() }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let head): exchange?.responseHead(head)
        case .body(let bytes): exchange?.responseBody(bytes)
        case .end(let trailers): exchange?.responseEnd(trailers)
        }
    }

    func channelWritabilityChanged(context: ChannelHandlerContext) {
        if context.channel.isWritable { exchange?.upstreamWritable() }
        context.fireChannelWritabilityChanged()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if case .handshakeCompleted? = event as? TLSUserEvent { exchange?.upstreamHandshakeDone() }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        exchange?.upstreamFailed(nil)
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        exchange?.upstreamFailed(error)
        context.close(promise: nil)
    }
}

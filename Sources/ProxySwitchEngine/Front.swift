import Foundation
import NIOCore
import NIOHTTP1
import NIOSSL
import NIOTLS
import ProxySwitchCore

/// Handler names the pipeline swaps rely on.
enum HandlerName {
    static let responseEncoder = "response-encoder"
    static let requestDecoder = "request-decoder"
    static let requestEncoder = "request-encoder"
    static let responseDecoder = "response-decoder"
}

/// How a front connection reads its requests.
enum FrontMode {
    /// The engine's own port: absolute-form proxy requests, CONNECT, and the
    /// engine's own paths (PAC, admin). `reserved`: a connection past the
    /// limit, which serves one request to the engine's own paths only.
    case listener(reserved: Bool)
    /// Inside a CONNECT to a rule host; origin-form requests for that host.
    /// `phoneDevice`: the device whose CONNECT came in on the phone
    /// listener; nil for the Mac's own.
    case tunnel(host: String, port: Int, secure: Bool, phoneDevice: String?)
    /// The phone listener, from `device`. A device not let in gets one
    /// request, to the pairing path only, without a body; any other request
    /// closes the connection unanswered.
    case phone(device: String)
}

/// The first handler on a connection. A TLS record as the first byte means a
/// ClientHello: on the listener nobody should send one (a PAC URL tried over
/// https), so the connection closes without an answer; inside a CONNECT it is
/// the client starting TLS, so it gets the rule host's certificate.
final class FirstByteRouter: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer

    enum Mode {
        case listener(reserved: Bool)
        case tunnel(host: String, port: Int, tls: NIOSSLContext, phoneDevice: String?)
        case phone(device: String)
    }

    private let proxy: ProxyContext
    private let mode: Mode
    /// A connection that never sends a byte is closed after
    /// `EngineOptions.firstRequestTimeout`; `FrontHandler` takes over from the first byte.
    private var silence: Scheduled<Void>?

    init(proxy: ProxyContext, mode: Mode) {
        self.proxy = proxy
        self.mode = mode
    }

    func handlerAdded(context: ChannelHandlerContext) {
        let channel = context.channel
        silence = context.eventLoop.scheduleTask(in: proxy.options.firstRequestTimeout) { channel.close(promise: nil) }
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        silence?.cancel()
        silence = nil
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let buffer = unwrapInboundIn(data)
        guard let first = buffer.getInteger(at: buffer.readerIndex, as: UInt8.self) else { return }
        let startsTLS = first == 0x16
        var handlers: [ChannelHandler] = []
        let frontMode: FrontMode
        switch mode {
        case .listener(let reserved):
            guard !startsTLS else {
                context.close(promise: nil)
                return
            }
            frontMode = .listener(reserved: reserved)
        case .tunnel(let host, let port, let tls, let phoneDevice):
            if startsTLS { handlers.append(NIOSSLServerHandler(context: tls)) }
            if let phoneDevice {
                if startsTLS {
                    handlers.append(PhoneTLSWatcher(access: proxy.phone.access, device: phoneDevice))
                } else {
                    proxy.phone.access.note(.proxied, from: phoneDevice)
                }
            }
            frontMode = .tunnel(host: host, port: port, secure: startsTLS, phoneDevice: phoneDevice)
        case .phone(let device):
            guard !startsTLS else {
                context.close(promise: nil)
                return
            }
            frontMode = .phone(device: device)
        }
        do {
            let operations = context.pipeline.syncOperations
            try operations.addHandlers(handlers + [], position: .after(self))
            let anchor: ChannelHandler = handlers.last ?? self
            try operations.addHandler(HTTPResponseEncoder(), name: HandlerName.responseEncoder, position: .after(anchor))
            let encoder = try operations.handler(type: HTTPResponseEncoder.self)
            try operations.addHandler(
                ByteToMessageHandler(HTTPRequestDecoder(leftOverBytesStrategy: .forwardBytes, informationalResponseStrategy: .drop, limitConfiguration: .init()), maximumBufferSize: nil),
                name: HandlerName.requestDecoder, position: .after(encoder)
            )
            let decoder = try operations.context(name: HandlerName.requestDecoder).handler
            try operations.addHandler(FrontHandler(proxy: proxy, mode: frontMode), position: .after(decoder))
        } catch {
            context.close(promise: nil)
            return
        }
        context.fireChannelRead(data)
        context.pipeline.syncOperations.removeHandler(context: context, promise: nil)
    }
}

/// Notes for a phone's setup page whether the TLS handshake inside its
/// CONNECT tunnel worked. A failure there is most often a phone that does not
/// trust the certificate yet. A connection that ends inside the handshake
/// counts too: Apple's TLS stack refuses a certificate it does not trust by
/// closing the connection, with no alert. The engine cannot tell either from
/// other failures, such as a client that drops a connection for its own
/// reasons.
final class PhoneTLSWatcher: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer

    private let access: PhoneAccess
    private let device: String
    private var settled = false

    init(access: PhoneAccess, device: String) {
        self.access = access
        self.device = device
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if !settled, case .handshakeCompleted? = event as? TLSUserEvent {
            settled = true
            access.note(.tlsSucceeded, from: device)
        }
        context.fireUserInboundEventTriggered(event)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        if !settled, error is NIOSSLError || error is BoringSSLError {
            settled = true
            access.note(.tlsFailed, from: device)
        }
        context.fireErrorCaught(error)
    }
}

extension HTTPRequestHead {
    /// HTTP/1.0 clients do not know 1xx (RFC 9110 15.2).
    var takesInterimAnswers: Bool { version.major == 1 && version.minor >= 1 }
    var expectsContinue: Bool { headers[canonicalForm: "expect"].contains { $0.lowercased() == "100-continue" } }
    /// A client that may hold its body back until a "100 Continue".
    var waitsForContinue: Bool { takesInterimAnswers && expectsContinue }
}

/// One request's work, from its head to the end of its response.
class Exchange {
    /// The front stops reading while this is true.
    var holdsClientReads: Bool { false }
    func clientPart(_ part: HTTPServerRequestPart) {}
    func clientEnded() {}
    func clientWritable() {}
    func cancel() {}
    /// The rest of the request body will not come: it stopped arriving, or
    /// does not parse. True when the exchange answered and ended itself; false
    /// leaves the answer to the front.
    func clientFailed(_ why: RequestFailure) -> Bool { false }
}

extension RequestFailure {
    /// What the client is told when its request body ended this way; nil when it is gone.
    var toClient: (status: HTTPResponseStatus, body: String)? {
        switch self {
        case .requestBodyTimeout: (.requestTimeout, "request body timed out\n")
        case .badRequestBody: (.badRequest, "bad request\n")
        default: nil
        }
    }
}

/// Answers from the engine itself, sent once the request has been read whole.
final class LocalExchange: Exchange {
    private let reply: () -> Void
    private let delay: (amount: TimeAmount, loop: EventLoop)?
    /// Run in place of `reply` when the request ended before its answer: the
    /// client went, or the rest of its body will not come.
    private let ended: ((RequestFailure) -> Void)?
    private var timer: Scheduled<Void>?
    private var done = false

    init(reply: @escaping () -> Void) {
        self.reply = reply
        delay = nil
        ended = nil
    }

    /// Answers `delay` after the request was read, when there is one.
    init(after delay: TimeAmount?, on loop: EventLoop, reply: @escaping () -> Void, ended: @escaping (RequestFailure) -> Void) {
        self.reply = reply
        self.delay = delay.map { ($0, loop) }
        self.ended = ended
    }

    override func clientEnded() {
        guard let delay else {
            done = true
            reply()
            return
        }
        timer = delay.loop.scheduleTask(in: delay.amount) { [weak self] in
            guard let self, !self.done else { return }
            self.done = true
            self.timer = nil
            self.reply()
        }
    }

    override func cancel() {
        guard !done else { return }
        done = true
        timer?.cancel()
        timer = nil
        ended?(.clientClosed)
    }

    override func clientFailed(_ why: RequestFailure) -> Bool {
        guard !done, let ended else { return false }
        done = true
        ended(why)
        return true
    }
}

/// Answers from the engine itself that need the request body, at most
/// `limit` bytes; a longer body gets nil.
final class BodyExchange: Exchange {
    private let limit: Int
    private let reply: (Data?) -> Void
    private var body = Data()
    private var tooLong = false

    init(limit: Int, reply: @escaping (Data?) -> Void) {
        self.limit = limit
        self.reply = reply
    }

    override func clientPart(_ part: HTTPServerRequestPart) {
        guard case .body(let buffer) = part, !tooLong else { return }
        if body.count + buffer.readableBytes > limit {
            tooLong = true
            body = Data()
            return
        }
        body.append(contentsOf: buffer.readableBytesView)
    }

    override func clientEnded() {
        reply(tooLong ? nil : body)
    }
}

/// Holds a request body until its GraphQL operation name is known, or known
/// to be missing or unreadable, then gives the name and the parts held, as
/// they came, to whatever takes the request over.
final class GraphQLNameExchange: Exchange {
    private var reader = GraphQLBodyReader()
    private var held: [HTTPServerRequestPart] = []
    private var done = false
    private let found: (GraphQLRequestName, [HTTPServerRequestPart]) -> Void
    /// The request ended before its name did: the client went, or the rest of
    /// its body will not come.
    private let ended: (RequestFailure) -> Void

    init(found: @escaping (GraphQLRequestName, [HTTPServerRequestPart]) -> Void, ended: @escaping (RequestFailure) -> Void) {
        self.found = found
        self.ended = ended
    }

    override func clientPart(_ part: HTTPServerRequestPart) {
        guard !done else { return }
        held.append(part)
        let name: GraphQLRequestName? = switch part {
        case .head: nil
        case .body(let bytes): reader.take(bytes.readableBytesView)
        case .end: reader.end()
        }
        guard let name else { return }
        done = true
        found(name, held)
    }

    override func clientFailed(_ why: RequestFailure) -> Bool {
        guard !done else { return false }
        done = true
        ended(why)
        return true
    }

    override func cancel() {
        guard !done else { return }
        done = true
        ended(.clientClosed)
    }
}

/// Reads requests from a client and runs each one. Requests on one connection
/// run one at a time; a request that arrives early waits in `queue`, and the
/// socket is not read again until the current response is done.
final class FrontHandler: ChannelDuplexHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundIn = HTTPServerResponsePart
    typealias OutboundOut = HTTPServerResponsePart

    let proxy: ProxyContext
    let mode: FrontMode
    private(set) var context: ChannelHandlerContext?
    private var exchange: Exchange?
    private var receiving = false
    private var queue: [HTTPServerRequestPart] = []
    private var readPending = false
    private var closing = false
    private var draining = false
    /// Whether the request being answered is a HEAD: no answer to it has a body.
    private var answeringHEAD = false
    /// Closes the connection while no request is in progress.
    private var idleTimer: Scheduled<Void>?
    /// Runs while a request body is being read; reset by each part.
    private var bodyTimer: Scheduled<Void>?
    /// When the timer above runs out; kept to know what is left on a pause.
    private var bodyDeadline: NIODeadline?
    /// Set while reads are held back: the body deadline's time left, which
    /// starts running again once reads resume.
    private var bodyTimeLeft: TimeAmount?
    /// The last response write, so a close waits until it is out.
    private var lastWrite: EventLoopFuture<Void>?
    /// A phone not let in: the connection ends after its one answer.
    private var oneShot = false

    init(proxy: ProxyContext, mode: FrontMode) {
        self.proxy = proxy
        self.mode = mode
    }

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
        armIdleTimer(proxy.options.firstRequestTimeout)
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        disarmIdleTimer()
        disarmBodyTimer()
        self.context = nil
    }

    /// Only between requests: once a head is in, the exchange owns the
    /// deadlines, and a streamed response (SSE) is never cut for being quiet.
    private func armIdleTimer(_ timeout: TimeAmount) {
        idleTimer?.cancel()
        guard let context else { return }
        idleTimer = context.eventLoop.scheduleTask(in: timeout) { [weak self] in
            guard let self, self.exchange == nil, !self.receiving, !self.closing, let context = self.context else { return }
            context.close(promise: nil)
        }
    }

    private func disarmIdleTimer() {
        idleTimer?.cancel()
        idleTimer = nil
    }

    private func armBodyTimer() {
        if bodyTimeLeft != nil {
            bodyTimeLeft = proxy.options.requestBodyIdleTimeout
            return
        }
        startBodyTimer(proxy.options.requestBodyIdleTimeout)
    }

    private func startBodyTimer(_ timeout: TimeAmount) {
        bodyTimer?.cancel()
        guard let context else { return }
        bodyDeadline = .now() + timeout
        bodyTimer = context.eventLoop.scheduleTask(in: timeout) { [weak self] in self?.bodyTimerFired() }
    }

    private func disarmBodyTimer() {
        bodyTimer?.cancel()
        bodyTimer = nil
        bodyDeadline = nil
        bodyTimeLeft = nil
    }

    /// A quiet client counts only while the engine is reading: a body held
    /// back by a slow target or its TLS handshake is not the client's doing,
    /// so holding reads stops the clock and resuming them starts it again.
    private func pauseBodyClock() {
        guard bodyTimeLeft == nil, let timer = bodyTimer, let deadline = bodyDeadline else { return }
        timer.cancel()
        bodyTimer = nil
        bodyDeadline = nil
        bodyTimeLeft = max(deadline - .now(), .zero)
    }

    private func resumeBodyClock() {
        guard let left = bodyTimeLeft else { return }
        bodyTimeLeft = nil
        startBodyTimer(left)
    }

    private func bodyTimerFired() {
        bodyTimer = nil
        bodyDeadline = nil
        guard receiving, !closing, context != nil else { return }
        endRequest(.requestBodyTimeout)
    }

    private func endRequest(_ why: RequestFailure) {
        if exchange?.clientFailed(why) == true { return }
        exchange = nil
        sendFailure(why)
    }

    /// Tells a client that is still there why its request ended.
    func sendFailure(_ why: RequestFailure) {
        guard let (status, body) = why.toClient else { return }
        sendSimple(status: status, body: body, contentType: "text/plain; charset=utf-8", keepAlive: false)
    }

    // MARK: Reading

    private var holdsReads: Bool {
        guard let exchange else { return false }
        return !receiving || exchange.holdsClientReads
    }

    func read(context: ChannelHandlerContext) {
        if holdsReads {
            readPending = true
            pauseBodyClock()
        } else {
            context.read()
        }
    }

    func resumeReads() {
        guard readPending, !holdsReads, let context else { return }
        readPending = false
        resumeBodyClock()
        context.read()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let part = unwrapInboundIn(data)
        if closing { return }
        if (exchange != nil && !receiving) || !queue.isEmpty {
            queue.append(part)
            return
        }
        handle(part)
    }

    private func handle(_ part: HTTPServerRequestPart) {
        if receiving, let exchange {
            if case .end = part {
                disarmBodyTimer()
            } else {
                armBodyTimer()
            }
            exchange.clientPart(part)
            if case .end = part {
                receiving = false
                // Not the one above: a part may hand the request to another exchange.
                self.exchange?.clientEnded()
            }
            return
        }
        guard case .head(let head) = part else { return }
        disarmIdleTimer()
        receiving = true
        answeringHEAD = head.method == .HEAD
        begin(head)
        if receiving, !closing { armBodyTimer() }
    }

    func channelWritabilityChanged(context: ChannelHandlerContext) {
        if context.channel.isWritable { exchange?.clientWritable() }
        context.fireChannelWritabilityChanged()
    }

    func channelInactive(context: ChannelHandlerContext) {
        disarmIdleTimer()
        disarmBodyTimer()
        exchange?.cancel()
        exchange = nil
        queue.removeAll()
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        // A request that does not parse gets a 400 when nothing was answered yet;
        // anything else (a TLS alert, a reset) only ends the connection. So does a
        // client that left in the middle of one, which the decoder calls an error too.
        if error is HTTPParserError, context.channel.isActive, exchange == nil || receiving, !closing {
            endRequest(.badRequestBody)
            return
        }
        exchange?.cancel()
        exchange = nil
        context.close(promise: nil)
    }

    // MARK: Writing

    func write(_ part: HTTPServerResponsePart, flush: Bool) {
        guard let context else { return }
        lastWrite = flush ? context.writeAndFlush(wrapOutboundOut(part)) : context.write(wrapOutboundOut(part))
    }

    /// Tells a client that `waitsForContinue` to send its body.
    func sendContinue() {
        write(.head(HTTPResponseHead(version: .http1_1, status: .continue)), flush: true)
    }

    /// Ends the connection once what was written is out.
    func closeAfterWrites() {
        guard let context else { return }
        closing = true
        queue.removeAll()
        let channel = context.channel
        context.flush()
        (lastWrite ?? context.eventLoop.makeSucceededVoidFuture()).whenComplete { _ in channel.close(promise: nil) }
    }

    var clientIsWritable: Bool { context?.channel.isWritable ?? false }

    /// A whole response with a length; ends the exchange. The length is the
    /// body's even for a HEAD, which gets the head alone.
    func sendSimple(status: HTTPResponseStatus, body: String, contentType: String, extra: [(String, String)] = [], keepAlive: Bool) {
        guard let context else { return }
        var headers = HTTPHeaders()
        headers.add(name: "Content-Type", value: contentType)
        headers.add(name: "Content-Length", value: String(body.utf8.count))
        headers.add(name: "Cache-Control", value: "no-store")
        for (name, value) in extra { headers.add(name: name, value: value) }
        if !keepAlive { headers.add(name: "Connection", value: "close") }
        write(.head(HTTPResponseHead(version: .http1_1, status: status, headers: headers)), flush: false)
        if !answeringHEAD { write(.body(.byteBuffer(context.channel.allocator.buffer(string: body))), flush: false) }
        write(.end(nil), flush: true)
        finishExchange(keepAlive: keepAlive)
    }

    /// One of the engine's HTML pages, with the headers it needs; ends the exchange.
    func sendPage(status: HTTPResponseStatus, _ page: Page, keepAlive: Bool) {
        sendSimple(status: status, body: page.html, contentType: "text/html; charset=utf-8", extra: page.headers, keepAlive: keepAlive)
    }

    /// A response with no body and these headers; ends the exchange. Only
    /// for a status that never has a body (204), where NIO's encoder writes
    /// no framing as RFC 9110 8.6 wants, or for headers that say
    /// Content-Length: 0.
    func sendHead(status: HTTPResponseStatus, headers fields: [HTTPHeaderField], keepAlive: Bool) {
        var headers = HTTPHeaders(fields.map { ($0.name, $0.value) })
        if !keepAlive { headers.add(name: "Connection", value: "close") }
        write(.head(HTTPResponseHead(version: .http1_1, status: status, headers: headers)), flush: false)
        write(.end(nil), flush: true)
        finishExchange(keepAlive: keepAlive)
    }

    /// A response with these headers, which already carry the body's
    /// Content-Length, and the body itself; ends the exchange. A HEAD gets the
    /// same head alone.
    func sendWhole(status: HTTPResponseStatus, headers fields: [HTTPHeaderField], body: String, keepAlive: Bool) {
        guard let context else { return }
        var headers = HTTPHeaders(fields.map { ($0.name, $0.value) })
        if !keepAlive { headers.add(name: "Connection", value: "close") }
        write(.head(HTTPResponseHead(version: .http1_1, status: status, headers: headers)), flush: false)
        if !answeringHEAD { write(.body(.byteBuffer(context.channel.allocator.buffer(string: body))), flush: false) }
        write(.end(nil), flush: true)
        finishExchange(keepAlive: keepAlive)
    }

    /// The response is out. Closes when either side asked to, or when the
    /// request body was still arriving (its rest cannot be told apart from a
    /// next request); otherwise starts what queued up.
    func finishExchange(keepAlive: Bool) {
        exchange = nil
        answeringHEAD = false
        guard context != nil else { return }
        if !keepAlive || receiving || isReserved || oneShot {
            closeAfterWrites()
            return
        }
        drainQueue()
    }

    /// Runs what queued up while a response was pending: the next request's
    /// head, and its body and end too while that request is being received.
    /// A request answered from inside the loop finishes into it, not into a
    /// second loop.
    private func drainQueue() {
        guard !draining else { return }
        draining = true
        defer { draining = false }
        while !closing, !queue.isEmpty, exchange == nil || receiving {
            handle(queue.removeFirst())
        }
        if exchange == nil, !closing { armIdleTimer(proxy.options.keepAliveIdleTimeout) }
        resumeReads()
    }

    // MARK: Requests

    private var isReserved: Bool {
        if case .listener(reserved: true) = mode { return true }
        return false
    }

    /// The requests a reserved connection may carry: the PAC file and admin
    /// paths (origin-form), and the reach check (absolute-form, the verify path).
    private func isEngineOwn(_ head: HTTPRequestHead) -> Bool {
        guard head.method != .CONNECT else { return false }
        if head.uri.hasPrefix("/") { return true }
        return RequestURL(string: head.uri)?.path == proxy.identity.verifyPath
    }

    private func begin(_ head: HTTPRequestHead) {
        switch mode {
        case .listener(let reserved):
            if reserved, !isEngineOwn(head) {
                closing = true
                queue.removeAll()
                context?.close(promise: nil)
                return
            }
            if head.method == .CONNECT {
                beginConnect(head)
            } else if head.uri.hasPrefix("/") {
                beginEngineRequest(head)
            } else {
                beginAbsolute(head)
            }
        case .phone(let device):
            guard proxy.phone.access.isAllowed(device) else {
                let path = splitOriginForm(head.uri).path
                // No body is read: it would hold the connection while the
                // engine waits for its end.
                guard head.method == .GET || head.method == .HEAD, head.uri.hasPrefix("/"), path.hasPrefix(PhoneLink.pairPrefix),
                      !carriesBody(head.headers), namesThisListener(head)
                else {
                    closing = true
                    queue.removeAll()
                    context?.close(promise: nil)
                    return
                }
                oneShot = true
                beginPhoneRequest(head, device: device, allowed: false)
                return
            }
            if head.method == .CONNECT {
                beginConnect(head)
            } else if head.uri.hasPrefix("/") {
                guard namesThisListener(head) else {
                    closing = true
                    queue.removeAll()
                    context?.close(promise: nil)
                    return
                }
                beginPhoneRequest(head, device: device, allowed: true)
            } else {
                beginAbsolute(head)
            }
        case .tunnel(let host, let port, let secure, _):
            let (path, query) = splitOriginForm(head.uri)
            let scheme: Scheme = isWebSocketUpgrade(head) ? (secure ? .wss : .ws) : (secure ? .https : .http)
            guard head.method != .CONNECT, head.uri.hasPrefix("/"),
                  let url = RequestURL(scheme: scheme, host: host, port: port, path: path, query: query)
            else {
                exchange = LocalExchange { [unowned self] in
                    self.sendSimple(status: .badRequest, body: "bad request\n", contentType: "text/plain; charset=utf-8", keepAlive: false)
                }
                return
            }
            beginProxy(head, url: url)
        }
    }

    /// An absolute-form request: plain http to a rule host, refused for any other host.
    private func beginAbsolute(_ head: HTTPRequestHead) {
        guard let url = RequestURL(string: head.uri), url.scheme == .http else {
            exchange = LocalExchange { [unowned self] in
                self.sendSimple(status: .badRequest, body: "not a proxy request\n", contentType: "text/plain; charset=utf-8", keepAlive: false)
            }
            return
        }
        guard proxy.rules.routes(host: url.host) else {
            refuse(head, url: logURL(url))
            return
        }
        if case .phone(let device) = mode { proxy.phone.access.note(.proxied, from: device) }
        beginProxy(head, url: isWebSocketUpgrade(head) ? url.withScheme(.ws) : url)
    }

    private var isPhone: Bool {
        if case .phone = mode { return true }
        return false
    }

    /// The phone listener, or a CONNECT tunnel opened through it.
    private var fromPhone: Bool { phoneDevice != nil }

    /// The device on the phone listener, or whose CONNECT tunnel this is.
    private var phoneDevice: String? {
        switch mode {
        case .phone(let device): device
        case .tunnel(_, _, _, let phoneDevice): phoneDevice
        case .listener: nil
        }
    }

    /// The request's one Host is this listener's address:port, as the
    /// phone's own URLs write it. A page whose name was pointed at the Mac
    /// (DNS rebinding) sends its own name and gets nothing.
    private func namesThisListener(_ head: HTTPRequestHead) -> Bool {
        guard let local = context?.channel.localAddress, let address = local.ipAddress, let port = local.port else { return false }
        let hosts = head.headers["host"]
        return hosts.count == 1 && hosts[0] == "\(address):\(port)"
    }

    /// A Transfer-Encoding, or a Content-Length that is not the number 0: the
    /// decoder takes "00" and "0 " as that too.
    private func carriesBody(_ headers: HTTPHeaders) -> Bool {
        headers.contains(name: "transfer-encoding") || headers["content-length"].contains { length in
            let digits = length.trimmingCharacters(in: .whitespaces)
            return digits.isEmpty || digits.contains { $0 != "0" }
        }
    }

    /// The phone listener's own paths. The admin paths are not among them,
    /// with or without their token.
    private func beginPhoneRequest(_ head: HTTPRequestHead, device: String, allowed: Bool) {
        let (path, _) = splitOriginForm(head.uri)
        let keepAlive = head.isKeepAlive && allowed
        exchange = LocalExchange { [unowned self] in
            switch (head.method, path) {
            case (.GET, PhoneLink.certificatePath) where allowed, (.HEAD, PhoneLink.certificatePath) where allowed:
                if head.method == .GET { self.proxy.phone.access.note(.certificate, from: device) }
                self.sendBytes(status: .ok, body: self.proxy.certificateDER, contentType: "application/x-x509-ca-cert",
                               extra: [("Content-Disposition", "attachment; filename=\"proxy-switch-ca.cer\"")], keepAlive: keepAlive)
            case (.GET, let path) where path.hasPrefix(PhoneLink.pairPrefix):
                let token = String(path.dropFirst(PhoneLink.pairPrefix.count))
                switch self.proxy.phone.access.pair(token: token, from: device) {
                case .paired, .alreadyAllowed:
                    // A fixed address, so reloading the page keeps the steps; the code is used up.
                    self.sendHead(status: .seeOther, headers: [HTTPHeaderField(name: "Location", value: PhoneLink.setupPath),
                                                              HTTPHeaderField(name: "Content-Length", value: "0"),
                                                              HTTPHeaderField(name: "Cache-Control", value: "no-store"),
                                                              HTTPHeaderField(name: "Referrer-Policy", value: "no-referrer")], keepAlive: false)
                case .full:
                    self.sendPage(status: .conflict, PhonePage.full(), keepAlive: false)
                case .refused:
                    self.sendPage(status: .notFound, PhonePage.unusableCode(deviceAllowed: allowed), keepAlive: false)
                }
            case (.GET, PhoneLink.setupPath) where allowed, (.HEAD, PhoneLink.setupPath) where allowed:
                let local = self.context?.channel.localAddress
                let pac = PhoneLink.pacURL(address: local?.ipAddress ?? "", port: local?.port ?? 0)
                let agent = head.headers["user-agent"].first
                if head.method == .GET { self.proxy.phone.access.label(PhoneDeviceLabel(userAgent: agent), for: device) }
                let safari = PhonePlatform.isOutsideSafari(userAgent: agent)
                    ? PhoneLink.setupURL(address: local?.ipAddress ?? "", port: local?.port ?? 0) : nil
                let page = PhonePage.setup(pacURL: pac, platform: PhonePlatform(userAgent: agent),
                                           progress: self.proxy.phone.access.progress(of: device), nonce: PageFrame.nonce(),
                                           safariAddress: safari)
                self.sendPage(status: .ok, page, keepAlive: keepAlive)
            case (.GET, PhoneLink.setupStatusPath) where allowed:
                let progress = self.proxy.phone.access.progress(of: device)
                self.sendJSON(.ok, (try? JSONEncoder().encode(progress)) ?? Data("{}".utf8), keepAlive: keepAlive)
            case (.GET, PhoneLink.pacPath) where allowed, (.HEAD, PhoneLink.pacPath) where allowed:
                if head.method == .GET { self.proxy.phone.access.note(.pac, from: device) }
                let local = self.context?.channel.localAddress
                self.sendSimple(status: .ok, body: self.pacScript(host: local?.ipAddress ?? "127.0.0.1", port: local?.port ?? 0),
                                contentType: "application/x-ns-proxy-autoconfig", keepAlive: keepAlive)
            default:
                self.sendSimple(status: .notFound, body: "not found\n", contentType: "text/plain; charset=utf-8", keepAlive: keepAlive)
            }
        }
    }

    /// Opening, closing and reading the phone listener: loopback admin paths
    /// with a JSON body.
    private func beginPhoneAdmin(_ head: HTTPRequestHead, path: String) {
        let identity = proxy.identity
        let keepAlive = head.isKeepAlive
        exchange = BodyExchange(limit: 16 * 1024) { [unowned self] body in
            guard let body else {
                self.sendSimple(status: .payloadTooLarge, body: "body too large\n", contentType: "text/plain; charset=utf-8", keepAlive: false)
                return
            }
            let phone = self.proxy.phone
            switch (head.method, path) {
            case (.GET, identity.phonePath):
                self.sendJSON(.ok, AdminJSON.encode(phone.state), keepAlive: keepAlive)
            case (.PUT, identity.phonePath):
                guard let request = try? JSONDecoder().decode(PhoneOpenRequest.self, from: body) else {
                    self.sendPhoneFailure(.badRequest, keepAlive: keepAlive)
                    return
                }
                self.answerWhenDone(phone.open(request, proxy: self.proxy), keepAlive: keepAlive)
            case (.DELETE, identity.phonePath):
                self.answerWhenDone(phone.close(), keepAlive: keepAlive)
            case (.POST, identity.phonePairingPath):
                guard let request = try? JSONDecoder().decode(PhonePairingRequest.self, from: body),
                      request.token.utf8.count == PhoneLink.tokenBytes * 2,
                      (1...Int(PhoneLink.pairingLifetime.components.seconds)).contains(request.seconds)
                else {
                    self.sendPhoneFailure(.badRequest, keepAlive: keepAlive)
                    return
                }
                phone.access.setPairing(token: request.token, lifetime: .seconds(Int64(request.seconds)))
                self.sendJSON(.ok, AdminJSON.encode(phone.state), keepAlive: keepAlive)
            case (.POST, identity.phoneRevokePath):
                guard let request = try? JSONDecoder().decode(PhoneRevokeRequest.self, from: body) else {
                    self.sendPhoneFailure(.badRequest, keepAlive: keepAlive)
                    return
                }
                phone.access.revoke(request.device)
                self.sendJSON(.ok, AdminJSON.encode(phone.state), keepAlive: keepAlive)
            default:
                self.sendSimple(status: .methodNotAllowed, body: "method not allowed\n", contentType: "text/plain; charset=utf-8", keepAlive: keepAlive)
            }
        }
    }

    private func answerWhenDone(_ future: EventLoopFuture<Void>, keepAlive: Bool) {
        guard let loop = context?.eventLoop else { return }
        let phone = proxy.phone
        future.hop(to: loop).whenComplete { [weak self] result in
            guard let self else { return }
            switch result {
            case .success: self.sendJSON(.ok, AdminJSON.encode(phone.state), keepAlive: keepAlive)
            case .failure(let error): self.sendPhoneFailure(error as? PhoneOpenFailure ?? .listenFailed, keepAlive: keepAlive)
            }
        }
    }

    private func sendPhoneFailure(_ failure: PhoneOpenFailure, keepAlive: Bool) {
        struct Body: Encodable { let error: String }
        let status: HTTPResponseStatus = switch failure {
        case .badRequest, .addressNotAllowed, .portNotAllowed: .badRequest
        case .portInUse: .conflict
        case .addressUnavailable: .unprocessableEntity
        case .listenFailed: .internalServerError
        }
        sendJSON(status, AdminJSON.encode(Body(error: failure.rawValue)), keepAlive: keepAlive)
    }

    /// A whole binary response with a length; ends the exchange.
    private func sendBytes(status: HTTPResponseStatus, body: [UInt8], contentType: String, extra: [(String, String)], keepAlive: Bool) {
        guard let context else { return }
        var headers = HTTPHeaders()
        headers.add(name: "Content-Type", value: contentType)
        headers.add(name: "Content-Length", value: String(body.count))
        headers.add(name: "Cache-Control", value: "no-store")
        for (name, value) in extra { headers.add(name: name, value: value) }
        if !keepAlive { headers.add(name: "Connection", value: "close") }
        write(.head(HTTPResponseHead(version: .http1_1, status: status, headers: headers)), flush: false)
        if !answeringHEAD { write(.body(.byteBuffer(context.channel.allocator.buffer(bytes: body))), flush: false) }
        write(.end(nil), flush: true)
        finishExchange(keepAlive: keepAlive)
    }

    /// The PAC file and the admin paths, on the engine's own port only.
    private func beginEngineRequest(_ head: HTTPRequestHead) {
        let identity = proxy.identity
        let (path, _) = splitOriginForm(head.uri)
        let keepAlive = head.isKeepAlive
        if path == identity.phonePath || path == identity.phonePairingPath || path == identity.phoneRevokePath {
            beginPhoneAdmin(head, path: path)
            return
        }
        exchange = LocalExchange { [unowned self] in
            switch (head.method, path) {
            case (.GET, identity.pacPath), (.HEAD, identity.pacPath):
                let port = self.context?.channel.localAddress?.port ?? 0
                self.sendSimple(status: .ok, body: self.pacScript(host: "127.0.0.1", port: port), contentType: "application/x-ns-proxy-autoconfig",
                                keepAlive: keepAlive)
            case (.GET, identity.requestsPath):
                self.sendJSON(.ok, AdminJSON.requests(self.proxy.log.records()), keepAlive: keepAlive)
            case (.DELETE, identity.requestsPath):
                self.proxy.log.clear()
                self.sendJSON(.ok, AdminJSON.requests([]), keepAlive: keepAlive)
            case (.GET, identity.ruleHitsPath):
                self.sendJSON(.ok, RuleHits.encode(self.proxy.log.ruleHits.snapshot()), keepAlive: keepAlive)
            case (.POST, identity.reloadPath):
                // Reading the file and compiling regexes would stall every
                // connection on this event loop; the answer comes back to it.
                guard let loop = self.context?.eventLoop else { return }
                let proxy = self.proxy
                DispatchQueue.global().async {
                    let result = proxy.reload()
                    loop.execute { [weak self] in
                        guard let self else { return }
                        switch result {
                        case .success(let book):
                            self.sendJSON(.ok, AdminJSON.reloaded(ruleCount: book.config.rules.count), keepAlive: keepAlive)
                        case .failure(let failure):
                            self.sendJSON(.unprocessableEntity, AdminJSON.reloadFailed(failure), keepAlive: keepAlive)
                        }
                    }
                }
            case (_, identity.requestsPath), (_, identity.reloadPath), (_, identity.ruleHitsPath):
                self.sendSimple(status: .methodNotAllowed, body: "method not allowed\n", contentType: "text/plain; charset=utf-8", keepAlive: keepAlive)
            default:
                self.sendSimple(status: .notFound, body: "not found\n", contentType: "text/plain; charset=utf-8", keepAlive: keepAlive)
            }
        }
    }

    /// With no rule to route, the PAC file still loads and sends everything DIRECT.
    private func pacScript(host: String, port: Int) -> String {
        if case .script(let script)? = try? proxy.rules.pac(proxyPort: port, proxyHost: host) { return script }
        return "function FindProxyForURL(url, host) {\n  return \"DIRECT\";\n}\n"
    }

    private func sendJSON(_ status: HTTPResponseStatus, _ body: Data, keepAlive: Bool) {
        sendSimple(status: status, body: String(decoding: body, as: UTF8.self), contentType: "application/json", keepAlive: keepAlive)
    }

    private func beginProxy(_ head: HTTPRequestHead, url: RequestURL) {
        let arrival = Arrival()
        if url.path == proxy.identity.verifyPath, !isPhone {
            let keepAlive = head.isKeepAlive
            answer(head, arrival: arrival, url: logURL(url), kind: .engine, rule: nil, status: 200) { [unowned self] in
                self.sendJSON(.ok, AdminJSON.verified(engineID: self.proxy.identity.engineID), keepAlive: keepAlive)
            }
            return
        }
        route(ProxyRequest(head: head, url: url, arrival: arrival, rules: proxy.rules))
    }

    /// Answers a request in the engine, once it has been read whole, and
    /// records it exactly once: with `status`, or as ended before that when its
    /// client went or the rest of its body will not come.
    private func answer(_ head: HTTPRequestHead, arrival: Arrival, url: String, kind: RequestRecord.Kind, rule: RequestRecord.RuleName?, target: String? = nil,
                        status: Int, failure: RequestFailure? = nil, graphQL name: GraphQLRequestName = .unread, toldToSend: Bool = false,
                        after delay: TimeAmount? = nil, reply: @escaping () -> Void) {
        guard let context else { return }
        let log = proxy.log
        func record(status: Int?, ended: RequestFailure?) {
            log.append(RequestRecord(time: arrival.time, method: head.method.rawValue, url: url, kind: kind, rule: rule, target: target, status: status,
                                     durationMilliseconds: arrival.millisecondsSince, failure: ended?.rawValue).with(graphQL: name), refusal: failure)
        }
        exchange = LocalExchange(after: delay, on: context.eventLoop, reply: {
            // Before the reply, which goes on to run the requests waiting behind this one.
            record(status: status, ended: failure)
            reply()
        }, ended: { [unowned self] why in
            record(status: why.toClient.map { Int($0.status.code) }, ended: why)
            self.sendFailure(why)
        })
        // The answer comes once the body is read, and no target will ask for it.
        if head.waitsForContinue, !toldToSend { sendContinue() }
    }

    /// One request the rules decide on.
    private struct ProxyRequest {
        let head: HTTPRequestHead
        let url: RequestURL
        let arrival: Arrival
        /// The rules as the request came in. A body held for its name is
        /// judged by the ones that asked for it, whatever is saved meanwhile.
        let rules: RuleBook
        var name = GraphQLRequestName.unread
        /// The client got its "100 Continue" so that its body could be read.
        var toldToSend = false
    }

    /// The name when the head alone tells it, nil when the body has to be read.
    private func graphQLNameInHead(of request: ProxyRequest) -> GraphQLRequestName? {
        if isWebSocketUpgrade(request.head) { return .absent }
        if GraphQLOperation.isInAddress(method: request.head.method.rawValue) { return .read(inAddress: request.url) }
        return carriesBody(request.head.headers) ? nil : .absent
    }

    /// The name a rule asked for. Only a body that may hold one is waited
    /// for; the request is then routed again with the name.
    private func findGraphQLName(for request: ProxyRequest, askedBy ref: RuleRef) {
        let head = request.head
        var named = request
        let codings = head.headers[canonicalForm: "content-encoding"].filter { $0.lowercased() != "identity" }
        if let name = graphQLNameInHead(of: request) {
            named.name = name
        } else if !hasOnlyChunkedCoding(head.headers) {
            refuseCoding(request, kind: .undecidable, rule: RequestRecord.RuleName(id: ref.id, name: ref.name), target: nil)
            return
        } else if !codings.isEmpty {
            named.name = .unreadable(.encoded)
        } else {
            exchange = GraphQLNameExchange(found: { [unowned self] name, held in
                named.name = name
                self.route(named)
                for part in held { self.exchange?.clientPart(part) }
            }, ended: { [unowned self] why in
                self.proxy.log.append(RequestRecord(time: request.arrival.time, method: head.method.rawValue, url: logURL(request.url), kind: .undecidable,
                                                    rule: RequestRecord.RuleName(id: ref.id, name: ref.name), target: nil,
                                                    status: why.toClient.map { Int($0.status.code) },
                                                    durationMilliseconds: request.arrival.millisecondsSince, failure: why.rawValue))
                self.sendFailure(why)
            })
            if head.waitsForContinue {
                named.toldToSend = true
                sendContinue()
            }
            return
        }
        route(named)
    }

    /// Answers a transfer coding the engine does not take off.
    private func refuseCoding(_ request: ProxyRequest, kind: RequestRecord.Kind, rule: RequestRecord.RuleName?, target: String?) {
        answer(request.head, arrival: request.arrival, url: logURL(request.url), kind: kind, rule: rule, target: target, status: 501,
               failure: .unsupportedTransferCoding, graphQL: request.name, toldToSend: request.toldToSend) { [unowned self] in
            self.sendSimple(status: .notImplemented, body: "only the chunked transfer coding is supported\n",
                            contentType: "text/plain; charset=utf-8", keepAlive: false)
        }
    }

    private func route(_ request: ProxyRequest) {
        let (head, url) = (request.head, request.url)
        guard let context else { return }
        let plan: UpstreamPlan
        switch UpstreamPlan.route(head, url: url, graphQL: request.name, rules: request.rules, options: proxy.options,
                                  upstreamTLS: proxy.upstreamTLS, fromPhone: fromPhone) {
        case .upstream(let routed):
            plan = routed
        case .needsGraphQLName(let ref):
            findGraphQLName(for: request, askedBy: ref)
            return
        case .undecidable(let ref, let why):
            if request.name == .unread, request.rules.hasGraphQLNames(ref), let name = graphQLNameInHead(of: request) {
                // Its regex could not be run, but the name may rule it out without that.
                var named = request
                named.name = name
                route(named)
                return
            }
            // A WebSocket request's decoder stopped at its end; the connection cannot carry another.
            let keepAlive = head.isKeepAlive && !isWebSocketUpgrade(head)
            let rule = ref.name ?? ref.id
            let (status, page, failure): (HTTPResponseStatus, Page, RequestFailure) = switch why {
            case .tooLong: (.uriTooLong, ErrorPage.urlTooLongForRegex(rule: rule, limit: RuleBook.regexInputLimit), .urlTooLongForRegex)
            case .timedOut: (.internalServerError, ErrorPage.regexTimedOut(rule: rule), .regexTimedOut)
            // Larger than the engine reads, and a coding it does not read (RFC 9110 15.5.14, 15.5.16).
            case .graphQL(.tooLarge):
                (.payloadTooLarge, ErrorPage.graphQLBodyTooLarge(rule: rule, limit: GraphQLOperation.bodyLimit), .graphqlBodyTooLarge)
            case .graphQL(.encoded): (.unsupportedMediaType, ErrorPage.graphQLBodyEncoded(rule: rule), .graphqlBodyEncoded)
            }
            answer(head, arrival: request.arrival, url: logURL(url), kind: .undecidable, rule: RequestRecord.RuleName(id: ref.id, name: ref.name),
                   status: Int(status.code), failure: failure, graphQL: request.name, toldToSend: request.toldToSend) { [unowned self] in
                self.sendPage(status: status, page, keepAlive: keepAlive)
            }
            return
        }
        if let headers = plan.preflight {
            let keepAlive = head.isKeepAlive && !isWebSocketUpgrade(head)
            answer(head, arrival: request.arrival, url: plan.logURL, kind: .preflight, rule: plan.rule, status: 204) { [unowned self] in
                self.sendHead(status: .noContent, headers: headers, keepAlive: keepAlive)
            }
            return
        }
        guard hasOnlyChunkedCoding(head.headers) else {
            refuseCoding(request, kind: plan.kind, rule: plan.rule, target: plan.target)
            return
        }
        if let forced = plan.forced {
            // A WebSocket request's decoder stopped at its end; the connection cannot carry another.
            let keepAlive = head.isKeepAlive && !isWebSocketUpgrade(head)
            answer(head, arrival: request.arrival, url: plan.logURL, kind: forced.body == nil ? .forced : .forcedBody, rule: plan.rule,
                   status: Int(forced.status.code), graphQL: request.name, toldToSend: request.toldToSend, after: plan.delay) { [unowned self] in
                if let body = forced.body {
                    self.sendWhole(status: forced.status, headers: forced.headers, body: body, keepAlive: keepAlive)
                } else {
                    self.sendHead(status: forced.status, headers: forced.headers, keepAlive: keepAlive)
                }
            }
            return
        }
        let proxied = ProxyExchange(front: self, plan: plan, clientHead: head, arrival: request.arrival, toldToSend: request.toldToSend)
        exchange = proxied
        proxied.connect(on: context.eventLoop)
    }

    // MARK: CONNECT

    private func beginConnect(_ head: HTTPRequestHead) {
        guard let (host, port) = connectAuthority(head.uri) else {
            exchange = LocalExchange { [unowned self] in
                self.sendSimple(status: .badRequest, body: "bad CONNECT target\n", contentType: "text/plain; charset=utf-8", keepAlive: false)
            }
            return
        }
        guard !host.contains(":"), proxy.rules.routes(host: host) else {
            refuse(head, url: "\(host.contains(":") ? "[" + host + "]" : host):\(port)")
            return
        }
        exchange = LocalExchange { [unowned self] in self.intercept(host: host, port: port) }
    }

    /// A host the rules do not route. The port is open to every local account
    /// and process, so it is never a tunnel or proxy to anywhere else.
    private func refuse(_ head: HTTPRequestHead, url: String) {
        answer(head, arrival: Arrival(), url: url, kind: .refused, rule: nil, status: 403) { [unowned self] in
            self.sendSimple(status: .forbidden, body: "this proxy serves only its rule hosts\n", contentType: "text/plain; charset=utf-8", keepAlive: false)
        }
    }

    /// A rule host: answer the CONNECT and look at the first bytes inside.
    private func intercept(host: String, port: Int) {
        let tls: NIOSSLContext
        do {
            tls = try proxy.issuer.serverContext(for: host)
        } catch {
            sendSimple(status: .badGateway, body: "could not make a certificate for \(host)\n", contentType: "text/plain; charset=utf-8", keepAlive: false)
            return
        }
        switchToBytes(adding: FirstByteRouter(proxy: proxy, mode: .tunnel(host: host, port: port, tls: tls, phoneDevice: phoneDevice)))
    }

    /// Takes the HTTP handlers off this connection, puts `handler` in their
    /// place, and answers the CONNECT in raw bytes. The encoder goes first: a
    /// raw write through it would not be an HTTP part. The decoder goes last
    /// and hands `handler` any bytes it read past the CONNECT.
    private func switchToBytes(adding handler: ChannelHandler) {
        guard let context else { return }
        let channel = context.channel
        let pipeline = context.pipeline
        exchange = nil
        do {
            let operations = pipeline.syncOperations
            try operations.addHandler(handler)
            let encoder = try operations.context(name: HandlerName.responseEncoder)
            let decoder = try operations.context(name: HandlerName.requestDecoder)
            pipeline.syncOperations.removeHandler(context: encoder, promise: nil)
            pipeline.syncOperations.removeHandler(context: context, promise: nil)
            pipeline.syncOperations.removeHandler(context: decoder, promise: nil)
        } catch {
            channel.close(promise: nil)
            return
        }
        channel.writeAndFlush(channel.allocator.buffer(string: "HTTP/1.1 200 Connection Established\r\n\r\n"), promise: nil)
        channel.read()
    }
}

// MARK: Helpers

func isWebSocketUpgrade(_ head: HTTPRequestHead) -> Bool {
    head.headers[canonicalForm: "upgrade"].contains { $0.lowercased() == "websocket" }
        && head.headers[canonicalForm: "connection"].contains { $0.lowercased() == "upgrade" }
}

/// origin-form is path, then "?" and the query (RFC 9112 3.2.1).
func splitOriginForm(_ uri: String) -> (path: String, query: String?) {
    guard let mark = uri.firstIndex(of: "?") else { return (uri, nil) }
    return (String(uri[..<mark]), String(uri[uri.index(after: mark)...]))
}

/// host:port of a CONNECT (authority-form), read with URLComponents, the host
/// in `asciiHost` form. An IPv6 literal comes back without its brackets.
func connectAuthority(_ uri: String) -> (host: String, port: Int)? {
    guard let parts = URLComponents(string: "//" + uri),
          let encoded = parts.encodedHost, let host = asciiHost(encoded),
          let port = parts.port, (1...65535).contains(port),
          parts.user == nil, parts.password == nil, parts.percentEncodedPath.isEmpty,
          parts.percentEncodedQuery == nil, parts.percentEncodedFragment == nil
    else { return nil }
    return (host, port)
}

/// When a request came in: the time its record shows, and the clock its
/// duration runs on, which a change of the Mac's time does not move. Read
/// together and once, so every record of the request agrees.
struct Arrival {
    let time = Date()
    private let clock = DispatchTime.now()

    var millisecondsSince: Int { Int((DispatchTime.now().uptimeNanoseconds &- clock.uptimeNanoseconds) / 1_000_000) }
}

/// scheme://host[:port]path; the query stays out of the log.
func logURL(_ url: RequestURL) -> String {
    url.scheme.rawValue + "://" + url.authority + url.path
}

extension RequestURL {
    func withScheme(_ scheme: Scheme) -> RequestURL {
        RequestURL(scheme: scheme, host: host, port: port, path: path, query: query) ?? self
    }
}

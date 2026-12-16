import Foundation
import NIOCore
import NIOPosix
import ProxySwitchCore
import Synchronization

/// The devices let through the phone listener and the one pairing token
/// waiting to be used. A device is its source IPv4 address: TCP shows the
/// engine nothing else about it.
final class PhoneAccess: Sendable {
    private struct State {
        var devices: [String] = []
        var token: [UInt8]?
        var expires: ContinuousClock.Instant?
        var channels: [ObjectIdentifier: (device: String, channel: Channel)] = [:]
        var progress: [String: PhoneProgress] = [:]
        var labels: [String: PhoneDeviceLabel] = [:]
    }

    private let state = Mutex(State())
    /// The pairing deadline's clock. Continuous, as the app's own deadline
    /// is: it keeps counting while the Mac sleeps, so a code the app drops
    /// as expired after a wake is expired here too.
    private let now: @Sendable () -> ContinuousClock.Instant

    init(now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }) {
        self.now = now
    }

    func isAllowed(_ device: String) -> Bool {
        state.withLock { $0.devices.contains(device) }
    }

    var devices: [String] { state.withLock { $0.devices } }

    var labels: [String: PhoneDeviceLabel] { state.withLock { $0.labels } }

    var pairingPending: Bool {
        state.withLock { state in
            guard state.token != nil, let expires = state.expires else { return false }
            return expires > now()
        }
    }

    /// Replaces the devices and the pairing token; closes connections from
    /// devices no longer on the list. A label this engine saw itself wins
    /// over the one handed in.
    func reset(devices: [String], labels: [String: PhoneDeviceLabel], token: String?, lifetime: TimeAmount?) {
        let dropped = state.withLock { state -> [Channel] in
            state.devices = Array(devices.prefix(PhoneLink.deviceLimit))
            if let token, let lifetime {
                state.token = Array(token.utf8)
                state.expires = now() + .nanoseconds(lifetime.nanoseconds)
            } else {
                state.token = nil
                state.expires = nil
            }
            let kept = Set(state.devices)
            state.progress = state.progress.filter { kept.contains($0.key) }
            state.labels = labels.merging(state.labels) { _, seen in seen }.filter { kept.contains($0.key) }
            return state.channels.values.filter { !kept.contains($0.device) }.map(\.channel)
        }
        for channel in dropped { channel.close(promise: nil) }
    }

    func setPairing(token: String, lifetime: TimeAmount) {
        state.withLock { state in
            state.token = Array(token.utf8)
            state.expires = now() + .nanoseconds(lifetime.nanoseconds)
        }
    }

    enum PairOutcome: Equatable { case paired, alreadyAllowed, refused, full }

    /// The token is checked in constant time and used up by a match, also
    /// when the device was already on the list.
    func pair(token candidate: String, from device: String) -> PairOutcome {
        state.withLock { state in
            guard let token = state.token, let expires = state.expires, expires > now(),
                  constantTimeEqual(token, Array(candidate.utf8))
            else { return .refused }
            state.token = nil
            state.expires = nil
            if state.devices.contains(device) { return .alreadyAllowed }
            guard state.devices.count < PhoneLink.deviceLimit else { return .full }
            state.devices.append(device)
            return .paired
        }
    }

    func revoke(_ device: String) {
        let closing = state.withLock { state -> [Channel] in
            state.devices.removeAll { $0 == device }
            state.progress[device] = nil
            state.labels[device] = nil
            return state.channels.values.filter { $0.device == device }.map(\.channel)
        }
        for channel in closing { channel.close(promise: nil) }
    }

    /// Records what the engine saw a device let in do, for its setup page.
    /// A device not let in leaves nothing.
    func note(_ fact: PhoneProgress.Fact, from device: String) {
        state.withLock { state in
            guard state.devices.contains(device) else { return }
            state.progress[device, default: PhoneProgress()].note(fact)
        }
    }

    func progress(of device: String) -> PhoneProgress {
        state.withLock { $0.progress[device] ?? PhoneProgress() }
    }

    /// What a device let in showed of itself on its setup page; the last
    /// visit wins. A device not let in leaves nothing.
    func label(_ label: PhoneDeviceLabel, for device: String) {
        state.withLock { state in
            guard state.devices.contains(device) else { return }
            state.labels[device] = label
        }
    }

    func track(_ channel: Channel, device: String) {
        let id = ObjectIdentifier(channel)
        state.withLock { $0.channels[id] = (device, channel) }
        channel.closeFuture.whenComplete { [weak self] _ in
            self?.state.withLock { _ = $0.channels.removeValue(forKey: id) }
        }
    }

    /// Ends every phone connection and forgets the devices and the token.
    func clear() {
        let closing = state.withLock { state -> [Channel] in
            let channels = state.channels.values.map(\.channel)
            state = State()
            return channels
        }
        for channel in closing { channel.close(promise: nil) }
    }
}

/// Equal length is not secret (every token has `PhoneLink.tokenBytes` in
/// hex); the bytes are compared without an early exit.
func constantTimeEqual(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    guard a.count == b.count else { return false }
    var difference: UInt8 = 0
    for index in a.indices { difference |= a[index] ^ b[index] }
    return difference == 0
}

/// Phone connections open at once, in two shares: devices let in, and
/// addresses not let in, which are also held to a few each. A LAN device
/// that never paired can then fill only its own share, never a paired
/// phone's. Which share is decided at accept.
final class PhoneSlots: Sendable {
    enum Slot: Equatable, Sendable {
        case allowed
        case notAllowed(String)
    }

    private struct Count {
        var allowed = 0
        var notAllowed = 0
        var byAddress: [String: Int] = [:]
    }

    private let count = Mutex(Count())

    /// nil when the share is full; the caller then closes the connection.
    func enter(device: String, allowed: Bool) -> Slot? {
        count.withLock { count in
            if allowed {
                guard count.allowed < PhoneLink.connectionLimit else { return nil }
                count.allowed += 1
                return .allowed
            }
            guard count.notAllowed < PhoneLink.unpairedConnectionLimit,
                  count.byAddress[device, default: 0] < PhoneLink.unpairedConnectionsPerAddress
            else { return nil }
            count.notAllowed += 1
            count.byAddress[device, default: 0] += 1
            return .notAllowed(device)
        }
    }

    func leave(_ slot: Slot) {
        count.withLock { count in
            switch slot {
            case .allowed:
                count.allowed -= 1
            case .notAllowed(let device):
                count.notAllowed -= 1
                let left = count.byAddress[device, default: 1] - 1
                count.byAddress[device] = left > 0 ? left : nil
            }
        }
    }
}

/// The second listener, on one LAN address and a fixed port, opened and closed
/// by the owner through the loopback admin path. Not a start argument: on a
/// rule change the new engine starts before the old one stops, so the old one
/// still holds the port then.
final class PhoneListener: @unchecked Sendable {
    let access = PhoneAccess()
    private let group: EventLoopGroup
    private let lock = NSLock()
    private var server: Channel?
    private var bound: (address: String, port: Int)?

    init(group: EventLoopGroup) {
        self.group = group
    }

    var state: PhoneState {
        lock.lock()
        let bound = self.bound
        lock.unlock()
        return PhoneState(open: bound != nil, address: bound?.address, port: bound?.port,
                          devices: bound == nil ? [] : access.devices, labels: bound == nil ? [:] : access.labels, pairingPending: bound != nil && access.pairingPending)
    }

    /// Opens on `request.address`, which must be a private IPv4 address (or
    /// 127.0.0.1, for tests), never every interface. The same address and port
    /// again only replace the devices and the token.
    func open(_ request: PhoneOpenRequest, proxy: ProxyContext) -> EventLoopFuture<Void> {
        let loop = group.next()
        guard PhoneLink.isPrivateIPv4(request.address) || request.address == "127.0.0.1" else {
            return loop.makeFailedFuture(PhoneOpenFailure.addressNotAllowed)
        }
        // Tests listen on loopback, on any port; a LAN address takes the fixed range only.
        guard PhoneLink.allowedPorts.contains(request.port) || (request.address == "127.0.0.1" && (0...65535).contains(request.port)) else {
            return loop.makeFailedFuture(PhoneOpenFailure.portNotAllowed)
        }
        if (request.pairingToken == nil) != (request.pairingSeconds == nil) || (request.pairingSeconds ?? 0) < 0 {
            return loop.makeFailedFuture(PhoneOpenFailure.badRequest)
        }
        let lifetime = request.pairingSeconds.map { TimeAmount.seconds(Int64($0)) }
        lock.lock()
        if let bound, bound.address == request.address, request.port == 0 || bound.port == request.port {
            lock.unlock()
            access.reset(devices: request.devices, labels: request.labels, token: request.pairingToken, lifetime: lifetime)
            return loop.makeSucceededVoidFuture()
        }
        let old = server
        server = nil
        bound = nil
        lock.unlock()
        access.clear()
        let closed = old?.close() ?? loop.makeSucceededVoidFuture()
        let access = self.access
        let slots = PhoneSlots()
        let unpairedLifetime = proxy.options.unpairedPhoneConnectionLifetime
        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.backlog, value: 64)
            // The old engine's closed connections can leave this port in
            // TIME_WAIT. With this option a bind also succeeds next to
            // another socket on 0.0.0.0 and takes its connections to this
            // address, so `nobodyListens` runs first.
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(ChannelOptions.socketOption(.tcp_nodelay), value: 1)
            .childChannelInitializer { channel in
                let device = channel.remoteAddress?.ipAddress
                let allowed = device.map(access.isAllowed) ?? false
                guard let device, let slot = slots.enter(device: device, allowed: allowed) else {
                    channel.close(promise: nil)
                    return channel.eventLoop.makeSucceededVoidFuture()
                }
                channel.closeFuture.whenComplete { _ in slots.leave(slot) }
                if !allowed {
                    // Fixed from accept: a trickle of bytes must not keep the slot.
                    let deadline = channel.eventLoop.scheduleTask(in: unpairedLifetime) { channel.close(promise: nil) }
                    channel.closeFuture.whenComplete { _ in deadline.cancel() }
                }
                access.track(channel, device: device)
                do {
                    try channel.pipeline.syncOperations.addHandler(FirstByteRouter(proxy: proxy, mode: .phone(device: device)))
                    return channel.eventLoop.makeSucceededVoidFuture()
                } catch {
                    return channel.eventLoop.makeFailedFuture(error)
                }
            }
        let group = self.group
        return closed.flatMapErrorThrowing { _ in () }.flatMap {
            Self.nobodyListens(on: request.address, port: request.port, group: group)
        }.flatMap {
            bootstrap.bind(host: request.address, port: request.port)
        }.flatMapErrorThrowing { error -> Channel in
            if let failure = error as? PhoneOpenFailure { throw failure }
            throw Self.failure(error)
        }.map { channel in
            self.lock.lock()
            self.server = channel
            self.bound = (request.address, channel.localAddress?.port ?? request.port)
            self.lock.unlock()
            access.reset(devices: request.devices, labels: request.labels, token: request.pairingToken, lifetime: lifetime)
        }
    }

    func close() -> EventLoopFuture<Void> {
        lock.lock()
        let old = server
        server = nil
        bound = nil
        lock.unlock()
        access.clear()
        return (old?.close() ?? group.next().makeSucceededVoidFuture()).flatMapErrorThrowing { _ in () }
    }

    /// Fails with `portInUse` when a socket of any process or user takes
    /// connections to `address`:`port`, on that address or on 0.0.0.0 (a
    /// bind with SO_REUSEADDR would succeed there and take them over).
    /// Connecting is the one check that sees other users' sockets; a
    /// TIME_WAIT left on the port refuses it, as nothing listens. Port 0
    /// (tests) picks a free port, so there is nothing to check.
    static func nobodyListens(on address: String, port: Int, group: EventLoopGroup) -> EventLoopFuture<Void> {
        let loop = group.next()
        guard port != 0 else { return loop.makeSucceededVoidFuture() }
        let target: SocketAddress
        do {
            target = try SocketAddress(ipAddress: address, port: port)
        } catch {
            return loop.makeFailedFuture(PhoneOpenFailure.addressNotAllowed)
        }
        return ClientBootstrap(group: loop)
            .connectTimeout(.seconds(1))
            .connect(to: target)
            .flatMap { channel in
                channel.close().flatMapErrorThrowing { _ in () }.flatMapThrowing { throw PhoneOpenFailure.portInUse }
            }
            .flatMapError { error in
                if let failure = error as? PhoneOpenFailure { return loop.makeFailedFuture(failure) }
                switch (error as? IOError)?.errnoCode {
                case ECONNREFUSED: return loop.makeSucceededVoidFuture()
                case EADDRNOTAVAIL: return loop.makeFailedFuture(PhoneOpenFailure.addressUnavailable)
                // Unanswered or anything else: not known to be free.
                default: return loop.makeFailedFuture(PhoneOpenFailure.listenFailed)
                }
            }
    }

    private static func failure(_ error: Error) -> PhoneOpenFailure {
        guard let io = error as? IOError else { return .listenFailed }
        switch io.errnoCode {
        case EADDRINUSE: return .portInUse
        case EADDRNOTAVAIL: return .addressUnavailable
        default: return .listenFailed
        }
    }
}

/// What the engine itself saw one device do since it was let in, kept in
/// memory only, for that device's setup page. Forgotten when the device is
/// disconnected or the phone listener closes.
struct PhoneProgress: Equatable, Sendable, Encodable {
    enum Fact: Equatable, Sendable {
        case certificate
        case pac
        /// A request to a rule host came through the proxy, plain http or
        /// inside a CONNECT tunnel.
        case proxied
        case tlsSucceeded
        case tlsFailed
    }

    /// The TLS handshakes inside its CONNECT tunnels: `ok` once any worked,
    /// `failed` while only failures were seen. A failure after a success is
    /// most often another app on the phone that takes no user certificates
    /// or pins its own, so it does not undo the success. The cost: a phone
    /// that removes the certificate later shows no failure until it is
    /// disconnected or the phone listener closes, which forgets this.
    enum TLS: String, Equatable, Sendable, Encodable {
        case none
        case ok
        case failed
    }

    private(set) var certificate = false
    private(set) var pac = false
    private(set) var proxied = false
    private(set) var tls: TLS = .none

    /// The proxy settings are in and a rule host's request came through,
    /// and https did not only fail.
    var isDone: Bool { pac && proxied && tls != .failed }

    mutating func note(_ fact: Fact) {
        switch fact {
        case .certificate: certificate = true
        case .pac: pac = true
        case .proxied: proxied = true
        case .tlsSucceeded:
            proxied = true
            tls = .ok
        case .tlsFailed:
            if tls == .none { tls = .failed }
        }
    }
}

/// The phone a setup page is for, read from its User-Agent only to pick
/// which steps open first and, through `PhoneDeviceLabel(userAgent:)`, what
/// kind of device the panel shows; it never goes into an answer.
enum PhonePlatform: CaseIterable {
    case iOS
    case android
    case other

    /// iPadOS Safari presents itself as a Mac by default; a Mac browser on
    /// the phone listener is rare, so "Macintosh" counts as iOS.
    init(userAgent: String?) {
        guard let agent = userAgent else {
            self = .other
            return
        }
        if agent.contains("Android") {
            self = .android
        } else if ["iPhone", "iPad", "iPod", "Macintosh"].contains(where: agent.contains) {
            self = .iOS
        } else {
            self = .other
        }
    }

    /// An iOS browser other than Safari: another maker's browser (CriOS,
    /// FxiOS, ...) or an app's built-in web view, which leaves out Safari's
    /// own "Safari/" token. Its setup page asks for Safari, where the
    /// certificate's download leads on to installing it.
    static func isOutsideSafari(userAgent: String?) -> Bool {
        guard let agent = userAgent, PhonePlatform(userAgent: agent) == .iOS else { return false }
        guard agent.contains("Safari/") else { return true }
        return ["CriOS/", "FxiOS/", "EdgiOS/", "OPiOS/", "OPT/", "GSA/", "DuckDuckGo/", "Whale/", "Chrome/", "Edg/"].contains(where: agent.contains)
    }
}

extension PhoneDeviceLabel {
    /// The one reading of a setup page's User-Agent into a label, on top of
    /// `PhonePlatform`. iOS splits into iPhone and iPad by their own token; a
    /// "Macintosh" agent (iPadOS Safari, or a Mac) and an iPod are `other`,
    /// since neither name can be told for sure. Only Android browsers name a
    /// model, and a reduced agent's "K" is no model.
    init(userAgent: String?) {
        switch PhonePlatform(userAgent: userAgent) {
        case .android:
            self.init(kind: .android, model: userAgent.flatMap(Self.androidModel))
        case .iOS:
            let agent = userAgent ?? ""
            if agent.contains("iPad") {
                self.init(kind: .iPad, model: nil)
            } else if agent.contains("iPhone"), !agent.contains("iPod") {
                self.init(kind: .iPhone, model: nil)
            } else {
                self.init(kind: .other, model: nil)
            }
        case .other:
            self.init(kind: .other, model: nil)
        }
    }

    /// The part after "Android <version>" in the agent's first parenthesized
    /// comment ("Linux; Android 14; Pixel 8 Build/AP2A"), past a locale
    /// ("ko-kr"), "U", "wv" and Firefox's "Mobile", "Tablet" and "rv:",
    /// without its " Build/" suffix.
    private static func androidModel(_ agent: String) -> String? {
        guard let open = agent.firstIndex(of: "(") else { return nil }
        let rest = agent[agent.index(after: open)...]
        guard let close = rest.firstIndex(of: ")") else { return nil }
        let parts = rest[..<close].split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let android = parts.firstIndex(where: { $0.hasPrefix("Android") }) else { return nil }
        let skipped: Set<String> = ["U", "wv", "Mobile", "Tablet"]
        guard var model = parts[(android + 1)...].first(where: { part in
            !skipped.contains(part) && !part.hasPrefix("rv:") && !isLocale(part)
        }) else { return nil }
        if let build = model.range(of: " Build/") { model = String(model[..<build.lowerBound]) }
        return model == "K" ? nil : model
    }

    /// "ko", "en-us", "zh-CN": two letters, then optionally "-" or "_" and two more.
    private static func isLocale(_ part: String) -> Bool {
        let scalars = Array(part.unicodeScalars)
        func letters(_ slice: ArraySlice<Unicode.Scalar>) -> Bool {
            slice.count == 2 && slice.allSatisfy { ("a"..."z").contains($0) || ("A"..."Z").contains($0) }
        }
        switch scalars.count {
        case 2: return letters(scalars[0..<2])
        case 5: return (scalars[2] == "-" || scalars[2] == "_") && letters(scalars[0..<2]) && letters(scalars[3..<5])
        default: return false
        }
    }
}

/// The pages a phone sees on the phone listener, in `Language.current`.
/// Only the setup page runs a script, and the steps read whole without it.
enum PhonePage {
    /// For a device let in: what to set up, what the engine has seen so far,
    /// and how to undo it later. `safariAddress` is this page's own address,
    /// given when an iPhone opened it outside Safari, to open it there.
    static func setup(pacURL: String, platform: PhonePlatform, progress: PhoneProgress, nonce: String,
                      safariAddress: String? = nil) -> Page {
        let order: [PhonePlatform] = platform == .android ? [.android, .iOS] : [.iOS, .android]
        let steps = HTML.joined(order.map { steps(for: $0, open: $0 == platform, pacURL: pacURL, safariAddress: safariAddress) })
        let pick: HTML = platform == .other ? "<p class=\"muted\">\(t("쓰는 휴대폰을 골라 펼쳐 주세요.", "Open the steps for your phone."))</p>" : .empty
        let body: HTML = """
        <p class="eyebrow">Proxy Switch · \(t("이 Mac", "this Mac"))</p>
        <h1>\(t("이 휴대폰을 연결했어요", "This phone is connected"))</h1>
        <p>\(t("아래 두 단계를 마치면 이 Mac 의 규칙이 이 휴대폰 브라우저에도 적용돼요.", "Finish the two steps below and this Mac’s rules apply in this phone’s browser too."))</p>
        \(progressSection(progress, platform: platform, safariAddress: safariAddress))
        <h2>\(t("설정하기", "Set Up"))</h2>
        \(pick)\(steps)
        <h2>\(t("다 쓴 뒤 되돌리기", "When You’re Done"))</h2>
        <ul>
        <li>\(t("Wi-Fi 프록시를 다시 ‘끔’으로 돌려요.", "Set the Wi-Fi proxy back to Off."))</li>
        <li>\(t("iPhone: 설정 → 일반에서 설치한 Proxy Switch 프로필을 찾아 지워요.", "iPhone: in Settings → General, find the Proxy Switch profile you installed and remove it."))</li>
        <li>\(t("Android: 설정에서 ‘인증서’를 검색해 설치된 인증서를 보는 메뉴를 열고, Proxy Switch 인증서를 지워요. 메뉴 이름은 기기마다 달라요.", "Android: in Settings, search for “certificate”, open the option that shows installed certificates, and remove the Proxy Switch certificate. Menu names vary by phone."))</li>
        </ul>
        """
        return PageFrame.page(title: t("휴대폰 설정", "Phone Setup") + " · Proxy Switch", kind: .script(script, nonce: nonce), body: body)
    }

    static func full() -> Page {
        PageFrame.page(title: t("연결한 기기가 너무 많아요", "Too many devices are connected") + " · Proxy Switch", kind: .noScript, body: """
        <p class="eyebrow">Proxy Switch · \(t("이 Mac", "this Mac"))</p>
        <h1>\(t("연결한 기기가 너무 많아요", "Too many devices are connected"))</h1>
        <p>\(t("Mac 에서 쓰지 않는 기기를 끊은 뒤, 새 코드를 만들어 다시 찍어 주세요.", "Disconnect a device you don’t use on the Mac, then make a new code and scan it again."))</p>
        """)
    }

    /// A pairing code that expired, was used, or never was one. Any device
    /// on the network can get this answer, so it names neither the app nor
    /// this Mac; a device already let in also gets the way to its setup page.
    static func unusableCode(deviceAllowed: Bool) -> Page {
        let setupLink: HTML = deviceAllowed
            ? "<p class=\"actions\"><a class=\"button\" href=\"\(PhoneLink.setupPath)\">\(t("이 휴대폰의 설정 안내 보기", "See This Phone’s Setup"))</a></p>"
            : .empty
        return PageFrame.page(title: t("이 코드는 쓸 수 없어요", "This code can’t be used"), kind: .noScript, body: """
        <h1>\(t("이 코드는 쓸 수 없어요", "This code can’t be used"))</h1>
        <p>\(t("코드가 만료됐거나 이미 쓰였어요. Mac 화면에서 새 코드를 만들어 다시 찍어 주세요.", "It expired or was already used. Make a new code on the Mac’s screen and scan it again."))</p>
        \(setupLink)
        """)
    }

    private static func progressSection(_ progress: PhoneProgress, platform: PhonePlatform, safariAddress: String?) -> HTML {
        func check(_ key: String, _ state: CheckState, yes: String, no: String, fix: String? = nil) -> HTML {
            let fixText: HTML = fix.map { "<span class=\"fix\">\($0)</span>" } ?? .empty
            return "<li data-step=\"\(key)\" class=\"\(state.rawValue)\"><span class=\"mark\" aria-hidden=\"true\"></span><span class=\"yes\">\(yes)</span><span class=\"no\">\(no)</span>\(fixText)</li>"
        }
        return """
        <section id="progress" aria-live="polite">
        <h2>\(t("진행 상황", "Progress"))</h2>
        <div id="finished" class="finished"\(progress.isDone ? HTML.empty : " hidden")><p class="status">\(t("다 됐어요", "All set"))</p><p>\(t("규칙에 넣은 사이트를 이 휴대폰 브라우저로 열어 보세요. Mac 의 최근 요청 기록에도 보여요.", "Open a site from your rules in this phone’s browser. It also shows in Recent Requests on the Mac."))</p></div>
        <ul class="checks">
        \(check("certificate", CheckState.certificate(progress), yes: t("인증서를 내려받았어요", "Certificate downloaded"), no: t("인증서를 아직 내려받지 않았어요", "Certificate not downloaded yet"),
                fix: t("인증서는 내려받았어요. 설치와 신뢰는 아래에서 확인해요", "Certificate downloaded. Check below that it’s installed and trusted")))
        \(check("pac", progress.pac ? .done : .todo, yes: t("휴대폰이 프록시 설정을 읽었어요", "The phone read the proxy settings"), no: t("휴대폰이 아직 프록시 설정을 읽지 않았어요", "The phone hasn’t read the proxy settings yet")))
        \(check("proxied", progress.proxied ? .done : .todo, yes: t("규칙에 넣은 주소로 간 요청이 이 Mac 을 거쳤어요", "A request to a rule’s address went through this Mac"), no: t("규칙에 넣은 주소로 간 요청이 아직 없어요", "No request to a rule’s address yet")))
        </ul>
        \(httpsTrouble(progress, platform: platform, safariAddress: safariAddress))
        <p class="muted small"><span id="live" hidden>\(t("이 페이지를 열어 두면 저절로 바뀌어요.", "This updates on its own while the page is open."))</span><noscript>\(t("새로고침하면 지금 상태가 보여요.", "Reload to see the latest."))</noscript></p>
        </section>
        """
    }

    /// A progress line's mark. The script sets the same names.
    private enum CheckState: String {
        case done
        case todo
        /// Done, yet not enough: shown with a warning mark.
        case warn

        /// A download says nothing of installing or trusting, so after a
        /// failed https handshake it no longer reads as done.
        static func certificate(_ progress: PhoneProgress) -> CheckState {
            guard progress.certificate else { return .todo }
            return progress.tls == .failed ? .warn : .done
        }
    }

    /// What to check after an https handshake failed, in place on the
    /// progress list: where the profile and its trust switch are, and how to
    /// get the certificate again. The engine cannot tell a missing profile
    /// from trust left off, but it does know whether this device downloaded
    /// the certificate since it was let in; that picks one of two orders, and
    /// the script switches between them as it changes.
    private static func httpsTrouble(_ progress: PhoneProgress, platform: PhonePlatform, safariAddress: String?) -> HTML {
        func variant(seen: Bool, _ content: HTML) -> HTML {
            "<div data-certificate=\"\(seen ? "seen" : "unseen")\"\(progress.certificate == seen ? HTML.empty : " hidden")>\(content)</div>"
        }
        let notSeen: HTML = "<p>\(t("이 Mac 은 이 휴대폰이 인증서를 내려받는 걸 아직 보지 못했어요. 예전에 설치했다가 지웠다면 다시 설치해야 해요.", "This Mac hasn’t seen this phone download the certificate yet. If you installed it before and removed it, install it again."))</p>"
        func orders(for platform: PhonePlatform) -> HTML {
            switch platform {
            case .iOS, .other:
                let seenOrder: HTML = """
                <p>\(t("인증서는 내려받았지만, 설치나 신뢰 켜기가 남아 있을 수 있어요. 아래 순서로 확인해 주세요.", "The certificate was downloaded, but it may not be installed or trusted yet. Check in this order."))</p>
                <ol>
                <li>\(t("설정 → 일반에서 프로필을 모아 둔 항목(예: VPN 및 기기 관리)을 열어 Proxy Switch 프로필이 설치돼 있는지 봐요.", "In Settings → General, open the item that lists profiles (such as VPN & Device Management) and check that the Proxy Switch profile is installed."))</li>
                <li>\(t("설정 → 일반 → 정보 → 인증서 신뢰 설정에서 Proxy Switch 인증서의 스위치가 켜져 있는지 봐요. 꺼져 있으면 켜요.", "In Settings → General → About → Certificate Trust Settings, check that the switch for the Proxy Switch certificate is on. If it’s off, turn it on."))</li>
                <li>\(t("1번에서 프로필이 없으면 다시 받아요. Safari 에서 아래 ‘인증서 받기’를 눌러 내려받기를 허용하고, 설정 앱 위쪽에 보이는 내려받은 프로필을 눌러 설치한 뒤 2번의 스위치를 켜요.", "If step 1 shows no profile, get it again: in Safari, tap Get the Certificate below and allow the download, tap the downloaded profile near the top of Settings to install it, then turn on the switch from step 2."))</li>
                </ol>
                """
                let unseenOrder: HTML = """
                \(notSeen)
                <ol>
                <li>\(t("Safari 에서 아래 ‘인증서 받기’를 눌러 내려받기를 허용해요.", "In Safari, tap Get the Certificate below and allow the download."))</li>
                <li>\(t("설정 앱을 열고, 위쪽에 보이는 내려받은 프로필을 눌러 설치해요.", "Open Settings, tap the downloaded profile near the top, and install it."))</li>
                <li>\(t("설정 → 일반 → 정보 → 인증서 신뢰 설정에서 Proxy Switch 인증서의 스위치를 켜요.", "Go to Settings → General → About → Certificate Trust Settings and turn on the switch for the Proxy Switch certificate."))</li>
                </ol>
                <p class="muted small">\(t("프로필이 이미 설치돼 있다면 3번만 하면 돼요.", "If the profile is already installed, step 3 is all you need."))</p>
                """
                return "\(variant(seen: true, seenOrder))\(variant(seen: false, unseenOrder))"
            case .android:
                let steps: HTML = """
                <ol>
                <li>\(t("설정에서 ‘인증서’를 검색해 설치된 인증서를 보는 메뉴를 열고, Proxy Switch 인증서가 있는지 봐요. 메뉴 이름은 기기마다 달라요.", "In Settings, search for “certificate”, open the option that shows installed certificates, and check that the Proxy Switch certificate is there. Menu names vary by phone."))</li>
                <li>\(t("없으면 아래 ‘인증서 받기’로 다시 받고, 설정에서 ‘인증서’를 검색해 CA 인증서로 설치해요.", "If it isn’t, get it again with Get the Certificate below, then in Settings search for “certificate” and install it as a CA certificate."))</li>
                </ol>
                """
                let seenLead: HTML = "<p>\(t("인증서는 내려받았지만, 아직 설치되지 않았을 수 있어요. 아래 순서로 확인해 주세요.", "The certificate was downloaded, but it may not be installed yet. Check in this order."))</p>"
                return "\(variant(seen: true, "\(seenLead)\(steps)"))\(variant(seen: false, "\(notSeen)\(steps)"))"
            }
        }
        let content: HTML = switch platform {
        case .iOS: orders(for: .iOS)
        case .android: orders(for: .android)
        case .other: "<h3>iPhone · iPad</h3>\(orders(for: .iOS))<h3>Android</h3>\(orders(for: .android))"
        }
        let safari: HTML = safariAddress.map { safariHint(id: "setup-trouble", address: $0) } ?? .empty
        return """
        <div id="tls-failed" class="trouble"\(progress.tls == .failed ? HTML.empty : " hidden")>
        <p class="alert">\(t("https 연결이 실패했어요", "An https connection failed"))</p>
        \(content)
        \(certificateButton)\(safari)
        </div>
        """
    }

    private static var certificateButton: HTML {
        "<p><a class=\"button\" href=\"\(PhoneLink.certificatePath)\">\(t("인증서 받기", "Get the Certificate"))</a></p>"
    }

    /// For an iPhone that opened this page outside Safari: the page's own
    /// address, to paste into Safari.
    private static func safariHint(id: String, address: String) -> HTML {
        """
        <p><strong>\(t("Safari 로 다시 열어 주세요.", "Open this page in Safari."))</strong> \(t("iPhone 은 Safari 에서 받아야 인증서를 설치할 수 있어요. 아래 주소를 복사해 Safari 주소창에 붙여 넣어요.", "On iPhone, the certificate installs only when downloaded in Safari. Copy the address below and paste it into Safari’s address bar."))</p>
        \(copyBox(id: id, address: address))
        """
    }

    /// The address wraps rather than scrolls, so the whole of it shows on a
    /// narrow phone; a tap selects all of it for a long-press copy.
    private static func copyBox(id: String, address: String) -> HTML {
        """
        <div class="copy"><code id="\(id)" class="address">\(address)</code>\
        <button class="button quiet" type="button" data-copy="\(id)" data-done="\(t("복사했어요", "Copied"))" data-fail="\(t("길게 눌러 복사해요", "Press and hold to copy"))" hidden>\(t("복사", "Copy"))</button></div>
        <p class="muted small">\(t("버튼이 안 되면 주소를 길게 눌러 복사해요.", "If the button doesn’t work, press and hold the address to copy it."))</p>
        """
    }

    private static func steps(for platform: PhonePlatform, open: Bool, pacURL: String, safariAddress: String?) -> HTML {
        let certificate = certificateButton
        let content: HTML
        switch platform {
        case .iOS, .other:
            content = """
            <h3>\(t("1. 인증서를 설치하고 신뢰 켜기", "1. Install the certificate and trust it"))</h3>
            \(certificate)\(safariAddress.map { safariHint(id: "setup-steps", address: $0) } ?? .empty)
            <ol>
            <li>\(t("설정 앱을 열고, 위쪽에 보이는 내려받은 프로필을 눌러 설치해요.", "Open Settings, tap the downloaded profile near the top, and install it."))</li>
            <li>\(t("설정 → 일반 → 정보 → 인증서 신뢰 설정에서 Proxy Switch 인증서의 신뢰를 켜요.", "Go to Settings → General → About → Certificate Trust Settings and turn on trust for the Proxy Switch certificate."))</li>
            </ol>
            <h3>\(t("2. Wi-Fi 프록시를 자동으로 두기", "2. Set the Wi-Fi proxy to automatic"))</h3>
            \(copyBox(id: "pac-ios", address: pacURL))
            <ol>
            <li>\(t("설정 → Wi-Fi 에서 연결된 네트워크 옆 ⓘ 를 눌러요.", "Go to Settings → Wi-Fi and tap ⓘ next to the network you’re on."))</li>
            <li>\(t("맨 아래 프록시 항목에서 ‘자동’을 고르고, URL 칸에 주소를 붙여 넣은 뒤 저장해요.", "At the bottom, tap Configure Proxy, choose Automatic, paste the address into URL, and save."))</li>
            </ol>
            """
        case .android:
            content = """
            <h3>\(t("1. 인증서 설치하기", "1. Install the certificate"))</h3>
            \(certificate)
            <ol>
            <li>\(t("설정에서 ‘인증서’를 검색해 CA 인증서를 설치하는 메뉴를 열어요. 기기마다 메뉴 이름이 조금 달라요.", "In Settings, search for “certificate” and open the option to install a CA certificate. Menu names vary by phone."))</li>
            <li>\(t("경고가 나와도 설치를 이어 가고, 내려받은 proxy-switch-ca.cer 파일을 골라요.", "If a warning appears, continue, then pick the downloaded proxy-switch-ca.cer file."))</li>
            </ol>
            <p class="muted small">\(t("Android 에서는 브라우저로 확인해요. 앱은 사용자 인증서를 받아들이는 앱만 돼요.", "On Android, check in the browser. Apps work only if they accept user certificates."))</p>
            <h3>\(t("2. Wi-Fi 프록시를 자동으로 두기", "2. Set the Wi-Fi proxy to automatic"))</h3>
            \(copyBox(id: "pac-android", address: pacURL))
            <ol>
            <li>\(t("Pixel 기준: 설정 → 네트워크 및 인터넷 → 인터넷에서 연결된 네트워크를 고르고 수정(연필)을 눌러요.", "On a Pixel: go to Settings → Network & internet → Internet, pick the network you’re on, and tap Edit (the pencil)."))</li>
            <li>\(t("고급 옵션을 펼쳐 프록시 유형에서 자동 설정(PAC)을 고르고, 주소를 붙여 넣은 뒤 저장해요.", "Open Advanced options, set the proxy to automatic configuration (PAC), paste the address, and save."))</li>
            </ol>
            """
        }
        let name = platform == .android ? "Android" : "iPhone · iPad"
        return "<details\(open ? " open" : HTML.empty)><summary>\(name)</summary>\(content)</details>"
    }

    /// Copies the PAC address and keeps the progress current while the page
    /// is shown. Writes no words of its own: every sentence is in the page.
    private static let script: HTML = """
    (function(){\
    var d=document;\
    d.getElementById('live').hidden=false;\
    Array.prototype.forEach.call(d.querySelectorAll('[data-copy]'),function(b){\
    b.hidden=false;\
    b.addEventListener('click',function(){\
    var f=d.getElementById(b.getAttribute('data-copy'));var ok=false;\
    var s=window.getSelection();var r=d.createRange();r.selectNodeContents(f);s.removeAllRanges();s.addRange(r);\
    try{ok=d.execCommand('copy');}catch(e){}\
    b.textContent=b.getAttribute(ok?'data-done':'data-fail');});});\
    function set(k,v){var e=d.querySelector('[data-step="'+k+'"]');if(e){e.className=v;}}\
    function poll(){if(d.hidden){return;}\
    fetch('\(PhoneLink.setupStatusPath)',{cache:'no-store',credentials:'omit'}).then(function(r){return r.ok?r.json():null;}).then(function(s){if(!s){return;}\
    var f=s.tls==='failed';\
    set('certificate',s.certificate?(f?'warn':'done'):'todo');set('pac',s.pac?'done':'todo');set('proxied',s.proxied?'done':'todo');\
    d.getElementById('tls-failed').hidden=!f;\
    Array.prototype.forEach.call(d.querySelectorAll('[data-certificate]'),function(e){e.hidden=(e.getAttribute('data-certificate')==='seen')!==!!s.certificate;});\
    d.getElementById('finished').hidden=!(s.pac&&s.proxied&&!f);}).catch(function(){});}\
    setInterval(poll,3000);d.addEventListener('visibilitychange',poll);})();
    """

    private static func t(_ korean: String, _ english: String) -> String {
        Language.current.text(korean, english)
    }
}

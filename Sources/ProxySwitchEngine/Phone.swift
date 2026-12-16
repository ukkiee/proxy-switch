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
        var expires: NIODeadline?
        var channels: [ObjectIdentifier: (device: String, channel: Channel)] = [:]
    }

    private let state = Mutex(State())

    func isAllowed(_ device: String) -> Bool {
        state.withLock { $0.devices.contains(device) }
    }

    var devices: [String] { state.withLock { $0.devices } }

    var pairingPending: Bool {
        state.withLock { state in
            guard state.token != nil, let expires = state.expires else { return false }
            return expires > .now()
        }
    }

    /// Replaces the devices and the pairing token; closes connections from
    /// devices no longer on the list.
    func reset(devices: [String], token: String?, lifetime: TimeAmount?) {
        let dropped = state.withLock { state -> [Channel] in
            state.devices = Array(devices.prefix(PhoneLink.deviceLimit))
            if let token, let lifetime {
                state.token = Array(token.utf8)
                state.expires = .now() + lifetime
            } else {
                state.token = nil
                state.expires = nil
            }
            let kept = Set(state.devices)
            return state.channels.values.filter { !kept.contains($0.device) }.map(\.channel)
        }
        for channel in dropped { channel.close(promise: nil) }
    }

    func setPairing(token: String, lifetime: TimeAmount) {
        state.withLock { state in
            state.token = Array(token.utf8)
            state.expires = .now() + lifetime
        }
    }

    enum PairOutcome: Equatable { case paired, alreadyAllowed, refused, full }

    /// The token is checked in constant time and used up by a match, also
    /// when the device was already on the list.
    func pair(token candidate: String, from device: String) -> PairOutcome {
        state.withLock { state in
            guard let token = state.token, let expires = state.expires, expires > .now(),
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
            return state.channels.values.filter { $0.device == device }.map(\.channel)
        }
        for channel in closing { channel.close(promise: nil) }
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
                          devices: bound == nil ? [] : access.devices, pairingPending: bound != nil && access.pairingPending)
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
            access.reset(devices: request.devices, token: request.pairingToken, lifetime: lifetime)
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
            access.reset(devices: request.devices, token: request.pairingToken, lifetime: lifetime)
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

/// The page a phone sees after opening the pairing QR code, in
/// `Language.current`. Every value in it is the engine's own, escaped anyway.
enum PhonePage {
    static func paired(pacURL: String) -> String {
        page(title: t("이 휴대폰을 연결했어요", "This phone is connected"), body: """
        <ol>
        <li><a href="\(PhoneLink.certificatePath)">\(t("인증서 받기", "Get the certificate"))</a>: \(ErrorPage.escape(t(
            "iPhone은 설정에서 프로필을 설치한 뒤 일반 → 정보 → 인증서 신뢰 설정에서 신뢰를 켜요. Android는 설정의 보안 메뉴에서 CA 인증서로 설치해요.",
            "On iPhone, install the profile in Settings, then turn on trust in General → About → Certificate Trust Settings. On Android, install it as a CA certificate from the security settings.")))</li>
        <li>\(ErrorPage.escape(t("Wi-Fi 설정의 프록시를 자동으로 두고 이 주소를 넣어요:", "Set this Wi-Fi network's proxy to Automatic with this URL:")))<br><code>\(ErrorPage.escape(pacURL))</code></li>
        </ol>
        """)
    }

    static func full() -> String {
        page(title: t("연결한 기기가 너무 많아요", "Too many devices are connected"),
             body: "<p>" + ErrorPage.escape(t("Mac에서 쓰지 않는 기기를 끊고 다시 열어 주세요.", "Disconnect a device on the Mac, then open this again.")) + "</p>")
    }

    private static func t(_ korean: String, _ english: String) -> String {
        Language.current.text(korean, english)
    }

    private static func page(title: String, body: String) -> String {
        """
        <!doctype html>
        <html lang="\(Language.current.rawValue)"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Proxy Switch</title></head>
        <body style="font-family: -apple-system, sans-serif; margin: 24px; line-height: 1.5">
        <h1 style="font-size: 20px">\(ErrorPage.escape(title))</h1>
        \(body)
        </body></html>

        """
    }
}

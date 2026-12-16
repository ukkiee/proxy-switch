import Foundation
import ProxySwitchCore

/// The phone connection as the app and `pxs` see it.
public struct PhoneStatus: Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        /// The engine listens on the LAN address.
        case open
        /// On with nothing routed: no engine, so nothing listens until a rule routes.
        case waiting
    }

    public let state: State
    public let address: String
    public let port: Int
    public let devices: [String]
    /// By address, for the devices that opened their setup page.
    public let labels: [String: PhoneDeviceLabel]
    /// The QR code's URL while a pairing token waits to be used. For the app
    /// only: `json`, which the socket sends, leaves it out.
    public let pairURL: String?
    public let pairingRemaining: Duration?

    public init(state: State, address: String, port: Int, devices: [String], labels: [String: PhoneDeviceLabel] = [:],
                pairURL: String? = nil, pairingRemaining: Duration? = nil) {
        self.state = state
        self.address = address
        self.port = port
        self.devices = devices
        self.labels = labels.filter { devices.contains($0.key) }
        self.pairURL = pairURL
        self.pairingRemaining = pairingRemaining
    }

    public var pacURL: String { PhoneLink.pacURL(address: address, port: port) }
    public var certificateURL: String { PhoneLink.certificateURL(address: address, port: port) }

    public var json: JSONValue {
        .object([
            "state": .string(state.rawValue),
            "address": .string(address),
            "port": .int(port),
            "pacURL": .string(pacURL),
            "certificateURL": .string(certificateURL),
            "devices": .array(devices.map(JSONValue.string)),
            "deviceDetails": .array(devices.map { device in
                var object: [String: JSONValue] = ["address": .string(device)]
                if let label = labels[device] {
                    object["kind"] = .string(label.kind.rawValue)
                    if let model = label.model { object["model"] = .string(model) }
                }
                return .object(object)
            }),
        ])
    }
}

/// Why the phone connection closed without being turned off.
public enum PhoneEnd: String, Codable, Sendable {
    /// The Mac's address changed or went away; it opens again only by hand.
    case networkChanged
    /// Same address, but the router could not be read to tell this network
    /// from another; turning it on again a moment later may read it.
    case routerUnreadable
    /// After a rule change the new engine could not take the port.
    case reopenFailed
}

/// The phone connection of this on period, kept by the Controller in memory
/// only: never saved, so the app always starts with it off. `router` is the
/// network it was opened on: another LAN can give the Mac the same address.
struct PhoneSession {
    let address: String
    let router: LANRouter
    let port: Int
    var devices: [String] = []
    var labels: [String: PhoneDeviceLabel] = [:]
    var pairing: (token: String, deadline: Duration)?
}

extension Controller {
    // MARK: Phone connection

    /// Opens the phone listener on the Mac's private LAN address. Routing
    /// has to be on; turning it off closes the phone connection too.
    public func phoneOn(port requested: Int?) async -> Result<PhoneStatus, ControlError> {
        await change {
            let port = requested ?? phone?.port ?? PhoneLink.defaultPort
            guard PhoneLink.allowedPorts.contains(port) else {
                return .failure(ControlError(.usage, "the phone port must be \(PhoneLink.allowedPorts.lowerBound)-\(PhoneLink.allowedPorts.upperBound)",
                                             detail: .int(port)))
            }
            guard power == .on else {
                return .failure(ControlError(.phoneNeedsRouting, "routing is off; the phone connection opens only while it is on"))
            }
            let network: (address: String, router: LANRouter)
            switch Self.lanNetwork(env.lanAddress?.primaryNetwork()) {
            case .success(let found): network = found
            case .failure(let error): return .failure(error)
            }
            if let phone, phone.address == network.address, phone.router == network.router, phone.port == port {
                return .success(phoneStatus()!)
            }
            if let error = portTakenByOther(port) { return .failure(error) }
            if let run = running, phone != nil { await phoneClose(on: run) }
            phoneEnded = nil
            phone = PhoneSession(address: network.address, router: network.router, port: port)
            if let run = running {
                if case .failure(let error) = await phoneOpen(on: run) {
                    phone = nil
                    return .failure(error)
                }
            }
            publish()
            return .success(phoneStatus()!)
        }
    }

    public func phoneOff() async -> Result<Void, ControlError> {
        await change {
            if let run = running, phone != nil { await phoneClose(on: run) }
            phone = nil
            phoneEnded = nil
            return .success(())
        }
    }

    /// A new one-time pairing token for the QR code; the earlier one stops
    /// working. The app's screen asks for it; `pxs` has no way to.
    public func phonePairing() async -> Result<String, ControlError> {
        await change {
            guard var session = phone, let run = running else {
                return .failure(ControlError(.notFound, "the phone connection is not open"))
            }
            let token = env.pairingToken()
            let body = PhonePairingRequest(token: token, seconds: Int(PhoneLink.pairingLifetime.components.seconds))
            guard case .success(let reply) = await phoneAdmin(run, "POST", PhoneLink.adminPairingComponent, body: body), reply.status == 200 else {
                return .failure(ControlError(.engineFailed, "the engine did not take the pairing code"))
            }
            session.pairing = (token, env.clock.now() + PhoneLink.pairingLifetime)
            phone = session
            return .success(PhoneLink.pairURL(address: session.address, port: session.port, token: token))
        }
    }

    public func phoneDisconnect(_ device: String) async -> Result<Void, ControlError> {
        await change {
            guard let run = running, phone != nil else { return .failure(ControlError(.notFound, "the phone connection is not open")) }
            let reply = await phoneAdmin(run, "POST", PhoneLink.adminRevokeComponent, body: PhoneRevokeRequest(device: device))
            guard case .success(let answer) = reply, answer.status == 200, let state = Self.phoneState(answer) else {
                return .failure(ControlError(.engineFailed, "the engine did not answer"))
            }
            take(state)
            return .success(())
        }
    }

    /// Reads which devices paired since; the app's phone screen asks while it shows.
    public func refreshPhone() async {
        await serial {
            guard let run = running, phone != nil else { return }
            await phoneCapture(run)
        }
    }

    // MARK: Inside the Controller

    func phoneStatus() -> PhoneStatus? {
        guard let phone else { return nil }
        let now = env.clock.now()
        let pending = phone.pairing.flatMap { $0.deadline > now ? $0 : nil }
        return PhoneStatus(state: running == nil ? .waiting : .open, address: phone.address, port: phone.port, devices: phone.devices, labels: phone.labels,
                           pairURL: pending.map { PhoneLink.pairURL(address: phone.address, port: phone.port, token: $0.token) },
                           pairingRemaining: pending.map { $0.deadline - now })
    }

    /// The private address and the router in `network`, or why there are
    /// none. A router that cannot be read fails too, with its own kind: there
    /// would be nothing to tell this network from the next one by, and unlike
    /// a missing private network it often reads fine a moment later.
    private static func lanNetwork(_ network: LANNetwork?) -> Result<(address: String, router: LANRouter), ControlError> {
        guard let network else {
            return .failure(ControlError(.phoneNoNetwork, "this Mac has no IPv4 network to listen on"))
        }
        guard PhoneLink.isPrivateIPv4(network.address) else {
            return .failure(ControlError(.phoneNoNetwork, "this Mac's address is not a private one; the phone connection opens only on a home or office LAN",
                                         detail: .string(network.address)))
        }
        switch network.router {
        case .found(let router):
            return .success((network.address, router))
        case .unreadable(let why):
            return .failure(ControlError(.phoneRouterUnreadable, "this network's router could not be read yet; try again in a moment", detail: .string(why)))
        }
    }

    /// Another process on the port, by this user's listening sockets. One on
    /// 127.0.0.1 only does not clash with a LAN address.
    private func portTakenByOther(_ port: Int) -> ControlError? {
        guard case .success(let sockets)? = env.listeningPorts?.scan() else { return nil }
        let engine = running?.process.pid
        guard let other = sockets.first(where: { $0.port == port && $0.pid != engine && $0.address != .loopback }) else { return nil }
        return ControlError(.phonePortInUse, "port \(port) is in use by \(other.process); choose another with --port",
                            detail: .object(["port": .int(port), "process": .string(other.process), "pid": .int(Int(other.pid))]))
    }

    /// Opens the session on `run` with the devices it had. Never with a
    /// pairing code: one the Controller still counts as unused may have been
    /// used on the engine before, so it is never handed on.
    func phoneOpen(on run: EngineRun) async -> Result<Void, ControlError> {
        guard let session = phone else { return .success(()) }
        let body = PhoneOpenRequest(address: session.address, port: session.port, devices: session.devices, labels: session.labels)
        switch await phoneAdmin(run, "PUT", nil, body: body) {
        case .success(let reply) where reply.status == 200:
            if let state = Self.phoneState(reply) { take(state) }
            return .success(())
        case .success(let reply):
            let failure = (try? JSONDecoder().decode([String: PhoneOpenFailure].self, from: reply.body))?["error"]
            if failure == .portInUse {
                return .failure(ControlError(.phonePortInUse, "port \(session.port) is in use; choose another with --port", detail: .int(session.port)))
            }
            if failure == .addressUnavailable {
                return .failure(ControlError(.phoneNoNetwork, "the address \(session.address) is no longer this Mac's"))
            }
            return .failure(ControlError(.engineFailed, "the engine did not open the phone connection",
                                         detail: .string(failure?.rawValue ?? "status \(reply.status)")))
        case .failure(let failure):
            return .failure(ControlError(.engineFailed, "the engine did not answer", detail: .string(failure.detail)))
        }
    }

    func phoneClose(on run: EngineRun) async {
        _ = await phoneAdmin(run, "DELETE", nil, body: Optional<PhoneRevokeRequest>.none)
    }

    /// Keeps the devices the engine let in, before that engine stops.
    func phoneCapture(_ run: EngineRun) async {
        guard phone != nil, case .success(let reply) = await phoneAdmin(run, "GET", nil, body: Optional<PhoneRevokeRequest>.none),
              reply.status == 200, let state = Self.phoneState(reply)
        else { return }
        take(state)
    }

    /// After a new engine took over: the phone listener opens on it, or the
    /// session ends and says why.
    /// The pairing code stays behind: a phone could use it on the old engine
    /// after its devices were read, and the screen asks for a new one.
    func phoneMoved(to run: EngineRun) async {
        guard phone != nil else { return }
        phone?.pairing = nil
        if case .failure = await phoneOpen(on: run) {
            phone = nil
            phoneEnded = .reopenFailed
        }
    }

    /// On a network change: the address the listener is on has to still be
    /// this Mac's private address, behind the same router, or the session
    /// closes for good. A router that cannot be read closes it too: as
    /// `routerUnreadable` while the address stays, since it may read again soon.
    func phoneCheckNetwork() async {
        guard let session = phone else { return }
        let network = env.lanAddress?.primaryNetwork()
        let end: PhoneEnd
        switch Self.lanNetwork(network) {
        case .success(let now) where now.address == session.address && now.router == session.router:
            return
        case .failure(let error) where error.kind == .phoneRouterUnreadable && network?.address == session.address:
            end = .routerUnreadable
        default:
            end = .networkChanged
        }
        if let run = running { await phoneClose(on: run) }
        phone = nil
        phoneEnded = end
    }

    private func take(_ state: PhoneState) {
        guard var session = phone else { return }
        session.devices = state.devices
        session.labels = state.labels
        if !state.pairingPending { session.pairing = nil }
        phone = session
    }

    private static func phoneState(_ reply: HTTPReply) -> PhoneState? {
        try? JSONDecoder().decode(PhoneState.self, from: reply.body)
    }

    private func phoneAdmin<Body: Encodable>(_ run: EngineRun, _ method: String, _ component: String?, body: Body?) async -> Result<HTTPReply, HTTPFailure> {
        guard var url = URL(string: run.ready.phoneURL) else { return .failure(HTTPFailure(detail: "bad phone URL")) }
        if let component { url.appendPathComponent(component) }
        let data = body.flatMap { try? JSONEncoder().encode($0) }
        return await env.http.send(HTTPRequest(method: method, url: url, route: .direct, timeout: .seconds(3), body: data))
    }
}

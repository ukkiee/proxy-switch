import Foundation

/// The phone connection's fixed names and limits, shared by the engine that
/// serves it and the app that opens it.
public enum PhoneLink {
    public static let defaultPort = 9117
    /// Above the well-known ports, below the dynamic range macOS hands out to
    /// outgoing connections (49152 and up), so a saved PAC URL keeps working.
    public static let allowedPorts = 1024...49151
    /// How long a pairing code shown as a QR code can be used.
    public static let pairingLifetime: Duration = .seconds(600)
    /// Random bytes in a pairing token: 128 bits.
    public static let tokenBytes = 16
    /// Devices let in at once; pairing past it is refused.
    public static let deviceLimit = 8
    /// Connections from devices let in, open at once; counted apart from the
    /// Mac's own and from addresses not let in, so neither can take this share.
    public static let connectionLimit = 32
    /// Connections from addresses not let in, open at once, all together.
    public static let unpairedConnectionLimit = 8
    /// Connections from one address not let in, open at once.
    public static let unpairedConnectionsPerAddress = 2
    /// How long a connection from an address not let in may stay open,
    /// counted from its accept. Nothing it sends moves this deadline.
    public static let unpairedConnectionLifetime: Duration = .seconds(5)

    public static let pacPath = "/proxy.pac"
    public static let certificatePath = "/proxy-switch-ca.cer"
    public static let pairPrefix = "/pair/"
    /// The setup page a device lands on once paired; it can be reloaded.
    public static let setupPath = "/setup"
    /// What the engine has seen the asking device do, for the setup page.
    public static let setupStatusPath = "/setup/status"

    /// 10/8, 172.16/12 or 192.168/16, written as four decimal parts.
    public static func isPrivateIPv4(_ text: String) -> Bool {
        guard let bytes = ipv4Bytes(text) else { return false }
        switch (bytes[0], bytes[1]) {
        case (10, _): return true
        case (172, 16...31): return true
        case (192, 168): return true
        default: return false
        }
    }

    /// The four bytes of a dotted IPv4 address; nil for anything else,
    /// including leading zeros, which some parsers read as octal.
    public static func ipv4Bytes(_ text: String) -> [UInt8]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var bytes: [UInt8] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 3, part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  part == "0" || !part.hasPrefix("0"), let value = UInt8(part)
            else { return nil }
            bytes.append(value)
        }
        return bytes
    }

    /// `tokenBytes` from the system's secure generator, in lowercase hex.
    public static func randomToken() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<tokenBytes).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &generator)) }.joined()
    }

    public static func pacURL(address: String, port: Int) -> String { url(address: address, port: port, path: pacPath) }

    public static func certificateURL(address: String, port: Int) -> String { url(address: address, port: port, path: certificatePath) }

    public static func setupURL(address: String, port: Int) -> String { url(address: address, port: port, path: setupPath) }

    public static func pairURL(address: String, port: Int, token: String) -> String {
        url(address: address, port: port, path: pairPrefix + token)
    }

    private static func url(address: String, port: Int, path: String) -> String {
        var parts = URLComponents()
        parts.scheme = "http"
        parts.host = address
        parts.port = port
        parts.path = path
        return parts.string ?? ""
    }
}

/// The body of `PUT <admin>/phone`: open the phone listener, or replace its
/// devices and pairing token when it is open on the same address and port.
public struct PhoneOpenRequest: Codable, Equatable, Sendable {
    public let address: String
    public let port: Int
    public let devices: [String]
    /// A pairing token still unused, and how many seconds it has left.
    public let pairingToken: String?
    public let pairingSeconds: Int?

    public init(address: String, port: Int, devices: [String], pairingToken: String? = nil, pairingSeconds: Int? = nil) {
        self.address = address
        self.port = port
        self.devices = devices
        self.pairingToken = pairingToken
        self.pairingSeconds = pairingSeconds
    }
}

/// The body of `POST <admin>/phone/pairing`.
public struct PhonePairingRequest: Codable, Equatable, Sendable {
    public let token: String
    public let seconds: Int

    public init(token: String, seconds: Int) {
        self.token = token
        self.seconds = seconds
    }
}

/// The body of `POST <admin>/phone/revoke`.
public struct PhoneRevokeRequest: Codable, Equatable, Sendable {
    public let device: String

    public init(device: String) { self.device = device }
}

/// What the phone admin paths answer. The pairing token never comes back.
public struct PhoneState: Codable, Equatable, Sendable {
    public let open: Bool
    public let address: String?
    public let port: Int?
    public let devices: [String]
    public let pairingPending: Bool

    public init(open: Bool, address: String?, port: Int?, devices: [String], pairingPending: Bool) {
        self.open = open
        self.address = address
        self.port = port
        self.devices = devices
        self.pairingPending = pairingPending
    }
}

/// Why the phone listener did not open: the `error` of a failed answer.
public enum PhoneOpenFailure: String, Error, Codable, Equatable, Sendable, CaseIterable {
    case badRequest
    case addressNotAllowed
    case portNotAllowed
    case portInUse
    case addressUnavailable
    case listenFailed
}

extension PhoneLink {
    /// Under the engine's phone admin path.
    public static let adminPairingComponent = "pairing"
    public static let adminRevokeComponent = "revoke"
}

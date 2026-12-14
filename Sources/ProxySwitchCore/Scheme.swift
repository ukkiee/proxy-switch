import Foundation

/// The schemes a rule can see. A WebSocket upgrade arrives as ws or wss, so a
/// rule written for https also covers the page's HMR socket through `pair`.
public enum Scheme: String, Codable, Sendable, CaseIterable {
    case http, https, ws, wss

    public var defaultPort: Int {
        switch self {
        case .http, .ws: 80
        case .https, .wss: 443
        }
    }

    public var isSecure: Bool { self == .https || self == .wss }
    public var isWebSocket: Bool { self == .ws || self == .wss }

    /// The same transport on the other side of the WebSocket line: https and wss, http and ws.
    public var pair: Scheme {
        switch self {
        case .http: .ws
        case .ws: .http
        case .https: .wss
        case .wss: .https
        }
    }

    static func of(secure: Bool, webSocket: Bool) -> Scheme {
        switch (secure, webSocket) {
        case (false, false): .http
        case (true, false): .https
        case (false, true): .ws
        case (true, true): .wss
        }
    }
}

/// host[:port], the port only when it is not the scheme's default.
func authority(host: String, port: Int, scheme: Scheme) -> String {
    let shown = host.contains(":") && !host.hasPrefix("[") ? "[" + host + "]" : host
    return port == scheme.defaultPort ? shown : shown + ":\(port)"
}

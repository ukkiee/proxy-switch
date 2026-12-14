import Foundation

/// One request as the rules see it. The engine builds it from the connection
/// (scheme) and the Host header; `init?(string:)` reads a written URL the same way.
public struct RequestURL: Equatable, Sendable {
    public let scheme: Scheme
    /// In `asciiHost` form.
    public let host: String
    /// Always set: the scheme's default when the request named none.
    public let port: Int
    /// Percent-encoded as received; "/" when the request had none.
    public let path: String
    /// Without the "?". nil when there was no "?", "" when it was empty.
    public let query: String?

    /// nil when `host` has no `asciiHost` form or `port` is outside 1...65535.
    public init?(scheme: Scheme, host: String, port: Int? = nil, path: String = "/", query: String? = nil) {
        let port = port ?? scheme.defaultPort
        guard let host = asciiHost(host), (1...65535).contains(port) else { return nil }
        self.scheme = scheme
        self.host = host
        self.port = port
        self.path = path.isEmpty ? "/" : path
        self.query = query
    }

    /// Reads an absolute URL with URLComponents. The fragment is dropped, as a
    /// browser never sends it. User info, a scheme other than http, https, ws
    /// or wss, or no host gives nil.
    public init?(string: String) {
        guard let parts = URLComponents(string: string),
              let schemeText = parts.scheme, let scheme = Scheme(rawValue: schemeText.lowercased()),
              let host = parts.encodedHost,
              parts.user == nil, parts.password == nil
        else { return nil }
        self.init(scheme: scheme, host: host, port: parts.port, path: parts.percentEncodedPath, query: parts.percentEncodedQuery)
    }

    /// host[:port], the port only when it is not the scheme's default.
    public var authority: String { ProxySwitchCore.authority(host: host, port: port, scheme: scheme) }

    /// What a regex rule is matched against: scheme://host[:port]path[?query],
    /// the port only when it is not the scheme's default.
    public var matchText: String {
        var text = scheme.rawValue + "://" + authority + path
        if let query { text += "?" + query }
        return text
    }
}

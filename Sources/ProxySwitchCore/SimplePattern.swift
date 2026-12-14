import Foundation

public enum PatternError: Error, Equatable, Sendable {
    case empty
    case surroundingWhitespace
    case notAURL
    case unsupportedScheme(String)
    case hostInvalid(String)
    case portOutOfRange
    case userInfoNotAllowed
    case queryNotAllowed
    case fragmentNotAllowed
    case wildcardInPath
    /// "*." over a single label, such as "*.com" or "*.localhost": a whole
    /// top-level domain, every site under it opened with this Mac's CA.
    case wildcardTooBroad(String)
    /// An internationalized name IDNA cannot write in its xn-- form, such as
    /// one with a label over 63 characters.
    case hostHasNoASCIIForm(String)
}

/// The one host form every comparison uses: the PAC list, CONNECT, an
/// absolute URL and an origin. Lowercase ASCII, an internationalized name in
/// its xn-- (IDNA) form, percent-encoding undone first. An IPv6 literal comes
/// back lowercased without brackets. nil when there is no such form.
///
/// URLComponents' `host` and `percentEncodedHost` turn an xn-- name into
/// Unicode or percent-encoded UTF-8; only `encodedHost` keeps the ASCII.
public func asciiHost(_ text: String) -> String? {
    let decoded = text.removingPercentEncoding ?? text
    if decoded.unicodeScalars.allSatisfy(\.isASCII) {
        return decoded.isEmpty ? nil : decoded.lowercased()
    }
    if decoded.contains(":") {
        let bare = decoded.hasPrefix("[") && decoded.hasSuffix("]") ? String(decoded.dropFirst().dropLast()) : decoded
        return bare.isEmpty ? nil : bare.lowercased()
    }
    var parts = URLComponents()
    parts.host = decoded
    guard let encoded = parts.encodedHost, !encoded.isEmpty, !encoded.contains("%"),
          encoded.unicodeScalars.allSatisfy(\.isASCII)
    else { return nil }
    return encoded.lowercased()
}

/// An exact host, or "*.base" for one or more labels in front of base (never
/// base itself), where base has two labels or more. Compared without case.
public struct HostPattern: Hashable, Sendable {
    /// Lowercased, without the "*." of a wildcard.
    public let base: String
    public let isWildcard: Bool

    public init(parsing text: String) throws(PatternError) {
        let wildcard = text.hasPrefix("*.")
        let written = wildcard ? String(text.dropFirst(2)) : text
        guard !written.isEmpty, !written.contains(":") else { throw .hostInvalid(text) }
        guard let base = asciiHost(written) else { throw .hostHasNoASCIIForm(text) }
        guard Self.isHostName(base) else { throw .hostInvalid(text) }
        if wildcard, !base.contains(".") { throw .wildcardTooBroad(text) }
        self.base = base
        self.isWildcard = wildcard
    }

    public var text: String { isWildcard ? "*." + base : base }

    public func matches(_ host: String) -> Bool {
        let host = host.lowercased()
        guard isWildcard else { return host == base }
        let suffix = "." + base
        return host.utf8.count > suffix.utf8.count && host.utf8.reversed().starts(with: suffix.utf8.reversed())
    }

    /// Dot-separated labels of lowercase letters, digits, "-" and "_".
    /// Underscores are not valid DNS names but show up in dev hosts. Bracketed
    /// IP literals are out: a site certificate is made per host name.
    static func isHostName(_ text: String) -> Bool {
        guard !text.isEmpty, text.utf8.count <= 253 else { return false }
        return text.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            !label.isEmpty && label.utf8.count <= 63 && label.unicodeScalars.allSatisfy { allowedHostScalars.contains($0) }
        }
    }
}

private let allowedHostScalars = Set("abcdefghijklmnopqrstuvwxyz0123456789-_".unicodeScalars)

/// `[scheme://]host[:port][/path]`, the rule form people type.
///
/// No scheme covers http, https, ws and wss; a written scheme covers itself and
/// its WebSocket pair. No port means each scheme's default port. The path is a
/// prefix that keeps to segment boundaries, and no path is the whole host.
public struct SimplePattern: Hashable, Sendable {
    public let schemes: Set<Scheme>
    public let host: HostPattern
    public let port: Int?
    /// Percent-encoded, never ending in "/". nil: the whole host.
    public let path: String?
    /// Whether the written scheme was a secure one; nil when none was written.
    let securePair: Bool?

    public init(parsing text: String) throws(PatternError) {
        guard !text.isEmpty else { throw .empty }
        guard text.trimmingCharacters(in: .whitespacesAndNewlines) == text else { throw .surroundingWhitespace }
        // Without "://" the text is read as a host first: URLComponents would
        // otherwise take "localhost:3000/app" for a URL with scheme "localhost".
        let hasScheme = text.contains("://")
        guard let parts = URLComponents(string: hasScheme ? text : "http://" + text) else {
            // Foundation refuses the whole URL when IDNA has no form for its
            // host; non-ASCII text that does not parse fails for that reason.
            throw text.unicodeScalars.allSatisfy(\.isASCII) ? .notAURL : .hostHasNoASCIIForm(text)
        }
        if hasScheme {
            guard let written = parts.scheme else { throw .notAURL }
            guard let scheme = Scheme(rawValue: written.lowercased()) else { throw .unsupportedScheme(written) }
            securePair = scheme.isSecure
            schemes = [scheme, scheme.pair]
        } else {
            securePair = nil
            schemes = Set(Scheme.allCases)
        }
        guard parts.user == nil, parts.password == nil else { throw .userInfoNotAllowed }
        guard parts.percentEncodedQuery == nil else { throw .queryNotAllowed }
        guard parts.percentEncodedFragment == nil else { throw .fragmentNotAllowed }
        // `host` is the name as written (Unicode for an xn-- name), which an
        // error then quotes; an xn-- label that is not valid punycode has
        // only `encodedHost`.
        guard let hostText = parts.host ?? parts.encodedHost, !hostText.isEmpty else { throw .hostInvalid("") }
        host = try HostPattern(parsing: hostText)
        if let port = parts.port, !(1...65535).contains(port) { throw .portOutOfRange }
        port = parts.port
        var path = parts.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        guard !path.contains("*") else { throw .wildcardInPath }
        self.path = path.isEmpty ? nil : path
    }

    public func matches(_ url: RequestURL) -> Bool {
        guard schemes.contains(url.scheme), host.matches(url.host) else { return false }
        guard url.port == (port ?? url.scheme.defaultPort) else { return false }
        guard let path else { return true }
        return pathIsUnder(url.path, prefix: path)
    }

    /// The pattern written back in one form, so two spellings of the same
    /// pattern (case, a trailing slash, ws for http) compare equal.
    public var text: String {
        var out = ""
        if let securePair { out = securePair ? "https://" : "http://" }
        out += host.text
        if let port { out += ":\(port)" }
        if let path { out += path }
        return out
    }
}

/// `path` is `prefix` itself or below it at a segment boundary: "/app" covers
/// "/app" and "/app/x", never "/app-other". Byte for byte, as percent-encoded.
func pathIsUnder(_ path: String, prefix: String) -> Bool {
    path.utf8.elementsEqual(prefix.utf8) || path.utf8.starts(with: (prefix + "/").utf8)
}

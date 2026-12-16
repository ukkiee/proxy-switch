import Foundation

/// How a forward target's own addresses in the response head are put back
/// into the site the browser is on. Only two kinds of change are made, both
/// toward the request's own host and never wider: a Location that names the
/// target goes back to the request's origin, and a Set-Cookie the browser
/// would throw away is fixed the narrow way (RFC 6265bis 5.7). Bodies, query
/// values and every other header stay as the target sent them.
public struct AddressFix: Equatable, Sendable {
    /// The rule that forwarded the request. A rewritten Location must come
    /// back to it, so a redirect never moves to another rule or the real server.
    public let ruleID: String
    /// Origins the target may write for itself, in `webOrigin` form.
    public let fromOrigins: Set<String>
    /// The request's own origin: the only origin a Location is rewritten to.
    public let toOrigin: String
    /// The path prefix taken off this request, put back in front of a path the target wrote.
    public let restoredPrefix: String?
    /// The request host in `asciiHost` form, what a cookie's Domain must match.
    public let cookieHost: String
    /// The browser reached the site over https or wss: Secure may be added.
    public let secureCookies: Bool
    /// The method the request was matched by. A redirect is followed with
    /// GET or with this one (RFC 9110 15.4), and a rewritten Location must
    /// come back to the rule either way.
    public let method: String

    init(ruleID: String, url: RequestURL, method: String, destination: Destination, restoredPrefix: String?) {
        let web: Scheme = url.scheme.isSecure ? .https : .http
        var from: Set<String> = [destination.origin]
        // The engine reaches a localhost target on either loopback address
        // (`Endpoint.local`), so the target may name itself by either.
        if destination.host == "localhost" {
            let scheme: Scheme = destination.scheme.isSecure ? .https : .http
            for ip in ["127.0.0.1", "::1"] {
                from.insert(scheme.rawValue + "://" + authority(host: ip, port: destination.port, scheme: scheme))
            }
        }
        // A target that keeps the browser's Host and builds http URLs from it
        // would move an https page to http.
        if url.scheme.isSecure, let plain = webOrigin(of: "http://" + url.authority) { from.insert(plain) }
        self.ruleID = ruleID
        self.fromOrigins = from
        self.toOrigin = web.rawValue + "://" + authority(host: url.host, port: url.port, scheme: web)
        self.restoredPrefix = restoredPrefix
        self.cookieHost = url.host
        self.secureCookies = url.scheme.isSecure
        self.method = method
    }
}

extension RuleBook {
    /// The response head the browser gets from a forward target: addresses
    /// first (`AddressFix`), then `ResponsePlan.apply`. Header lines are
    /// changed one by one and never joined, so each Set-Cookie stays its own line.
    public func responseHead(_ response: [HTTPHeaderField], plan: ResponsePlan, requestHeaders: [HTTPHeaderField]) -> [HTTPHeaderField] {
        guard let fix = plan.addresses else { return plan.apply(to: response, requestHeaders: requestHeaders) }
        let fixed = response.map { field -> HTTPHeaderField in
            let value: String?
            switch field.name.lowercased() {
            case "location": value = fixedLocation(field.value, fix)
            case "set-cookie": value = fixedCookie(field.value, fix)
            default: value = nil
            }
            return value.map { HTTPHeaderField(name: field.name, value: $0) } ?? field
        }
        return plan.apply(to: fixed, requestHeaders: requestHeaders)
    }

    /// The Location the browser should get, or nil to leave it as sent. An
    /// absolute URL is rewritten only when it names one of `fromOrigins`; a
    /// path starting with "/" only when a prefix was taken off the request.
    /// Relative paths without "/" resolve against the browser's own URL and
    /// need nothing. Either way the result must route back to the same rule:
    /// on a rule for part of a site, a path outside it would reach the real
    /// server.
    func fixedLocation(_ value: String, _ fix: AddressFix) -> String? {
        let text = value.trimmingCharacters(in: .whitespaces)
        guard let parts = URLComponents(string: text) else { return nil }
        var path: String
        let relative: Bool
        if parts.scheme != nil {
            guard parts.user == nil, parts.password == nil, let origin = webOrigin(of: text), fix.fromOrigins.contains(origin) else { return nil }
            path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
            relative = false
        } else {
            guard fix.restoredPrefix != nil, parts.percentEncodedHost == nil, text.hasPrefix("/"), !text.hasPrefix("//") else { return nil }
            path = parts.percentEncodedPath
            relative = true
        }
        if let prefix = fix.restoredPrefix { path = prefix + path }
        var tail = path
        if let query = parts.percentEncodedQuery { tail += "?" + query }
        guard let back = RequestURL(string: fix.toOrigin + tail) else { return nil }
        for method in Set([RuleMethod.GET.rawValue, fix.method]) {
            guard case .forward(let forwarding) = decide(back, method: method, headers: []), forwarding.rule.id == fix.ruleID else { return nil }
        }
        if let fragment = parts.percentEncodedFragment { tail += "#" + fragment }
        return relative ? tail : fix.toOrigin + tail
    }
}

/// One Set-Cookie line as the browser should get it, or nil to leave it byte
/// for byte as sent. Read with RFC 6265bis 5.6: the name-value pair runs to
/// the first ";", attributes are split on ";" and at their first "=", names
/// compare without case, and the last of a repeated attribute counts. Only
/// what makes the browser drop the cookie is fixed:
/// - a Domain the request host does not domain-match (5.1.3) is taken out,
///   leaving a host-only cookie; it is never widened to a parent domain
/// - a "__Host-" cookie loses its Domain, which that prefix forbids
/// - over https, Secure is added where SameSite=None, a "__Secure-" or
///   "__Host-" name, or Partitioned needs it. Never over http, where the
///   browser would drop a Secure cookie instead.
func fixedCookie(_ line: String, _ fix: AddressFix) -> String? {
    let segments = line.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
    guard let pair = segments.first else { return nil }
    let name = (pair.firstIndex(of: "=").map { String(pair[..<$0]) } ?? "").trimmingCharacters(in: cookieWhitespace).lowercased()
    var attributes: [(index: Int, name: String, value: String)] = []
    for (index, segment) in segments.enumerated().dropFirst() {
        let equals = segment.firstIndex(of: "=")
        let attributeName = String(segment[..<(equals ?? segment.endIndex)]).trimmingCharacters(in: cookieWhitespace).lowercased()
        let value = equals.map { String(segment[segment.index(after: $0)...]) }?.trimmingCharacters(in: cookieWhitespace) ?? ""
        // 5.6: an attribute value over this many octets is ignored.
        guard value.utf8.count <= 1024 else { continue }
        attributes.append((index, attributeName, value))
    }
    let hostPrefixed = name.hasPrefix("__host-")
    var dropped = Set<Int>()
    // 5.6.3: an empty Domain is ignored, so the last non-empty one decides.
    if let domain = attributes.last(where: { $0.name == "domain" && !$0.value.isEmpty }) {
        let wanted = (domain.value.hasPrefix(".") ? String(domain.value.dropFirst()) : domain.value).lowercased()
        if hostPrefixed || !domainMatches(fix.cookieHost, wanted) {
            dropped = Set(attributes.filter { $0.name == "domain" }.map(\.index))
        }
    }
    let needsSecure = name.hasPrefix("__secure-") || hostPrefixed
        || attributes.last(where: { $0.name == "samesite" })?.value.lowercased() == "none"
        || attributes.contains { $0.name == "partitioned" }
    let addsSecure = fix.secureCookies && needsSecure && !attributes.contains { $0.name == "secure" }
    guard !dropped.isEmpty || addsSecure else { return nil }
    var out = segments.enumerated().filter { !dropped.contains($0.offset) }.map(\.element).joined(separator: ";")
    if addsSecure { out += "; Secure" }
    return out
}

/// RFC 6265bis 5.1.3. `host` is in `asciiHost` form; an IP address matches only itself.
func domainMatches(_ host: String, _ domain: String) -> Bool {
    if host == domain { return true }
    guard HostPattern.isHostName(host), !isIPv4(host), host.hasSuffix("." + domain) else { return false }
    return true
}

private func isIPv4(_ text: String) -> Bool {
    let labels = text.split(separator: ".", omittingEmptySubsequences: false)
    return labels.count == 4 && labels.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
}

/// WSP in RFC 6265bis: space and horizontal tab.
private let cookieWhitespace = CharacterSet(charactersIn: " \t")

import Foundation

/// Which page origins a CORS rule answers: those on the hosts the engine
/// routes (`RuleBook.routedHostPatterns`, the PAC list) and loopback on any
/// port. Never any origin at all: a reflected origin with credentials would
/// let every site the person visits read the target's answers with their
/// cookies.
public struct CORSPolicy: Equatable, Sendable {
    let hosts: [HostPattern]

    static let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "::1"]

    /// The Origin header as sent, when it names an allowed http or https
    /// origin; that exact text is what goes back. nil for "null", a missing
    /// or unreadable origin, and any other host.
    public func allowedOrigin(in requestHeaders: [HTTPHeaderField]) -> String? {
        let values = requestHeaders.filter { $0.name.lowercased() == "origin" }
        guard values.count == 1 else { return nil }
        let text = values[0].value.trimmingCharacters(in: .whitespaces)
        guard webOrigin(of: text) != nil, let parts = URLComponents(string: text),
              parts.percentEncodedPath.isEmpty, parts.query == nil, parts.fragment == nil,
              parts.user == nil, parts.password == nil,
              let encoded = parts.encodedHost, var host = asciiHost(encoded)
        else { return nil }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        guard Self.loopbackHosts.contains(host) || hosts.contains(where: { $0.matches(host) }) else { return nil }
        return text
    }
}

/// What happens to the response a rule's target, or on a passthrough rule
/// the real server, gives. The body is never read: it passes as it comes, so
/// nothing is buffered and streams (SSE) flow, or the rule's own body takes
/// its place (`body`).
public struct ResponsePlan: Equatable, Sendable {
    public let cors: CORSPolicy?
    public let cacheOff: Bool
    /// Set on the response, replacing any header of the same name.
    public let set: [HTTPHeaderField]
    /// Header names taken out, as the rule wrote them; compared without case.
    public let drop: [String]
    public let cookies: ResponseCookieEdit
    /// The rule's body in place of the target's (`Rule.replaceResponseBody`).
    public let body: String?
    /// nil when the rule keeps the target's addresses (`Rule.keepResponseAddresses`).
    /// Applied by `RuleBook.responseHead`, which can tell where a rewritten Location goes.
    public let addresses: AddressFix?
    /// Mark a response this plan changed no-store: true for a passthrough
    /// rule, so a real server's answer as the rule changed it is gone from
    /// the cache once the rule is off.
    public let noStoreWhenChanged: Bool

    init(cors: CORSPolicy? = nil, cacheOff: Bool = false, set: [HTTPHeaderField] = [], drop: [String] = [],
         cookies: ResponseCookieEdit = ResponseCookieEdit(), body: String? = nil, addresses: AddressFix? = nil,
         noStoreWhenChanged: Bool = false) {
        self.cors = cors
        self.cacheOff = cacheOff
        self.set = set
        self.drop = drop
        self.cookies = cookies
        self.body = body
        self.addresses = addresses
        self.noStoreWhenChanged = noStoreWhenChanged
    }

    /// Short, so a browser stops reusing a preflight answer within a minute
    /// of the rule going off.
    public static let preflightMaxAge = 60

    public var changesNothing: Bool {
        cors == nil && !cacheOff && set.isEmpty && drop.isEmpty && cookies.isEmpty && body == nil && addresses == nil
    }

    /// The headers of the engine's own 204 to a CORS preflight (Fetch:
    /// OPTIONS with Origin and Access-Control-Request-Method) from an allowed
    /// origin. nil when this is not one, and the target answers it.
    public func preflightAnswer(method: String, requestHeaders: [HTTPHeaderField]) -> [HTTPHeaderField]? {
        guard method == "OPTIONS", let cors, let origin = cors.allowedOrigin(in: requestHeaders),
              let wanted = Self.single("access-control-request-method", in: requestHeaders),
              RuleBook.isToken(wanted)
        else { return nil }
        var out = [
            HTTPHeaderField(name: "Access-Control-Allow-Origin", value: origin),
            HTTPHeaderField(name: "Access-Control-Allow-Credentials", value: "true"),
            // With credentials "*" is read as a method name, not a wildcard (Fetch), so the one asked for goes back.
            HTTPHeaderField(name: "Access-Control-Allow-Methods", value: wanted),
        ]
        let asked = requestHeaders.filter { $0.name.lowercased() == "access-control-request-headers" }.map(\.value).joined(separator: ",")
        let names = asked.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !names.isEmpty, names.allSatisfy(RuleBook.isToken) {
            out.append(HTTPHeaderField(name: "Access-Control-Allow-Headers", value: names.joined(separator: ", ")))
        }
        out.append(HTTPHeaderField(name: "Access-Control-Max-Age", value: String(Self.preflightMaxAge)))
        out.append(HTTPHeaderField(name: "Vary", value: "Origin"))
        return out
    }

    /// The head of the engine's own answer for `Forwarding.forcedStatus`:
    /// Content-Length is the body's UTF-8 length, 0 with no body, and absent
    /// on a 204, which has no framing at all (RFC 9110 8.6). A body gets
    /// `RuleBook.defaultContentType`, which a rule's own Content-Type
    /// replaces. no-store, so the made-up answer is gone from the cache once
    /// the rule is off. Then the rule's response options, as on a target's
    /// answer, so a CORS rule's page can read the answer. A rule's own
    /// Cache-Control replaces the no-store. The rule's Set-Cookie lines go on
    /// it as on a target's answer. The names the rule takes out come off what
    /// a target would have sent, and here no target sent anything: the
    /// engine's own lines stay.
    public func forcedAnswer(status: Int, body: String? = nil, requestHeaders: [HTTPHeaderField]) -> [HTTPHeaderField] {
        var head = [HTTPHeaderField(name: "Cache-Control", value: "no-store")]
        if let body { head.insert(HTTPHeaderField(name: "Content-Type", value: RuleBook.defaultContentType(forBody: body)), at: 0) }
        if status != 204 { head.insert(HTTPHeaderField(name: "Content-Length", value: String(body?.utf8.count ?? 0)), at: 0) }
        return applyOptions(to: cookies.apply(to: head), requestHeaders: requestHeaders)
    }

    /// What becomes of the body of a response with `status`. A status that
    /// carries no body (`RuleBook.statusCarriesNoBody`) keeps what it has.
    public func bodyOutcome(status: Int) -> ResponseBodyOutcome {
        guard let body else { return .target }
        return RuleBook.statusCarriesNoBody(status) ? .notReplaced(status: status) : .replaced(body)
    }

    /// The head after the address fixes (`fixed`; `original` is the head as
    /// sent), in this order: the names the rule takes out, off the target's
    /// own head only; the rule's Set-Cookie lines; the replaced body's
    /// headers and no-store; then the headers the rule sets and its options
    /// (`applyOptions`). Taking a name out never takes out what the engine
    /// writes, and a header the rule sets wins over the body's Content-Type
    /// or the no-store (design 4: the rule's value wins). no-store goes on a
    /// replaced body, and on a passthrough rule's response whose head the rule
    /// changed, every list counted; a rule that leaves a response as it was
    /// leaves it cacheable.
    func finish(_ fixed: [HTTPHeaderField], original: [HTTPHeaderField], status: Int, requestHeaders: [HTTPHeaderField]) -> ResponseHead {
        let outcome = bodyOutcome(status: status)
        var fields = cookies.apply(to: dropping(fixed))
        var noStore = false
        if case .replaced(let text) = outcome {
            fields.removeAll { RuleBook.replacedResponseBodyHeaders.contains($0.name.lowercased()) || $0.name.lowercased() == "content-type" }
            fields.append(HTTPHeaderField(name: "Content-Type", value: RuleBook.defaultContentType(forBody: text)))
            fields.append(HTTPHeaderField(name: "Content-Length", value: String(text.utf8.count)))
            noStore = true
        } else if noStoreWhenChanged {
            noStore = !sameFields(applyOptions(to: fields, requestHeaders: requestHeaders), original)
        }
        if noStore {
            fields.removeAll { $0.name.lowercased() == "cache-control" }
            fields.append(HTTPHeaderField(name: "Cache-Control", value: "no-store"))
        }
        return ResponseHead(headers: applyOptions(to: fields, requestHeaders: requestHeaders), body: outcome)
    }

    /// The rule's header lists and options on a head: its headers taken out,
    /// then `applyOptions`. `requestHeaders` are the browser's own, before
    /// any Origin rewrite: CORS judges the page that asked, not what the
    /// target was told.
    public func apply(to response: [HTTPHeaderField], requestHeaders: [HTTPHeaderField]) -> [HTTPHeaderField] {
        applyOptions(to: dropping(response), requestHeaders: requestHeaders)
    }

    /// `response` without the names the rule takes out.
    func dropping(_ response: [HTTPHeaderField]) -> [HTTPHeaderField] {
        let dropped = Set(drop.map { $0.lowercased() })
        return response.filter { !dropped.contains($0.name.lowercased()) }
    }

    /// The headers the rule sets, cache off, CORS: what `finish` and
    /// `forcedAnswer` put on after the engine's own lines.
    func applyOptions(to response: [HTTPHeaderField], requestHeaders: [HTTPHeaderField]) -> [HTTPHeaderField] {
        let replaced = Set(set.map { $0.name.lowercased() })
        var out = response.filter { !replaced.contains($0.name.lowercased()) } + set
        if cacheOff {
            out.removeAll { RuleBook.cacheOffResponseHeaders.contains($0.name.lowercased()) }
            out.append(HTTPHeaderField(name: "Cache-Control", value: "no-store"))
        }
        // No Origin (an address-bar load, say): not a CORS request, nothing to add.
        guard let cors, let origin = cors.allowedOrigin(in: requestHeaders) else { return out }
        // The target's own CORS answer goes: two Allow-Origin values fail the check.
        out.removeAll { $0.name.lowercased().hasPrefix(RuleBook.corsHeaderPrefix) }
        var exposed: [String] = []
        var seen = Set<String>()
        for field in out {
            let lower = field.name.lowercased()
            // Fetch never exposes Set-Cookie to a script, listed or not.
            guard lower != "set-cookie", lower != "set-cookie2", seen.insert(lower).inserted else { continue }
            exposed.append(field.name)
        }
        out.append(HTTPHeaderField(name: "Access-Control-Allow-Origin", value: origin))
        out.append(HTTPHeaderField(name: "Access-Control-Allow-Credentials", value: "true"))
        // "*" does not work with credentials, so the names are listed.
        if !exposed.isEmpty { out.append(HTTPHeaderField(name: "Access-Control-Expose-Headers", value: exposed.joined(separator: ", "))) }
        // The echoed origin differs per page, so a cache must key on it. A Vary
        // already there stays as the target wrote it; this one adds to it.
        let varied = out.filter { $0.name.lowercased() == "vary" }
            .flatMap { $0.value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() } }
        if !varied.contains("*"), !varied.contains("origin") { out.append(HTTPHeaderField(name: "Vary", value: "Origin")) }
        return out
    }

    private static func single(_ name: String, in headers: [HTTPHeaderField]) -> String? {
        let values = headers.filter { $0.name.lowercased() == name }
        guard values.count == 1 else { return nil }
        let value = values[0].value.trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }
}

/// The same lines in any order, names without case and values by their bytes:
/// a rule that sets a header to the value it had has not changed the response.
private func sameFields(_ one: [HTTPHeaderField], _ other: [HTTPHeaderField]) -> Bool {
    func key(_ fields: [HTTPHeaderField]) -> [[UInt8]] {
        fields.map { ($0.name.lowercased() + ":" + $0.value).bytes }.sorted { $0.lexicographicallyPrecedes($1) }
    }
    return key(one) == key(other)
}

/// The response head the browser gets (`RuleBook.responseHead`).
public struct ResponseHead: Equatable, Sendable {
    public let headers: [HTTPHeaderField]
    public let body: ResponseBodyOutcome
}

/// What becomes of a response's body.
public enum ResponseBodyOutcome: Equatable, Sendable {
    /// The target's body, as it comes.
    case target
    /// This text in place of the target's body, whose bytes are thrown away;
    /// the head already carries its length. A response to HEAD sends the head alone.
    case replaced(String)
    /// The rule replaces bodies, but a response with this status carries none
    /// (`RuleBook.statusCarriesNoBody`). The rest of the rule's changes were made.
    case notReplaced(status: Int)
}

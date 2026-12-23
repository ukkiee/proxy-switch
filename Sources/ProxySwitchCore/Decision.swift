import Foundation

public struct HTTPHeaderField: Equatable, Sendable {
    public var name: String
    public var value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

public struct RuleRef: Equatable, Sendable {
    public let index: Int
    public let id: String
    public let name: String?
}

/// What happens to one request.
public enum Decision: Equatable, Sendable {
    /// No enabled rule matched: the request goes to the real server unchanged.
    case noMatch
    /// A passthrough rule matched first: the real server, on purpose, so the
    /// log can name the rule. The destination is the request's own address,
    /// Host, Origin and Referer stay as sent, and the plans carry only the
    /// rule's own changes to the request and the response. With a forced
    /// status the server is never asked.
    case passthrough(Forwarding)
    case forward(Forwarding)
    /// This rule could not tell whether the request is its own. Rules below it
    /// are not tried: the first match is unknown, so the request goes nowhere.
    case undecidable(RuleRef, Undecidable)
    /// This rule takes the URL and the method but only some GraphQL names, and
    /// the request's was not read yet (`GraphQLRequestName.unread`). Not an
    /// answer: read it, then ask the same `RuleBook` again.
    case needsGraphQLName(RuleRef)
}

public enum Undecidable: Equatable, Sendable {
    /// Longer than `RuleBook.regexInputLimit`, so not run at all.
    case tooLong
    /// Ran past `RuleBook.regexTimeBudget` and was stopped.
    case timedOut
    /// The rule takes only some GraphQL names and the body cannot be read for
    /// one. Sent on, it might be the very mutation the rule is there to stop.
    case graphQL(GraphQLUnreadable)
}

public struct Forwarding: Equatable, Sendable {
    public let rule: RuleRef
    public let destination: Destination
    public let headers: HeaderPlan
    public let response: ResponsePlan
    /// Milliseconds to wait before asking the target or giving the forced
    /// answer; nil for none (`Rule.delayMilliseconds`).
    public let delayMilliseconds: Int?
    /// The status the engine answers with itself, with no body, never asking
    /// the target (`Rule.forcedStatus`).
    public let forcedStatus: Int?
    /// The forced answer's body, if it has one (`Rule.forcedBody`).
    public let forcedBody: String?
}

extension Forwarding {
    /// Who answers a request this rule took.
    public enum Answer: Equatable, Sendable {
        /// The engine's own 204 to a CORS preflight, with these headers
        /// (`ResponsePlan.preflightAnswer`). No delay, no forced answer.
        case preflight([HTTPHeaderField])
        /// The rule's forced status and body (`forcedStatus`, `forcedBody`).
        case forced(status: Int, body: String?)
        case target
    }

    /// In the order the engine asks: its own answer to a CORS preflight from
    /// an origin the rule's CORS allows, then the forced answer, then the
    /// target. A preflight from any other origin, or with a rule that has no
    /// CORS, goes on like any other request.
    public func answer(method: String, requestHeaders: [HTTPHeaderField]) -> Answer {
        if let headers = response.preflightAnswer(method: method, requestHeaders: requestHeaders) { return .preflight(headers) }
        if let forcedStatus { return .forced(status: forcedStatus, body: forcedBody) }
        return .target
    }
}

public struct Destination: Equatable, Sendable {
    /// http or https, or ws or wss for a WebSocket request.
    public let scheme: Scheme
    public let host: String
    public let port: Int
    /// Percent-encoded, after any prefix was taken off.
    public let path: String
    public let query: String?

    public var authority: String { ProxySwitchCore.authority(host: host, port: port, scheme: scheme) }

    /// The http or https origin, what Origin is rewritten to. A WebSocket's
    /// Origin is its page's, so ws maps to http and wss to https.
    public var origin: String {
        let web: Scheme = scheme.isSecure ? .https : .http
        return web.rawValue + "://" + ProxySwitchCore.authority(host: host, port: port, scheme: web)
    }

    public var url: String {
        var text = scheme.rawValue + "://" + authority + path
        if let query { text += "?" + query }
        return text
    }
}

public struct HeaderPlan: Equatable, Sendable {
    public enum HostHeader: Equatable, Sendable {
        case keepOriginal
        case set(String)
    }

    public let host: HostHeader
    /// The origin Origin and Referer are rewritten to; nil leaves both alone.
    public let originRewrite: String?
    /// The request's own origin (a WebSocket's as http or https). Only an
    /// Origin or Referer from it is rewritten: one from another site stays, so
    /// the target's origin check still turns a cross-site request down.
    public let requestOrigin: String?
    /// Set on the request, replacing any header of the same name.
    public let set: [HTTPHeaderField]
    /// Header names taken out, as the rule wrote them; compared without case.
    public let drop: [String]
    public let cookies: RequestCookieEdit
    /// Leave out every X-Forwarded-* the request carried. True for a forward
    /// target; a passthrough goes to the real server as sent.
    public let dropsForwardingHeaders: Bool
    /// Leave out `RuleBook.cacheOffRequestHeaders`: the rule has cache off.
    public let dropsConditionalHeaders: Bool
    /// Leave out `RuleBook.replacedResponseBodyRequestHeaders`: the rule
    /// replaces the response body, which only a whole 200-like answer has.
    public let dropsHeadersForReplacedBody: Bool
    /// The body sent in place of the browser's; nil sends the browser's own.
    /// Only on a request whose method is in `RuleBook.requestBodyMethods`.
    public let body: RequestBodyPlan?

    init(host: HostHeader, originRewrite: String?, requestOrigin: String? = nil, set: [HTTPHeaderField], drop: [String] = [],
         cookies: RequestCookieEdit = RequestCookieEdit(), dropsForwardingHeaders: Bool = false, dropsConditionalHeaders: Bool = false,
         dropsHeadersForReplacedBody: Bool = false, body: RequestBodyPlan? = nil) {
        self.host = host
        self.originRewrite = originRewrite
        self.requestOrigin = requestOrigin
        self.set = set
        self.drop = drop
        self.cookies = cookies
        self.dropsForwardingHeaders = dropsForwardingHeaders
        self.dropsConditionalHeaders = dropsConditionalHeaders
        self.dropsHeadersForReplacedBody = dropsHeadersForReplacedBody
        self.body = body
    }

    /// The forwarded request's headers. Origin and Referer are rewritten only
    /// when the request carries them and they come from `requestOrigin`; an
    /// opaque "null" Origin stays. No
    /// X-Forwarded-* reaches a forward target, made here or carried in: Next.js
    /// turns a Server Action down when X-Forwarded-Host and Origin disagree.
    /// The rule's cookies go into the Cookie line where the request had one
    /// (`RequestCookieEdit.edited`). With a replaced body the body's own
    /// headers are written anew, Content-Length included, so the client's
    /// framing must not be added after this; Expect goes too, since the body
    /// is sent at once and the engine answers the client's 100-continue itself.
    public func apply(to original: [HTTPHeaderField]) -> [HTTPHeaderField] {
        let replaced = Set(set.map { $0.name.lowercased() })
        let dropped = Set(drop.map { $0.lowercased() })
        var cookieLines: [String]?
        if !cookies.isEmpty {
            let sent = original.filter { $0.name.lowercased() == "cookie" }.map(\.value)
            let edited = cookies.edited(sent)
            if edited != sent { cookieLines = edited }
        }
        var out: [HTTPHeaderField] = []
        var sawHost = false
        var cookiesPlaced = false
        for field in original {
            let lower = field.name.lowercased()
            if replaced.contains(lower) || dropped.contains(lower) { continue }
            if dropsForwardingHeaders, RuleBook.isForwardingHeader(lower) { continue }
            if dropsConditionalHeaders, RuleBook.cacheOffRequestHeaders.contains(lower) { continue }
            if dropsHeadersForReplacedBody, RuleBook.replacedResponseBodyRequestHeaders.contains(lower) { continue }
            if body != nil, RuleBook.replacedRequestBodyHeaders.contains(lower) { continue }
            switch lower {
            case "cookie" where cookieLines != nil:
                if !cookiesPlaced {
                    cookiesPlaced = true
                    out += (cookieLines ?? []).map { HTTPHeaderField(name: field.name, value: $0) }
                }
            case "host":
                sawHost = true
                if case .set(let value) = host { out.append(HTTPHeaderField(name: field.name, value: value)) } else { out.append(field) }
            case "origin":
                if let originRewrite, isFromRequestOrigin(field.value) {
                    out.append(HTTPHeaderField(name: field.name, value: originRewrite))
                } else {
                    out.append(field)
                }
            case "referer":
                if let originRewrite, isFromRequestOrigin(field.value), let rewritten = Self.referer(field.value, origin: originRewrite) {
                    out.append(HTTPHeaderField(name: field.name, value: rewritten))
                } else {
                    out.append(field)
                }
            default:
                out.append(field)
            }
        }
        if !sawHost, case .set(let value) = host { out.insert(HTTPHeaderField(name: "Host", value: value), at: 0) }
        if let cookieLines, !cookiesPlaced { out += cookieLines.map { HTTPHeaderField(name: "Cookie", value: $0) } }
        out += set
        if let body {
            if !replaced.contains("content-type") { out.append(HTTPHeaderField(name: "Content-Type", value: body.contentType)) }
            out.append(HTTPHeaderField(name: "Content-Length", value: String(body.text.utf8.count)))
        }
        return out
    }

    private func isFromRequestOrigin(_ value: String) -> Bool {
        guard let requestOrigin, let origin = webOrigin(of: value) else { return false }
        return origin == requestOrigin
    }

    /// The Referer with only its origin swapped; path and query stay. nil
    /// when it does not read as an absolute URL, which then stays as sent.
    static func referer(_ value: String, origin: String) -> String? {
        guard let parts = URLComponents(string: value), parts.scheme != nil, parts.percentEncodedHost != nil else { return nil }
        var text = origin + parts.percentEncodedPath
        if let query = parts.percentEncodedQuery { text += "?" + query }
        return text
    }
}

/// A request body a rule sends in place of the browser's.
public struct RequestBodyPlan: Equatable, Sendable {
    /// UTF-8 text; Content-Length is its UTF-8 length.
    public let text: String
    /// The rule's own Content-Type request header, or `RuleBook.defaultContentType`.
    public let contentType: String
}

extension RuleBook {
    /// The method a request is matched against rules by: a CORS preflight
    /// (OPTIONS with one Access-Control-Request-Method, Fetch) by the method
    /// it asks about, so the preflight reaches the rule the request after it
    /// will, and every other request by its own. Methods compare as sent:
    /// HTTP methods are case-sensitive (RFC 9110 9.1).
    public static func matchingMethod(_ method: String, headers: [HTTPHeaderField]) -> String {
        preflightMethod(method, headers: headers) ?? method
    }

    /// The method a CORS preflight asks about, which may be OPTIONS itself;
    /// nil when the request is no preflight.
    static func preflightMethod(_ method: String, headers: [HTTPHeaderField]) -> String? {
        guard method == RuleMethod.OPTIONS.rawValue else { return nil }
        let asked = headers.filter { $0.name.lowercased() == "access-control-request-method" }
        guard asked.count == 1 else { return nil }
        let wanted = asked[0].value.trimmingCharacters(in: .whitespaces)
        return isToken(wanted) ? wanted : nil
    }

    /// `name` as rules see it: a preflight has no body, so it has no name even
    /// when the request it asks for will, and a WebSocket's operations come after its handshake.
    static func matchingName(_ name: GraphQLRequestName, url: RequestURL, method: String, headers: [HTTPHeaderField]) -> GraphQLRequestName {
        preflightMethod(method, headers: headers) != nil || url.scheme.isWebSocket ? .absent : name
    }

    /// Whether the rule takes only some GraphQL names, so a request's name matters to it.
    public func hasGraphQLNames(_ ref: RuleRef) -> Bool {
        compiled.contains { $0.index == ref.index && $0.rule.graphQLOperations != nil }
    }

    /// Enabled rules top to bottom; the first that matches the URL and takes
    /// the request's method (`matchingMethod`) and GraphQL name decides.
    /// `headers`: the request's, read only to tell a preflight. The name is
    /// asked for (`needsGraphQLName`) only at a rule that has names and takes
    /// the rest of the request. A rule a known name rules out is passed by
    /// before its regex is run, so one that cannot be run stops only the
    /// requests that could be its own.
    public func decide(_ url: RequestURL, method: String, headers: [HTTPHeaderField], graphQL name: GraphQLRequestName = .unread) -> Decision {
        let matching = Self.matchingMethod(method, headers: headers)
        let name = Self.matchingName(name, url: url, method: method, headers: headers)
        for rule in compiled where rule.rule.enabled {
            if let methods = rule.rule.methods, !methods.contains(where: { $0.rawValue == matching }) { continue }
            if let names = rule.rule.graphQLOperations, name.rulesOut(names) { continue }
            let ref = RuleRef(index: rule.index, id: rule.rule.id, name: rule.rule.name)
            switch rule.matcher.match(url) {
            case .miss: continue
            case .tooLong: return .undecidable(ref, .tooLong)
            case .timedOut: return .undecidable(ref, .timedOut)
            case .match: break
            }
            if rule.rule.graphQLOperations != nil {
                switch name {
                case .unread: return .needsGraphQLName(ref)
                case .unreadable(let why): return .undecidable(ref, .graphQL(why))
                case .absent, .named: break
                }
            }
            let path = rule.stripPrefix.map { strip($0, from: url.path) } ?? url.path
            let cookies = RequestCookieEdit(set: rule.rule.cookies.compactMap { cookie in cookie.value.map { RequestCookie(name: cookie.name, value: $0) } },
                                            drop: rule.rule.dropCookies)
            let body = Self.requestBody(rule, method: method)
            let responseCookies = ResponseCookieEdit(add: rule.rule.responseCookies, drop: rule.rule.dropResponseCookies)
            let responseSet = rule.rule.responseHeaders.map { HTTPHeaderField(name: $0.name, value: $0.value) }
            let destination: Destination
            switch rule.target {
            case .passthrough:
                return .passthrough(Forwarding(
                    rule: ref,
                    destination: Destination(scheme: url.scheme, host: url.host, port: url.port, path: url.path, query: url.query),
                    headers: HeaderPlan(host: .keepOriginal, originRewrite: nil, set: rule.headers, drop: rule.rule.dropHeaders, cookies: cookies,
                                        dropsHeadersForReplacedBody: rule.rule.replaceResponseBody != nil, body: body),
                    response: ResponsePlan(cors: rule.rule.cors ? CORSPolicy(hosts: routed) : nil, set: responseSet,
                                           drop: rule.rule.dropResponseHeaders, cookies: responseCookies,
                                           body: rule.rule.replaceResponseBody, noStoreWhenChanged: true),
                    delayMilliseconds: rule.rule.delayMilliseconds, forcedStatus: rule.rule.forcedStatus, forcedBody: rule.rule.forcedBody
                ))
            case .local(let port):
                destination = Destination(scheme: .of(secure: false, webSocket: url.scheme.isWebSocket), host: "localhost", port: port, path: path, query: url.query)
            case .remote(let secure, let host, let port):
                destination = Destination(scheme: .of(secure: secure, webSocket: url.scheme.isWebSocket), host: host, port: port, path: path, query: url.query)
            }
            let web: Scheme = url.scheme.isSecure ? .https : .http
            let plan = HeaderPlan(
                host: rule.rule.keepHost ? .keepOriginal : .set(destination.authority),
                originRewrite: rule.rule.rewriteOrigin ? destination.origin : nil,
                requestOrigin: web.rawValue + "://" + ProxySwitchCore.authority(host: url.host, port: url.port, scheme: web),
                set: rule.headers,
                drop: rule.rule.dropHeaders,
                cookies: cookies,
                dropsForwardingHeaders: true,
                dropsConditionalHeaders: rule.rule.cacheOff,
                dropsHeadersForReplacedBody: rule.rule.replaceResponseBody != nil,
                body: body
            )
            let taken = rule.stripPrefix.flatMap { pathIsUnder(url.path, prefix: $0) ? $0 : nil }
            let response = ResponsePlan(
                cors: rule.rule.cors ? CORSPolicy(hosts: routed) : nil,
                cacheOff: rule.rule.cacheOff,
                set: responseSet,
                drop: rule.rule.dropResponseHeaders,
                cookies: responseCookies,
                body: rule.rule.replaceResponseBody,
                addresses: rule.rule.keepResponseAddresses ? nil
                    : AddressFix(ruleID: ref.id, url: url, method: matching, graphQL: name, destination: destination, restoredPrefix: taken)
            )
            return .forward(Forwarding(rule: ref, destination: destination, headers: plan, response: response,
                                       delayMilliseconds: rule.rule.delayMilliseconds, forcedStatus: rule.rule.forcedStatus,
                                       forcedBody: rule.rule.forcedBody))
        }
        return .noMatch
    }

    /// The rule's body for a request sent with `method`, compared as sent;
    /// nil for any other method, whose body has no defined meaning (RFC 9110
    /// 9.3), and for a rule that replaces none.
    static func requestBody(_ rule: CompiledRule, method: String) -> RequestBodyPlan? {
        guard let text = rule.rule.replaceRequestBody?.text, requestBodyMethods.contains(where: { $0.rawValue == method }) else { return nil }
        let own = rule.headers.last { $0.name.lowercased() == "content-type" }?.value
        return RequestBodyPlan(text: text, contentType: own ?? defaultContentType(forBody: text))
    }
}

/// scheme://host[:port] of an http or https URL or origin, written the way
/// `Destination.origin` writes one (lowercase, default port left out). nil for
/// anything else, the opaque "null" included.
func webOrigin(of text: String) -> String? {
    guard let parts = URLComponents(string: text), let schemeText = parts.scheme?.lowercased(),
          let scheme = Scheme(rawValue: schemeText), !scheme.isWebSocket,
          let encoded = parts.encodedHost, let host = asciiHost(encoded)
    else { return nil }
    let port = parts.port ?? scheme.defaultPort
    return scheme.rawValue + "://" + authority(host: host, port: port, scheme: scheme)
}

/// Takes `prefix` off the front of `path` once, only at a segment boundary;
/// nothing left is "/". A path not under the prefix (a regex rule can match
/// one) is forwarded as it is.
func strip(_ prefix: String, from path: String) -> String {
    guard pathIsUnder(path, prefix: prefix) else { return path }
    let rest = String(decoding: path.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
    return rest.isEmpty ? "/" : rest
}

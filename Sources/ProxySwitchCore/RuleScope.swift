import Foundation

/// What one rule takes over and where it sends it, in the terms a person
/// judges a received rule by: the hosts it intercepts, the target, the
/// headers it sets and the options that change the request and the response. The app's import
/// preview and `pxs import` / `pxs on --config` all read this one summary.
public struct RuleScope: Equatable, Sendable {
    public struct Host: Equatable, Sendable {
        /// As written in the rule, "*." included for a wildcard.
        public let text: String
        public let isWildcard: Bool

        public init(text: String, isWildcard: Bool) {
            self.text = text
            self.isWildcard = isWildcard
        }
    }

    public let id: String
    public let name: String?
    /// The hosts sent to the engine and opened with its certificate: a
    /// pattern's host, or a regex rule's `hosts`.
    public let hosts: [Host]
    /// The pattern or regex as written.
    public let match: String
    /// The only methods the rule takes, nil for every one (`Rule.methods`).
    public let methods: Set<RuleMethod>?
    /// The only GraphQL operation names the rule takes, nil for every request (`Rule.graphQLOperations`).
    public let graphQLOperations: Set<String>?
    public let isRegex: Bool
    public let target: RuleTarget
    /// Header names only; values never leave the rule through this.
    public let headerNames: [String]
    public let keepHost: Bool
    public let rewriteOrigin: Bool
    public let cors: Bool
    public let cacheOff: Bool
    /// Location and Set-Cookie reach the browser as the target sent them.
    public let keepResponseAddresses: Bool
    /// Names only, like `headerNames`, so one summary shape serves both.
    public let responseHeaderNames: [String]
    /// Milliseconds each request waits first, if any.
    public let delayMilliseconds: Int?
    /// The status the engine answers with instead of the target, if any.
    public let forcedStatus: Int?
    /// The forced body's size in UTF-8 bytes, if the rule has one. The text
    /// itself stays out: it can be long, and the size says it is there.
    public let forcedBodyBytes: Int?
    /// Request header names taken out.
    public let dropHeaderNames: [String]
    /// Response header names taken out.
    public let dropResponseHeaderNames: [String]
    /// Names of the request cookies set; like `headerNames`, values never
    /// leave the rule through this.
    public let cookieNames: [String]
    /// Names of the request cookies taken out.
    public let dropCookieNames: [String]
    /// The cookie names of the rule's Set-Cookie lines. They stay on the site
    /// after the rule goes off, which a person judging the rule should see.
    public let responseCookieNames: [String]
    /// Names of the cookies whose Set-Cookie lines are taken out.
    public let dropResponseCookieNames: [String]
    /// The replaced request body, if the rule has one.
    public let requestBody: RequestBody?
    /// What an export left out of the rule (`Rule.missingRequestValues`).
    public let missingRequestValues: [MissingRequestValue]
    /// The replaced response body's size in UTF-8 bytes, if the rule has one.
    public let responseBodyBytes: Int?
    /// The path taken off the front before forwarding, if any.
    public let stripPath: String?
    public let enabled: Bool
    /// The group label, if any. Not part of what the rule takes over; shown
    /// so two rules on the same hosts in different groups read apart.
    public let group: String?

    /// A replaced request body as a summary shows it: its size, never its text.
    public enum RequestBody: Equatable, Sendable {
        /// UTF-8 bytes.
        case bytes(Int)
        /// An export left the text out (`HeaderValues.omit`).
        case leftOut
    }

    /// A target that is neither this Mac nor the real server: requests, with
    /// the browser's cookies, go to someone else's server.
    public var sendsToOtherRemote: Bool {
        if case .remote = target { return true }
        return false
    }

    public init(_ rule: Rule) {
        id = rule.id
        name = rule.name
        enabled = rule.enabled
        group = rule.group
        methods = rule.methods
        graphQLOperations = rule.graphQLOperations
        target = rule.target
        keepHost = rule.keepHost
        rewriteOrigin = rule.rewriteOrigin
        headerNames = rule.headers.map(\.name)
        cors = rule.cors
        cacheOff = rule.cacheOff
        keepResponseAddresses = rule.keepResponseAddresses
        responseHeaderNames = rule.responseHeaders.map(\.name)
        delayMilliseconds = rule.delayMilliseconds
        forcedStatus = rule.forcedStatus
        forcedBodyBytes = rule.forcedBody?.utf8.count
        dropHeaderNames = rule.dropHeaders
        dropResponseHeaderNames = rule.dropResponseHeaders
        cookieNames = rule.cookies.map(\.name)
        dropCookieNames = rule.dropCookies
        responseCookieNames = rule.responseCookies.map { SetCookieLine($0).name }
        dropResponseCookieNames = rule.dropResponseCookies
        requestBody = rule.replaceRequestBody.map { $0.text.map { .bytes($0.utf8.count) } ?? .leftOut }
        missingRequestValues = rule.missingRequestValues
        responseBodyBytes = rule.replaceResponseBody?.utf8.count
        switch rule.match {
        case .pattern(let text, let strip):
            match = text
            isRegex = false
            let parsed = try? SimplePattern(parsing: text)
            hosts = [parsed.map { Host(text: $0.host.text, isWildcard: $0.host.isWildcard) } ?? Host(text: text, isWildcard: text.hasPrefix("*."))]
            stripPath = strip ? parsed?.path : nil
        case .regex(let source, let hostTexts, let prefix):
            match = source
            isRegex = true
            hosts = hostTexts.map { text in
                let parsed = try? HostPattern(parsing: text)
                return Host(text: parsed?.text ?? text, isWildcard: parsed?.isWildcard ?? text.hasPrefix("*."))
            }
            stripPath = prefix
        }
    }
}

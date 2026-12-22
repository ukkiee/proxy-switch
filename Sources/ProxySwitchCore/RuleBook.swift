import Foundation

/// One problem with one rule, found by the checks every save and load makes.
public struct RuleProblem: Equatable, Sendable {
    public let index: Int
    public let id: String
    public let reason: Reason

    public init(index: Int, id: String, reason: Reason) {
        self.index = index
        self.id = id
        self.reason = reason
    }

    public enum Reason: Equatable, Sendable {
        case idEmpty
        case idDuplicate
        /// Blank, longer than `RuleBook.nameLimit` characters, or holding a control character.
        case nameInvalid
        case nameDuplicate
        /// Blank, longer than `RuleBook.noteLimit` characters, or holding a
        /// control character or a line break.
        case noteInvalid
        /// Not a name `RuleGroups.isValidName` allows.
        case groupInvalid
        case pattern(PatternError)
        case regexDoesNotCompile
        case regexHostsEmpty
        case regexHost(String, PatternError)
        /// `stripPath` on a pattern with no path: nothing to take off.
        case stripPathWithoutPath
        /// Not "/" followed by a path that does not end in "/" and has no "?", "#" or "*".
        case stripPrefixInvalid
        case localPortOutOfRange
        case remoteURLInvalid
        case headerNameInvalid(String)
        /// A header that controls the transfer itself (`RuleBook.transportHeaders`),
        /// or an X-Forwarded-* header (`RuleBook.isForwardingHeader`).
        case headerForbidden(String)
        case headerDuplicate(String)
        /// CR, LF or NUL in a value would split the request.
        case headerValueInvalid(String)
        /// An enabled rule with a header whose value an export left out.
        case headerValueMissing(String)
        /// A response header the rule may not carry, and why.
        case responseHeader(String, ResponseHeaderProblem)
        /// More than `RuleBook.responseHeaderLimit` response headers.
        case responseHeadersTooMany
        /// CORS, cache off, kept response addresses, a delay, a forced status
        /// or a forced body on a passthrough rule. A real server's answer may
        /// be changed only in ways that open it to no other origin and make
        /// no answer up: headers, cookies and the body.
        case responseOptionsOnPassthrough
        /// A delay outside 1...`RuleBook.delayLimitMilliseconds`.
        case delayOutOfRange
        /// A status an answer with no body cannot carry (`RuleBook.forcedStatusProblem`).
        case forcedStatusNotAllowed
        /// A forced status that RFC 9110 requires this response header with,
        /// and the rule does not set it.
        case forcedStatusNeedsHeader(String)
        /// A forced body the rule may not carry, and why.
        case forcedBody(ForcedBodyProblem)
        /// A method list with no method in it: the rule could match nothing.
        case methodsEmpty
        /// GraphQL operation names the rule may not carry, and why.
        case graphQLOperations(GraphQLNameError)
        /// This rule's bodies take the bodies of the list (`RuleBook.bodyBytes`:
        /// forced, request and response bodies), counted from the top, over
        /// `RuleBook.forcedBodyTotalLimit`. Each body may be within
        /// `forcedBodyLimit`; it is the list that is too large.
        /// Only a save makes this check (`RuleBook.saveProblems`).
        case forcedBodiesTooLarge
        /// A name in `Rule.dropHeaders` the rule may not carry, and why.
        case droppedHeader(String, RewriteProblem)
        /// A name in `Rule.dropResponseHeaders` the rule may not carry, and why.
        case droppedResponseHeader(String, RewriteProblem)
        /// A cookie in `Rule.cookies` or a name in `Rule.dropCookies`, and why.
        case cookie(String, RewriteProblem)
        /// A line in `Rule.responseCookies`, by the cookie name it reads as,
        /// or a name in `Rule.dropResponseCookies`, and why.
        case responseCookie(String, RewriteProblem)
        /// More than `RuleBook.responseHeaderLimit` entries in this list.
        case tooMany(RewriteList)
        /// Cookies set or taken out beside a Cookie request header set or
        /// taken out: the two would change one header, and which wins would be a guess.
        case cookieHeaderWithCookies
        case requestBody(ReplacedBodyProblem)
        case responseBody(ReplacedBodyProblem)
        /// A header the rule sets (in `Rule.headers` on the request side, in
        /// `Rule.responseHeaders` on the response side) that its replaced
        /// body (`body`: the request's or the response's) takes out of the
        /// message (`RuleBook.replacedBodyClearedHeaders`): set again, it
        /// would describe a body that is not the one sent.
        case headerClearedByBody(String, header: MessageSide, body: MessageSide)
    }
}

/// Which message of the exchange a header or a body belongs to.
public enum MessageSide: String, Equatable, Sendable, CaseIterable {
    case request, response
}

/// Why one entry of a rewrite list cannot be stored.
public enum RewriteProblem: Equatable, Sendable {
    /// Not an RFC 9110 token.
    case nameInvalid
    /// A header name the same side's set list refuses too: on a request
    /// `RuleBook.transportHeaders` and X-Forwarded-*, on a response
    /// `RuleBook.isForbiddenResponseHeader`.
    case forbidden
    /// Twice in one list. Header names compare without case, cookie names exactly.
    case duplicate
    /// In both the list that sets and the list that takes out, on one side:
    /// which one wins would be a guess.
    case setAndDropped
    /// A response header cache off writes (`RuleBook.cacheOffResponseHeaders`).
    case overridesCacheOff
    /// A request cookie value that is not an RFC 6265 4.1.1 cookie-value, or
    /// a Set-Cookie line RFC 6265bis 5.6 would ignore (`SetCookieLine.isStored`).
    case valueInvalid
    /// A cookie value, or a whole Set-Cookie line, over
    /// `RuleBook.responseHeaderValueLimit` UTF-8 bytes.
    case valueTooLong
    /// An enabled rule with a request cookie whose value an export left out.
    case valueMissing
}

/// A rule's list that `RuleProblem.Reason.tooMany` names, by its field.
public enum RewriteList: String, Equatable, Sendable, CaseIterable {
    case dropHeaders, dropResponseHeaders, cookies, dropCookies, responseCookies, dropResponseCookies
}

/// Why a replaced body cannot be stored.
public enum ReplacedBodyProblem: Equatable, Sendable {
    /// No text at all: an empty body is not a replacement.
    case empty
    /// Longer than `RuleBook.forcedBodyLimit` UTF-8 bytes.
    case tooLarge
    /// An enabled rule whose request body an export left out.
    case valueMissing
    /// A request body on a rule whose methods take none of
    /// `RuleBook.requestBodyMethods`: it would never be sent.
    case noMethodSendsBody
    /// A response body beside `Rule.forcedStatus`: the forced answer never
    /// asks the target, and whether the request reaches a server must not
    /// turn on whether a status is set.
    case withForcedStatus
}

public enum ForcedBodyProblem: Equatable, Sendable {
    /// A body with no forced status: the target answers, and the body would never be sent.
    case needsStatus
    /// No text at all; a forced answer without `forcedBody` already has no body.
    case empty
    /// Longer than `RuleBook.forcedBodyLimit` UTF-8 bytes.
    case tooLarge
    /// A status that must not carry content (`RuleBook.forcedStatusesWithoutBody`).
    case statusHasNoBody
}

public enum ResponseHeaderProblem: Equatable, Sendable {
    /// Not an RFC 9110 token.
    case nameInvalid
    /// `RuleBook.isForbiddenResponseHeader`.
    case forbidden
    case duplicate
    /// CR, LF or NUL in the value.
    case valueInvalid
    /// Longer than `RuleBook.responseHeaderValueLimit` UTF-8 bytes.
    case valueTooLong
    /// One of `RuleBook.cacheOffResponseHeaders` on a rule with cache off:
    /// which of the two wins would be a guess.
    case overridesCacheOff
}

public struct RuleProblems: Error, Equatable, Sendable {
    public let problems: [RuleProblem]
}

/// Checked, parsed rules, ready to match. Building one runs every check, so a
/// pattern or regex that does not parse is a save-time error and never reaches
/// a request.
public struct RuleBook: Sendable {
    public let config: ConfigFile
    let compiled: [CompiledRule]
    /// `routedHostPatterns`, worked out once: every CONNECT and every CORS
    /// origin check reads it.
    let routed: [HostPattern]

    public static let nameLimit = 80
    public static let noteLimit = 200

    /// The longest `matchText` a regex rule is run against, in UTF-8 bytes.
    /// ICU has no time limit, and the cost of a backtracking pattern grows with
    /// the input, so a longer URL is not run at all. It is not a miss either:
    /// the rule might match, so `decide` stops there with `.undecidable`.
    public static let regexInputLimit = 8 * 1024

    /// The longest one regex rule may run on one URL. The match runs on the
    /// engine's event loop, so a pattern that backtracks without end would
    /// stall every connection there; past this it stops, and `decide` stops
    /// with `.undecidable` as for a URL over the limit.
    public static let regexTimeBudget: Duration = .milliseconds(50)

    /// Header names a rule may not set: they belong to the engine's framing of
    /// the request, and a wrong one breaks the connection rather than the page.
    public static let transportHeaders: Set<String> = [
        "host", "content-length", "connection", "transfer-encoding", "upgrade",
        "keep-alive", "proxy-connection", "te", "trailer",
    ]

    /// X-Forwarded-*: never sent to a forward target. With Origin rewritten,
    /// X-Forwarded-Host makes Next.js turn a Server Action down.
    public static func isForwardingHeader(_ name: String) -> Bool {
        name.lowercased().hasPrefix("x-forwarded-")
    }

    /// Our own limits, not a standard's: enough for a dev setup, small enough
    /// that a pasted file cannot grow every response without bound.
    public static let responseHeaderLimit = 32
    public static let responseHeaderValueLimit = 4096

    /// Response header names a rule may not set. Framing and hop-by-hop
    /// headers would break the connection; Location and Set-Cookie carry
    /// addresses, which `AddressFix` alone changes; Content-Encoding would misname
    /// a body the engine passes through as it came.
    public static let responseForbiddenHeaders: Set<String> = transportHeaders.union([
        "content-encoding", "set-cookie", "location", "proxy-authenticate",
    ])

    /// Also every Access-Control-* name: CORS opens only through `Rule.cors`,
    /// so no rule can open it to any origin by hand.
    public static func isForbiddenResponseHeader(_ name: String) -> Bool {
        let lower = name.lowercased()
        return responseForbiddenHeaders.contains(lower) || lower.hasPrefix(corsHeaderPrefix)
    }

    static let corsHeaderPrefix = "access-control-"

    /// The longest delay a rule may hold a request for. The engine runs no
    /// timer of its own while a delay waits (the body clock stops while reads
    /// are held, and the response clock starts once the target has the
    /// request), so this is our own limit: a waiting request holds one of the
    /// engine's client connections, and a minute reaches URLSession's default
    /// wait for more data (timeoutIntervalForRequest, 60 s), the client
    /// timeout a delay is most often used to test.
    public static let delayLimitMilliseconds = 60_000

    /// Statuses RFC 9110 requires a header with, which the rule must set as a
    /// response header for the engine's bodiless answer to be a whole one.
    public static let forcedStatusRequiredHeaders: [Int: String] = [401: "WWW-Authenticate", 405: "Allow"]
    /// The classes a forced status may come from, and the codes in them it may not be.
    public static let forcedStatusRanges: [ClosedRange<Int>] = [200...299, 400...599]
    public static let forcedStatusExcluded: Set<Int> = [206, 407, 426]

    /// Why `status` cannot be a forced status on a rule with these response
    /// headers, or nil when it can. A forced answer has no body and no header
    /// the engine makes up, so only a final status that is whole that way is
    /// allowed (RFC 9110 15):
    /// - 1xx is interim, never the last answer.
    /// - 3xx needs a Location (or, for 304, a cached response to complete),
    ///   and Location is not a header a rule may set.
    /// - 206 needs Content-Range describing a body; 407 needs
    ///   Proxy-Authenticate and 426 needs Upgrade, which a rule may not set.
    /// - 401 and 405 need the header in `forcedStatusRequiredHeaders`.
    public static func forcedStatusProblem(_ status: Int, responseHeaders: [ResponseHeader]) -> RuleProblem.Reason? {
        guard forcedStatusRanges.contains(where: { $0.contains(status) }), !forcedStatusExcluded.contains(status) else {
            return .forcedStatusNotAllowed
        }
        if let needed = forcedStatusRequiredHeaders[status],
           !responseHeaders.contains(where: { $0.name.lowercased() == needed.lowercased() }) {
            return .forcedStatusNeedsHeader(needed)
        }
        return nil
    }

    /// The largest forced body, in UTF-8 bytes. Our own limit: the body is
    /// stored in the settings file, read by the panel and sent over the
    /// control socket with every rule list, so it stays small.
    public static let forcedBodyLimit = 64 * 1024

    /// The largest sum of every body (`bodyBytes`) in one list (the settings
    /// file, and with project rules on, the two together), in UTF-8 bytes.
    /// Our own limit, set by the control socket's one-line limit
    /// (`ControlSocketServer.lineLimit` in Adapters, whose tests hold the two
    /// together). The longest line that carries bodies is `map`'s answer:
    /// the new rule and the status with every rule, so the sum plus one more
    /// rule's bodies, which can be a request body and an answer's, each at
    /// `forcedBodyLimit`. JSON writes a control character as \u00XX, 6 bytes
    /// for 1. An export's file, a JSON text sent as a JSON string, writes it
    /// as 7 but carries the sum alone. Both must leave room in the line for
    /// every other field.
    public static let forcedBodyTotalLimit = 4 * forcedBodyLimit

    /// Statuses that must not carry content: 204 (RFC 9110 15.3.5) and 205 (15.3.6).
    public static let forcedStatusesWithoutBody: Set<Int> = [204, 205]

    /// Why `body` cannot be the forced body of a rule forcing `status`, or nil when it can.
    public static func forcedBodyProblem(_ body: String, status: Int?) -> ForcedBodyProblem? {
        guard let status else { return .needsStatus }
        if body.isEmpty { return .empty }
        if body.utf8.count > forcedBodyLimit { return .tooLarge }
        if forcedStatusesWithoutBody.contains(status) { return .statusHasNoBody }
        return nil
    }

    /// The Content-Type a forced body goes out with when the rule sets none
    /// as a response header: JSON for a body that parses as a JSON object or
    /// array, plain UTF-8 text for anything else. A bare number or string is
    /// left as text: as a made-up API answer it is more often a message than a
    /// JSON value. application/json has no charset parameter (RFC 8259 11).
    public static func defaultContentType(forBody body: String) -> String {
        if parsesAsJSON(body) { return "application/json" }
        return "text/plain; charset=utf-8"
    }

    /// Whether `body` parses as a JSON object or array, or with
    /// `bareValues` as any JSON value, by the parser `defaultContentType` uses.
    public static func parsesAsJSON(_ body: String, bareValues: Bool = false) -> Bool {
        (try? JSONSerialization.jsonObject(with: Data(body.utf8), options: bareValues ? .fragmentsAllowed : [])) != nil
    }

    /// What cache off takes out of a response, before it adds Cache-Control: no-store.
    public static let cacheOffResponseHeaders: Set<String> = ["cache-control", "etag", "last-modified", "expires"]

    /// What cache off takes out of a request, so the target answers in full
    /// rather than 304. If-Match and If-Range stay: writes and range requests
    /// rely on them being right.
    public static let cacheOffRequestHeaders: Set<String> = ["if-none-match", "if-modified-since"]

    /// What a rule that replaces the response body takes out of the request:
    /// a 304 has no body to replace, and a 206's range would not match the
    /// replacement.
    public static let replacedResponseBodyRequestHeaders: Set<String> = cacheOffRequestHeaders.union(["range", "if-range"])

    /// What a replaced response body takes out of the target's head: the
    /// framing and coding of the body that is thrown away, and what describes
    /// it (ranges, validators, digests). Content-Length and Content-Type are
    /// then written for the replacement.
    public static let replacedResponseBodyHeaders: Set<String> = [
        "content-encoding", "content-length", "transfer-encoding", "content-range", "accept-ranges",
        "etag", "last-modified", "content-digest", "repr-digest",
    ]

    /// What a replaced request body takes out of the browser's request
    /// before its own Content-Type and Content-Length are written.
    public static let replacedRequestBodyHeaders: Set<String> = [
        "content-length", "transfer-encoding", "content-encoding", "content-type", "expect",
    ]

    /// The names, lowercased, a rule's `header` side may not set beside a
    /// replaced `body`: what the engine takes out for that body
    /// (`replacedRequestBodyHeaders`, `replacedResponseBodyRequestHeaders`,
    /// `replacedResponseBodyHeaders`), less Content-Type, which a rule may
    /// set to name its body's type, and less the names that side refuses
    /// anyway, whose own reason stands. Empty for a request body and the
    /// response head: a request body changes nothing the response carries.
    public static func replacedBodyClearedHeaders(header: MessageSide, body: MessageSide) -> Set<String> {
        let cleared: Set<String> = switch (header, body) {
        case (.request, .request): replacedRequestBodyHeaders
        case (.request, .response): replacedResponseBodyRequestHeaders
        case (.response, .response): replacedResponseBodyHeaders
        case (.response, .request): []
        }
        return cleared.filter { name in
            guard name != "content-type" else { return false }
            switch header {
            case .request: return !transportHeaders.contains(name) && !isForwardingHeader(name)
            case .response: return !isForbiddenResponseHeader(name)
            }
        }
    }

    /// The methods a replaced request body is sent with. A body on any other
    /// has no defined meaning (RFC 9110 9.3), and some servers refuse one.
    public static let requestBodyMethods: Set<RuleMethod> = [.POST, .PUT, .PATCH, .QUERY]

    /// Whether a response with `status` carries no body to replace: 1xx
    /// (101 among them), 204 and 205 (`forcedStatusesWithoutBody`), and 304.
    public static func statusCarriesNoBody(_ status: Int) -> Bool {
        (100...199).contains(status) || forcedStatusesWithoutBody.contains(status) || status == 304
    }

    /// The body text a rule holds, in UTF-8 bytes: forced, request and
    /// response bodies together, as `forcedBodyTotalLimit` counts them.
    public static func bodyBytes(_ rule: Rule) -> Int {
        (rule.forcedBody?.utf8.count ?? 0) + (rule.replaceRequestBody?.text?.utf8.count ?? 0) + (rule.replaceResponseBody?.utf8.count ?? 0)
    }

    public init(_ config: ConfigFile) throws(RuleProblems) {
        let (compiled, problems) = Self.compileAll(config.rules, allowingMissingHeaderValues: false)
        guard problems.isEmpty else { throw RuleProblems(problems: problems) }
        self.config = config
        self.compiled = compiled
        var seen = Set<HostPattern>()
        // Rules often share a host; it is listed once, where it first appears.
        self.routed = compiled.filter { $0.rule.enabled && ($0.target != .passthrough || $0.rule.rewrites) }.flatMap(\.pacHosts)
            .filter { seen.insert($0).inserted }
    }

    public static func problems(in config: ConfigFile) -> [RuleProblem] {
        compileAll(config.rules, allowingMissingHeaderValues: false).1
    }

    /// `problems(in:)` and the limits on a list as a whole, which only a save
    /// makes: a file saved before a limit existed still loads and routes, and
    /// only a change that keeps it over the limit is refused.
    public static func saveProblems(in config: ConfigFile) -> [RuleProblem] {
        problems(in: config) + totalProblems(config.rules)
    }

    /// `forcedBodiesTooLarge` on the rule whose bodies take the running sum
    /// over `forcedBodyTotalLimit`, or nothing.
    public static func totalProblems(_ rules: [Rule]) -> [RuleProblem] {
        var total = 0
        for (index, rule) in rules.enumerated() {
            let bytes = bodyBytes(rule)
            guard bytes > 0 else { continue }
            total += bytes
            if total > forcedBodyTotalLimit { return [RuleProblem(index: index, id: rule.id, reason: .forcedBodiesTooLarge)] }
        }
        return []
    }

    /// Whether the two rules could take the same request: their patterns or
    /// regexes read the same and their methods and GraphQL names overlap. Import, `pxs map`,
    /// `pxs rules copy`, groups and the panel's duplicate compare rules so.
    /// False when either fails its checks.
    public static func sameMatch(_ one: Rule, _ other: Rule) -> Bool {
        guard let key = matchKey(one) else { return false }
        return matchKey(other) == key && conditionsOverlap(one, other)
    }

    /// Whether the methods and the GraphQL names of two rules on one match
    /// let both take the same request.
    static func conditionsOverlap(_ one: Rule, _ other: Rule) -> Bool {
        methodsOverlap(one.methods, other.methods) && graphQLOverlap(one.graphQLOperations, other.graphQLOperations)
    }

    /// Unlike a method list, names are not compared with "every name": the
    /// names a rule leaves out cannot be listed, so a rule for one name above
    /// a rule for the rest is the only way to write that. Names overlap only
    /// with names, and a rule without any only with another without.
    static func graphQLOverlap(_ one: Set<String>?, _ other: Set<String>?) -> Bool {
        guard let one, let other else { return one == nil && other == nil }
        return !one.isDisjoint(with: other)
    }

    /// Where a new rule goes into `rules`: at the end, except that a rule
    /// with GraphQL names goes right above the first rule without them that
    /// would take its requests before it.
    public static func position(of rule: Rule, in rules: [Rule]) -> Int {
        guard rule.graphQLOperations != nil, let key = matchKey(rule) else { return rules.count }
        return rules.firstIndex { hides(rule, key: key, under: $0, key: matchKey($0)) } ?? rules.count
    }

    /// Whether `other`, above `rule`, takes requests `rule` names first: it is
    /// on the same match with a method in common, and takes every name.
    private static func hides(_ rule: Rule, key: String, under other: Rule, key otherKey: @autoclosure () -> String?) -> Bool {
        rule.graphQLOperations != nil && other.graphQLOperations == nil && methodsOverlap(rule.methods, other.methods) && otherKey() == key
    }

    /// A rule with GraphQL names and a rule above it that takes its
    /// requests first, each with its index in the list.
    public struct Shadowed: Equatable, Sendable {
        public let rule: Rule
        public let index: Int
        public let by: Rule
        public let byIndex: Int
        /// The methods `by` takes first; nil when they are all that `rule` takes.
        public let methods: Set<RuleMethod>?
    }

    /// The rules of a list that sit below where `position` would put them,
    /// one entry for each rule that is on and the first to take the requests of
    /// some method. A list keeps such an order when a person or a file set it,
    /// so it is told, not changed.
    public static func shadowed(in rules: [Rule]) -> [Shadowed] {
        guard rules.contains(where: { $0.graphQLOperations != nil }) else { return [] }
        let keys = rules.map(matchKey)
        let every = Set(RuleMethod.allCases)
        return rules.indices.flatMap { index -> [Shadowed] in
            guard let key = keys[index] else { return [] }
            let own = rules[index].methods ?? every
            var left = own
            var found: [Shadowed] = []
            for above in rules[..<index].indices where rules[above].enabled && hides(rules[index], key: key, under: rules[above], key: keys[above]) {
                let taken = left.intersection(rules[above].methods ?? every)
                guard !taken.isEmpty else { continue }
                found.append(Shadowed(rule: rules[index], index: index, by: rules[above], byIndex: above, methods: taken == own ? nil : taken))
                left.subtract(taken)
                if left.isEmpty { break }
            }
            return found
        }
    }

    /// `rules` with `rule` put in at its `position`.
    public static func adding(_ rule: Rule, to rules: [Rule]) -> [Rule] {
        var list = rules
        list.insert(rule, at: position(of: rule, in: rules))
        return list
    }

    /// nil is every method, so it overlaps any list. Overlap is judged without
    /// order: a rule for every method above a POST rule on the same match
    /// would hide it, and one below it would take what the POST rule leaves,
    /// which reads as the same pattern twice. Lists that share no method
    /// never take the same request, so both are reached in either order.
    public static func methodsOverlap(_ one: Set<RuleMethod>?, _ other: Set<RuleMethod>?) -> Bool {
        guard let one, let other else { return true }
        return !one.isDisjoint(with: other)
    }

    static func matchKey(_ rule: Rule) -> String? {
        compile(rule, at: 0, allowingMissingHeaderValues: true).0?.matchKey
    }

    static func compileAll(_ rules: [Rule], allowingMissingHeaderValues: Bool) -> ([CompiledRule], [RuleProblem]) {
        var compiled: [CompiledRule] = []
        var problems: [RuleProblem] = []
        var ids = Set<String>()
        var names = Set<String>()
        for (index, rule) in rules.enumerated() {
            var (one, reasons) = compile(rule, at: index, allowingMissingHeaderValues: allowingMissingHeaderValues)
            if !rule.id.isEmpty, !ids.insert(rule.id).inserted { reasons.append(.idDuplicate) }
            if let name = rule.name, !names.insert(name).inserted { reasons.append(.nameDuplicate) }
            if let one, reasons.isEmpty { compiled.append(one) }
            problems += reasons.map { RuleProblem(index: index, id: rule.id, reason: $0) }
        }
        return (compiled, problems)
    }

    static func compile(_ rule: Rule, at index: Int, allowingMissingHeaderValues: Bool) -> (CompiledRule?, [RuleProblem.Reason]) {
        var reasons: [RuleProblem.Reason] = []
        if rule.id.isEmpty { reasons.append(.idEmpty) }
        if let name = rule.name, !isValidName(name) { reasons.append(.nameInvalid) }
        if let note = rule.note, !isValidNote(note) { reasons.append(.noteInvalid) }
        if let group = rule.group, !RuleGroups.isValidName(group) { reasons.append(.groupInvalid) }
        if rule.methods?.isEmpty == true { reasons.append(.methodsEmpty) }
        if let problem = rule.graphQLOperations.flatMap(GraphQLOperation.problem) { reasons.append(.graphQLOperations(problem)) }

        var matcher: Matcher?
        var matchKey = ""
        var pacHosts: [HostPattern] = []
        var strip: String?
        switch rule.match {
        case .pattern(let text, let stripPath):
            do throws(PatternError) {
                let pattern = try SimplePattern(parsing: text)
                matcher = .pattern(pattern)
                matchKey = "pattern " + pattern.text
                pacHosts = [pattern.host]
                if stripPath {
                    if let path = pattern.path { strip = path } else { reasons.append(.stripPathWithoutPath) }
                }
            } catch {
                reasons.append(.pattern(error))
            }
        case .regex(let source, let hosts, let stripPrefix):
            matchKey = "regex " + source
            // The source must compile on its own first: wrapped, "a)|(b" would.
            if (try? NSRegularExpression(pattern: source)) != nil,
               let whole = try? NSRegularExpression(pattern: "\\A(?:" + source + ")\\z") {
                matcher = .regex(UncheckedRegex(whole))
            } else {
                reasons.append(.regexDoesNotCompile)
            }
            if hosts.isEmpty { reasons.append(.regexHostsEmpty) }
            for host in hosts {
                do throws(PatternError) { pacHosts.append(try HostPattern(parsing: host)) } catch { reasons.append(.regexHost(host, error)) }
            }
            if let stripPrefix {
                if isValidStripPrefix(stripPrefix) { strip = stripPrefix } else { reasons.append(.stripPrefixInvalid) }
            }
        }

        var target: CompiledTarget?
        switch rule.target {
        case .local(let port):
            if (1...65535).contains(port) { target = .local(port: port) } else { reasons.append(.localPortOutOfRange) }
        case .remote(let text):
            if let remote = remoteTarget(text) { target = remote } else { reasons.append(.remoteURLInvalid) }
        case .passthrough:
            target = .passthrough
        }

        var seen = Set<String>()
        for header in rule.headers {
            let lower = header.name.lowercased()
            guard isToken(header.name) else {
                reasons.append(.headerNameInvalid(header.name))
                continue
            }
            if transportHeaders.contains(lower) || isForwardingHeader(lower) { reasons.append(.headerForbidden(header.name)) }
            if !seen.insert(lower).inserted { reasons.append(.headerDuplicate(header.name)) }
            if let value = header.value {
                if value.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" }) {
                    reasons.append(.headerValueInvalid(header.name))
                }
            } else if rule.enabled, !allowingMissingHeaderValues {
                reasons.append(.headerValueMissing(header.name))
            }
        }

        reasons += responseProblems(rule)
        reasons += rewriteProblems(rule, allowingMissingValues: allowingMissingHeaderValues)

        guard reasons.isEmpty, let matcher, let target else { return (nil, reasons) }
        let fields = rule.headers.compactMap { header in header.value.map { HTTPHeaderField(name: header.name, value: $0) } }
        return (CompiledRule(index: index, rule: rule, matcher: matcher, matchKey: matchKey, pacHosts: pacHosts, stripPrefix: strip, target: target, headers: fields), [])
    }

    static func responseProblems(_ rule: Rule) -> [RuleProblem.Reason] {
        var reasons: [RuleProblem.Reason] = []
        if rule.target == .passthrough, rule.cors || rule.cacheOff || rule.keepResponseAddresses
            || rule.delayMilliseconds != nil || rule.forcedStatus != nil || rule.forcedBody != nil {
            reasons.append(.responseOptionsOnPassthrough)
        }
        if let delay = rule.delayMilliseconds, !(1...delayLimitMilliseconds).contains(delay) { reasons.append(.delayOutOfRange) }
        if let status = rule.forcedStatus, let problem = forcedStatusProblem(status, responseHeaders: rule.responseHeaders) {
            reasons.append(problem)
        }
        if let body = rule.forcedBody, let problem = forcedBodyProblem(body, status: rule.forcedStatus) {
            reasons.append(.forcedBody(problem))
        }
        if rule.responseHeaders.count > responseHeaderLimit { reasons.append(.responseHeadersTooMany) }
        var seen = Set<String>()
        for header in rule.responseHeaders {
            let lower = header.name.lowercased()
            guard isToken(header.name) else {
                reasons.append(.responseHeader(header.name, .nameInvalid))
                continue
            }
            if isForbiddenResponseHeader(lower) { reasons.append(.responseHeader(header.name, .forbidden)) }
            if !seen.insert(lower).inserted { reasons.append(.responseHeader(header.name, .duplicate)) }
            if rule.cacheOff, cacheOffResponseHeaders.contains(lower) { reasons.append(.responseHeader(header.name, .overridesCacheOff)) }
            if header.value.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" }) {
                reasons.append(.responseHeader(header.name, .valueInvalid))
            }
            if header.value.utf8.count > responseHeaderValueLimit { reasons.append(.responseHeader(header.name, .valueTooLong)) }
        }
        return reasons
    }

    /// `headerClearedByBody` for each header the rule sets that a body it
    /// replaces takes out again, in the order the rule lists them.
    static func clearedHeaderProblems(_ rule: Rule) -> [RuleProblem.Reason] {
        var bodies: [MessageSide] = []
        if rule.replaceRequestBody != nil { bodies.append(.request) }
        if rule.replaceResponseBody != nil { bodies.append(.response) }
        guard !bodies.isEmpty else { return [] }
        let names: [(MessageSide, [String])] = [(.request, rule.headers.map(\.name)), (.response, rule.responseHeaders.map(\.name))]
        var reasons: [RuleProblem.Reason] = []
        for (side, list) in names {
            for name in list {
                for body in bodies where replacedBodyClearedHeaders(header: side, body: body).contains(name.lowercased()) {
                    reasons.append(.headerClearedByBody(name, header: side, body: body))
                }
            }
        }
        return reasons
    }

    /// The header, cookie and body rewrites (design 4, request and response
    /// rewrites). Each list is checked on its own and against the list it
    /// pairs with, so no two rewrites of one rule change the same value.
    static func rewriteProblems(_ rule: Rule, allowingMissingValues: Bool) -> [RuleProblem.Reason] {
        var reasons: [RuleProblem.Reason] = []
        let lengths: [RewriteList: Int] = [
            .dropHeaders: rule.dropHeaders.count, .dropResponseHeaders: rule.dropResponseHeaders.count,
            .cookies: rule.cookies.count, .dropCookies: rule.dropCookies.count,
            .responseCookies: rule.responseCookies.count, .dropResponseCookies: rule.dropResponseCookies.count,
        ]
        for list in RewriteList.allCases where (lengths[list] ?? 0) > responseHeaderLimit { reasons.append(.tooMany(list)) }

        let requestSet = Set(rule.headers.map { $0.name.lowercased() })
        var seen = Set<String>()
        for name in rule.dropHeaders {
            let lower = name.lowercased()
            guard isToken(name) else {
                reasons.append(.droppedHeader(name, .nameInvalid))
                continue
            }
            if transportHeaders.contains(lower) || isForwardingHeader(lower) { reasons.append(.droppedHeader(name, .forbidden)) }
            if !seen.insert(lower).inserted { reasons.append(.droppedHeader(name, .duplicate)) }
            if requestSet.contains(lower) { reasons.append(.droppedHeader(name, .setAndDropped)) }
        }

        let responseSet = Set(rule.responseHeaders.map { $0.name.lowercased() })
        seen = []
        for name in rule.dropResponseHeaders {
            let lower = name.lowercased()
            guard isToken(name) else {
                reasons.append(.droppedResponseHeader(name, .nameInvalid))
                continue
            }
            if isForbiddenResponseHeader(lower) { reasons.append(.droppedResponseHeader(name, .forbidden)) }
            if !seen.insert(lower).inserted { reasons.append(.droppedResponseHeader(name, .duplicate)) }
            if responseSet.contains(lower) { reasons.append(.droppedResponseHeader(name, .setAndDropped)) }
            if rule.cacheOff, cacheOffResponseHeaders.contains(lower) { reasons.append(.droppedResponseHeader(name, .overridesCacheOff)) }
        }

        if !rule.cookies.isEmpty || !rule.dropCookies.isEmpty,
           requestSet.contains("cookie") || rule.dropHeaders.contains(where: { $0.lowercased() == "cookie" }) {
            reasons.append(.cookieHeaderWithCookies)
        }
        let droppedCookies = Set(rule.dropCookies)
        seen = []
        for cookie in rule.cookies {
            guard isToken(cookie.name) else {
                reasons.append(.cookie(cookie.name, .nameInvalid))
                continue
            }
            if !seen.insert(cookie.name).inserted { reasons.append(.cookie(cookie.name, .duplicate)) }
            if droppedCookies.contains(cookie.name) { reasons.append(.cookie(cookie.name, .setAndDropped)) }
            if let value = cookie.value {
                if !isCookieValue(value) { reasons.append(.cookie(cookie.name, .valueInvalid)) }
                if value.utf8.count > responseHeaderValueLimit { reasons.append(.cookie(cookie.name, .valueTooLong)) }
            } else if rule.enabled, !allowingMissingValues {
                reasons.append(.cookie(cookie.name, .valueMissing))
            }
        }
        reasons += cookieNameProblems(rule.dropCookies).map { .cookie($0, $1) }

        let droppedResponseCookies = Set(rule.dropResponseCookies)
        seen = []
        for line in rule.responseCookies {
            let parsed = SetCookieLine(line)
            guard isToken(parsed.name) else {
                reasons.append(.responseCookie(parsed.name, .nameInvalid))
                continue
            }
            if line.utf8.count > responseHeaderValueLimit {
                reasons.append(.responseCookie(parsed.name, .valueTooLong))
            } else if !parsed.isStored {
                reasons.append(.responseCookie(parsed.name, .valueInvalid))
            }
            if !seen.insert(parsed.name).inserted { reasons.append(.responseCookie(parsed.name, .duplicate)) }
            if droppedResponseCookies.contains(parsed.name) { reasons.append(.responseCookie(parsed.name, .setAndDropped)) }
        }
        reasons += cookieNameProblems(rule.dropResponseCookies).map { .responseCookie($0, $1) }

        if let setting = rule.replaceRequestBody {
            if let text = setting.text {
                if let problem = bodyTextProblem(text) { reasons.append(.requestBody(problem)) }
            } else if rule.enabled, !allowingMissingValues {
                reasons.append(.requestBody(.valueMissing))
            }
            if let methods = rule.methods, methods.isDisjoint(with: requestBodyMethods) { reasons.append(.requestBody(.noMethodSendsBody)) }
        }
        reasons += clearedHeaderProblems(rule)
        if let body = rule.replaceResponseBody {
            if let problem = bodyTextProblem(body) { reasons.append(.responseBody(problem)) }
            if rule.forcedStatus != nil { reasons.append(.responseBody(.withForcedStatus)) }
        }
        return reasons
    }

    /// A list of cookie names to take out: tokens, each once.
    static func cookieNameProblems(_ names: [String]) -> [(String, RewriteProblem)] {
        var seen = Set<String>()
        var problems: [(String, RewriteProblem)] = []
        for name in names {
            guard isToken(name) else {
                problems.append((name, .nameInvalid))
                continue
            }
            if !seen.insert(name).inserted { problems.append((name, .duplicate)) }
        }
        return problems
    }

    /// The limits a replaced body shares with `forcedBodyProblem`.
    static func bodyTextProblem(_ text: String) -> ReplacedBodyProblem? {
        if text.isEmpty { return .empty }
        if text.utf8.count > forcedBodyLimit { return .tooLarge }
        return nil
    }

    static func isValidName(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && name.count <= nameLimit
            && !name.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    static func isValidNote(_ note: String) -> Bool {
        !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && note.count <= noteLimit
            && !note.unicodeScalars.contains { scalar in
                switch scalar.properties.generalCategory {
                case .control, .lineSeparator, .paragraphSeparator: true
                default: false
                }
            }
    }

    /// A note as typed, the way it is stored: without surrounding whitespace,
    /// and none at all when nothing is left.
    public static func normalizedNote(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    static func isValidStripPrefix(_ prefix: String) -> Bool {
        prefix.hasPrefix("/") && prefix.count > 1 && !prefix.hasSuffix("/")
            && !prefix.contains(where: { "?#* ".contains($0) || $0.isNewline })
    }

    /// An http or https origin: no user info, path, query or fragment.
    static func remoteTarget(_ text: String) -> CompiledTarget? {
        guard let parts = URLComponents(string: text),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let encoded = parts.encodedHost, let host = asciiHost(encoded), HostPattern.isHostName(host),
              parts.user == nil, parts.password == nil,
              parts.percentEncodedQuery == nil, parts.percentEncodedFragment == nil,
              parts.percentEncodedPath.isEmpty || parts.percentEncodedPath == "/"
        else { return nil }
        let secure = scheme == "https"
        let port = parts.port ?? (secure ? 443 : 80)
        guard (1...65535).contains(port) else { return nil }
        return .remote(secure: secure, host: host, port: port)
    }

    /// RFC 9110 token characters.
    static func isToken(_ name: String) -> Bool {
        !name.isEmpty && name.unicodeScalars.allSatisfy { tokenScalars.contains($0) }
    }
}

private let tokenScalars = Set("!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ".unicodeScalars)

/// NSRegularExpression is immutable once made and documented safe to share
/// between threads.
struct UncheckedRegex: @unchecked Sendable {
    let regex: NSRegularExpression
    init(_ regex: NSRegularExpression) { self.regex = regex }
}

enum Matcher: Sendable {
    case pattern(SimplePattern)
    case regex(UncheckedRegex)

    enum Outcome {
        case match, miss, tooLong, timedOut
    }

    func match(_ url: RequestURL) -> Outcome {
        switch self {
        case .pattern(let pattern):
            return pattern.matches(url) ? .match : .miss
        case .regex(let wrapped):
            let text = url.matchText
            guard text.utf8.count <= RuleBook.regexInputLimit else { return .tooLong }
            // reportProgress has ICU call the block every so often while it
            // works, not only on a match, so the clock is read mid-match too.
            let clock = ContinuousClock()
            let deadline = clock.now + RuleBook.regexTimeBudget
            var outcome = Outcome.miss
            wrapped.regex.enumerateMatches(in: text, options: [.reportProgress], range: NSRange(text.startIndex..., in: text)) { result, _, stop in
                if result != nil {
                    outcome = .match
                    stop.pointee = true
                } else if clock.now > deadline {
                    outcome = .timedOut
                    stop.pointee = true
                }
            }
            return outcome
        }
    }
}

enum CompiledTarget: Equatable, Sendable {
    case local(port: Int)
    case remote(secure: Bool, host: String, port: Int)
    case passthrough
}

struct CompiledRule: Sendable {
    let index: Int
    let rule: Rule
    let matcher: Matcher
    /// The match in one written form, for telling imported rules apart.
    let matchKey: String
    let pacHosts: [HostPattern]
    let stripPrefix: String?
    let target: CompiledTarget
    let headers: [HTTPHeaderField]
}

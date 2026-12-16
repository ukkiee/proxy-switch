import Foundation

/// One rule as stored. Strings stay as written; `RuleBook` parses and checks
/// them once, and matching uses only what it checked.
public struct Rule: Equatable, Sendable {
    public var id: String
    /// Optional; `pxs unmap` can name a rule by it, so names are unique.
    public var name: String?
    /// Free text for the person reading the list; nothing matches or routes by
    /// it, so notes may repeat. Never blank: `RuleBook.normalizedNote`.
    public var note: String?
    public var enabled: Bool
    public var source: RuleSource
    public var match: RuleMatch
    public var target: RuleTarget
    /// Forward the browser's Host instead of the target's. Vite answers 403
    /// to a Host other than localhost, so off by default.
    public var keepHost: Bool
    /// Rewrite Origin and Referer to the target's origin. Off by default: a
    /// cross-origin API rule would get CORS answers for the wrong origin.
    public var rewriteOrigin: Bool
    /// Request headers set on the forwarded request, replacing any of the same name.
    public var headers: [HeaderSetting]
    /// Answer CORS for pages on the rule hosts and loopback: the engine
    /// answers their preflights and marks responses readable with cookies.
    /// Forward targets only; see `ResponsePlan`.
    public var cors: Bool
    /// Leave out conditional request headers and mark the response no-store,
    /// so the browser keeps nothing from the target once the rule is off.
    public var cacheOff: Bool
    /// Response headers set on what the target answers, replacing any of the same name.
    public var responseHeaders: [ResponseHeader]
    /// Leave Location and Set-Cookie as the target sent them. Off by default:
    /// a forward rule points a Location that names the target back at the
    /// site and fixes cookies the browser would drop (`AddressFix`).
    public var keepResponseAddresses: Bool
    /// Wait this long, in milliseconds, before asking the target or giving
    /// the forced answer. nil waits not at all. Forward targets only; at most
    /// `RuleBook.delayLimitMilliseconds`.
    public var delayMilliseconds: Int?
    /// The engine answers with this status and no body; the target is never
    /// asked. nil lets the target answer. Forward targets only, and only a
    /// status `RuleBook.forcedStatusProblem` lets through.
    public var forcedStatus: Int?
    /// The body of the forced answer, as UTF-8 text; nil answers with none.
    /// Only beside `forcedStatus`, and only what `RuleBook.forcedBodyProblem`
    /// lets through. Held in memory and sent as it is: the target is never asked.
    public var forcedBody: String?
    /// The group the rule belongs to, if any: a label `RuleGroups` switches
    /// rules by, all at once. Nothing matches or routes by it, and on/off stays
    /// with `enabled` alone.
    public var group: String?
    /// The request methods the rule takes; nil takes every method. A request
    /// with another method is not this rule's: the next rule is tried. A CORS
    /// preflight is matched by the method it asks about
    /// (`RuleBook.matchingMethod`). Never empty: `RuleProblem.Reason.methodsEmpty`.
    public var methods: Set<RuleMethod>?

    public init(
        id: String,
        name: String? = nil,
        note: String? = nil,
        enabled: Bool = true,
        source: RuleSource = .app,
        match: RuleMatch,
        target: RuleTarget,
        keepHost: Bool = false,
        rewriteOrigin: Bool = false,
        headers: [HeaderSetting] = [],
        cors: Bool = false,
        cacheOff: Bool = false,
        responseHeaders: [ResponseHeader] = [],
        keepResponseAddresses: Bool = false,
        delayMilliseconds: Int? = nil,
        forcedStatus: Int? = nil,
        forcedBody: String? = nil,
        group: String? = nil,
        methods: Set<RuleMethod>? = nil
    ) {
        self.id = id
        self.name = name
        self.note = note
        self.enabled = enabled
        self.source = source
        self.match = match
        self.target = target
        self.keepHost = keepHost
        self.rewriteOrigin = rewriteOrigin
        self.headers = headers
        self.cors = cors
        self.cacheOff = cacheOff
        self.responseHeaders = responseHeaders
        self.keepResponseAddresses = keepResponseAddresses
        self.delayMilliseconds = delayMilliseconds
        self.forcedStatus = forcedStatus
        self.forcedBody = forcedBody
        self.group = group
        self.methods = methods
    }
}

/// A method a rule may be limited to. CONNECT is left out: a tunnel is opened
/// for the rule hosts whatever the requests inside it are, and those are
/// matched one by one. TRACE is left out too: browsers never send it.
public enum RuleMethod: String, CaseIterable, Comparable, Sendable {
    case GET, HEAD, POST, PUT, PATCH, DELETE, OPTIONS

    /// In `allCases` order, the order every list of methods is written in.
    public static func < (lhs: RuleMethod, rhs: RuleMethod) -> Bool {
        order[lhs]! < order[rhs]!
    }

    private static let order = Dictionary(uniqueKeysWithValues: allCases.enumerated().map { ($1, $0) })

    /// Each word read without case, split at commas and trimmed: "post, Get"
    /// is GET and POST. Repeats count once. An empty word or one not in
    /// `allCases` is refused, named, before anything runs.
    public static func parse(_ words: [String]) -> Result<Set<RuleMethod>, MethodParseError> {
        var found = Set<RuleMethod>()
        for word in words {
            for piece in word.split(separator: ",", omittingEmptySubsequences: false) {
                let text = piece.trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { return .failure(.empty) }
                guard let method = RuleMethod(rawValue: text.uppercased()) else { return .failure(.notAllowed(text)) }
                found.insert(method)
            }
        }
        guard !found.isEmpty else { return .failure(.empty) }
        return .success(found)
    }

    /// "GET, POST": a set as people read it, in `allCases` order.
    public static func text(_ methods: Set<RuleMethod>) -> String {
        methods.sorted().map(\.rawValue).joined(separator: ", ")
    }
}

public enum MethodParseError: Error, Equatable, Sendable {
    /// No method at all, or an empty one between commas.
    case empty
    /// Not one of `RuleMethod.allCases`, as given.
    case notAllowed(String)
}

extension Rule {
    /// This rule as a new one: the whole value is copied and only what makes
    /// it a different rule is set, so a setting added to `Rule` later is
    /// copied too. `name` is not carried over: names are unique.
    public func copy(id: String, match: RuleMatch, name: String?, source: RuleSource) -> Rule {
        var copy = self
        copy.id = id
        copy.match = match
        copy.name = name
        copy.source = source
        return copy
    }
}

/// Who added the rule. The panel marks CLI rules ("CLI로 추가됨").
public enum RuleSource: String, Codable, Sendable, CaseIterable {
    case app, cli
}

public enum RuleMatch: Equatable, Sendable {
    /// A `SimplePattern`. `stripPath`: forward without the pattern's path,
    /// taken once off the front.
    case pattern(String, stripPath: Bool)
    /// Matched against the whole URL (`RequestURL.matchText`). `hosts` are the
    /// host patterns the PAC file sends here, since a regex names none it can
    /// be read for. `stripPrefix` is written out for the same reason.
    case regex(String, hosts: [String], stripPrefix: String?)

    /// The same kind of match on `text`: a pattern keeps its path stripping,
    /// a regex its hosts and prefix.
    public func replacingPattern(with text: String) -> RuleMatch {
        switch self {
        case .pattern(_, let stripPath): .pattern(text, stripPath: stripPath)
        case .regex(_, let hosts, let stripPrefix): .regex(text, hosts: hosts, stripPrefix: stripPrefix)
        }
    }
}

public enum RuleTarget: Equatable, Sendable {
    /// http://localhost:<port>, ws for a WebSocket request.
    case local(port: Int)
    /// An http or https origin with no path, such as "https://staging.example.com".
    case remote(String)
    /// The real server, unchanged. Placed above a broader rule to make an exception.
    case passthrough
}

public struct HeaderSetting: Equatable, Sendable {
    public var name: String
    /// nil when an export left values out. A rule holding one cannot be on.
    public var value: String?

    public init(name: String, value: String?) {
        self.name = name
        self.value = value
    }
}

/// A header set on the response the browser gets. Unlike a request header its
/// value goes to the browser anyway, so an export keeps it and it is never nil.
public struct ResponseHeader: Equatable, Sendable {
    public var name: String
    public var value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

/// The settings file, and the export file, which is the same format.
public struct ConfigFile: Equatable, Sendable {
    public static let currentVersion = 1
    public var rules: [Rule]
    public var language: LanguageChoice

    public init(rules: [Rule] = [], language: LanguageChoice = .system) {
        self.rules = rules
        self.language = language
    }

    /// The same settings with other rules: a rule edit keeps everything else.
    public func replacing(rules: [Rule]) -> ConfigFile {
        var copy = self
        copy.rules = rules
        return copy
    }
}

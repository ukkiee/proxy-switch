import Foundation
import ProxySwitchApplication
import ProxySwitchCore

/// How a request ended, in the groups the log screen tells apart at a glance.
public enum RequestOutcome: Equatable, Sendable {
    /// 1xx to 3xx: the client got an answer it can use.
    case success
    case clientError
    case serverError
    /// The engine named a failure, or the exchange ended without a status.
    case failed

    public init(status: Int?, failure: String?) {
        guard failure == nil, let status else {
            self = .failed
            return
        }
        switch status {
        case 500...: self = .serverError
        case 400..<500: self = .clientError
        default: self = .success
        }
    }

    public var isProblem: Bool { self != .success }
}

/// Where a request went, in the terms a person picks when writing a rule.
public enum RequestDestination: Equatable, Sendable {
    /// A rule sent it to this Mac: "localhost:3000".
    case local(String)
    /// A rule sent it to another server: its host, with the port when there is one.
    case remote(String)
    /// A passthrough rule kept it on the real server.
    case realServer
    /// No rule matched; it went to the real server.
    case unrouted
    /// A rule's forced status: the engine answered and nothing was sent.
    case forced
    /// As `forced`, with the rule's set body.
    case forcedBody
    /// A CORS preflight the engine answered for a rule.
    case preflight
    /// The engine refused it; it was never relayed.
    case refused

    /// `kind` and `target` as the engine writes them (`RequestRecord`); a test
    /// holds the kinds named here against the engine's.
    public init(kind: String?, target: String?) {
        switch kind {
        case "passthrough": self = .realServer
        case "noMatch": self = .unrouted
        case "refused", "undecidable": self = .refused
        case "preflight": self = .preflight
        case RequestLog.forcedKind: self = .forced
        case RequestLog.forcedBodyKind: self = .forcedBody
        default:
            guard let target, let parts = URLComponents(string: target), let host = parts.host.map(RequestLog.unbracketed), !host.isEmpty else {
                self = kind == "forward" ? .remote(target ?? "-") : .unrouted
                return
            }
            let shown = RequestLog.hostWithPort(host, parts.port)
            self = RequestLog.loopbackHosts.contains(host.lowercased()) ? .local(shown) : .remote(shown)
        }
    }

    /// Whether a rule decided where it went.
    public var followedRule: Bool {
        switch self {
        case .unrouted, .refused: false
        case .local, .remote, .realServer, .forced, .forcedBody, .preflight: true
        }
    }

    /// Whether the request waited its rule's delay: the engine waits before a
    /// target and before a rule's own answer, not before a preflight it
    /// answers or a request it refuses.
    var waitedForDelay: Bool {
        switch self {
        case .local, .remote, .realServer, .forced, .forcedBody: true
        case .unrouted, .preflight, .refused: false
        }
    }
}

/// The rule a request matched, as the person knows it.
public enum RequestRuleLabel: Equatable, Sendable {
    case none
    /// The rule's name, or its pattern when it has none.
    case rule(String)
    /// The id is in no current rule; carries the name the engine wrote down, if any.
    case deleted(String?)

    /// `id` and `recordedName` from the record; the rule is looked up by id in
    /// `rules`, so a renamed rule shows its name now.
    public init(id: String?, recordedName: String?, rules: [Rule]) {
        guard let id else {
            self = .none
            return
        }
        guard let rule = rules.first(where: { $0.id == id }) else {
            self = .deleted(recordedName)
            return
        }
        if let name = rule.name, !name.isEmpty {
            self = .rule(name)
            return
        }
        switch rule.match {
        case .pattern(let text, _): self = .rule(text)
        case .regex(let source, _, _): self = .rule(source)
        }
    }
}

/// One line of the request log screen.
public struct RequestRow: Identifiable, Equatable, Sendable {
    /// The engine's sequence number, which stays with the record across
    /// fetches; a record without one falls back to its place in the fetch.
    public let id: Int
    public let time: String
    public let method: String
    /// The GraphQL operation name, when the engine read one.
    public let graphQL: String?
    /// The whole URL as recorded: no query, which the engine never keeps.
    public let url: String
    /// Host, with the port when there is one.
    public let host: String
    /// "/" when the URL has none.
    public let path: String
    public let outcome: RequestOutcome
    /// The status code, or that it failed.
    public let status: String
    /// Why it failed, in words (`Copy.logFailure`); nil when it did not.
    public let reason: String?
    public let destination: RequestDestination
    /// The origin it was sent to, as recorded; nil when nothing was sent.
    public let target: String?
    public let rule: RequestRuleLabel
    /// The id the engine recorded, also for a rule deleted since.
    public let ruleID: String?
    /// The matched rule's delay, as a phrase, when it has one.
    public let delay: String?
    /// What the rule did to the request and response bodies (`Copy.logBodies`); nil when nothing.
    public let bodies: String?
    public let duration: String
    /// The time beyond the rule's own delay: what `slow` and the slowest
    /// order go by. nil when the engine recorded no time.
    public let excessMilliseconds: Int?
    /// Slower than `RequestLog.slowMilliseconds` beyond the rule's own delay.
    public let slow: Bool

    public var accessibilityLabel: String { Copy.logRowAccessibility(self) }

    /// The add form's pattern for a request no rule took: its host, with the
    /// port when there was one. No path and no scheme: a rule usually means
    /// the whole site, and one request's first path segment rarely marks
    /// the part a person wants routed; the form narrows it in one edit.
    /// With its path when the request has a GraphQL name, which the form gets
    /// too: a rule with names reads the bodies of every request on its
    /// pattern, so it should be on the GraphQL address alone.
    /// nil when a rule took the request.
    public var newRulePattern: String? {
        guard ruleID == nil, !destination.followedRule, !host.isEmpty, !path.isEmpty else { return nil }
        return graphQL == nil ? host : host + path
    }
}

/// The log screen's outcome filter, one part of `RequestQuery`.
public enum RequestFilter: CaseIterable, Equatable, Sendable {
    case all
    /// Failed, 4xx and 5xx.
    case problems
    /// A rule decided where it went.
    case followedRule

    public func includes(_ row: RequestRow) -> Bool {
        switch self {
        case .all: true
        case .problems: row.outcome.isProblem
        case .followedRule: row.destination.followedRule
        }
    }

    public func rows(_ rows: [RequestRow]) -> [RequestRow] {
        rows.filter(includes)
    }
}

public enum RequestLog {
    /// `RequestRecord.Kind.forced` as the engine writes it; a test holds the two together.
    public static let forcedKind = "forced"
    /// `RequestRecord.Kind.forcedBody` as the engine writes it; a test holds the two together.
    public static let forcedBodyKind = "forcedBody"
    /// A request this much slower than its rule's delay is marked slow.
    public static let slowMilliseconds = 1000
    static let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "::1"]

    /// The engine's records (oldest first), newest first for the screen.
    /// A record missing its url is left out rather than shown half empty.
    /// `rules`: every rule the engine may have matched, to name them as they are now.
    public static func rows(_ records: JSONValue, rules: [Rule], timeZone: TimeZone) -> [RequestRow] {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.timeZone = timeZone
        clock.dateFormat = "HH:mm:ss"
        let list = records.array ?? []
        var rows: [RequestRow] = []
        for (index, record) in list.enumerated() {
            // The engine's own answers are the reach check's probes, not the person's requests.
            guard let url = record["url"]?.string, record["kind"]?.string != "engine" else { continue }
            let stamp = record["time"]?.string
            let date = stamp.flatMap { parser.date(from: $0) ?? plain.date(from: $0) }
            let status = record["status"]?.int
            let failure = record["failure"]?.string
            let ruleID = record["rule"]?["id"]?.string
            let matched = ruleID.flatMap { id in rules.first { $0.id == id } }
            let destination = RequestDestination(kind: record["kind"]?.string, target: record["target"]?.string)
            let delay = destination.waitedForDelay ? matched?.delayMilliseconds : nil
            let milliseconds = record["durationMilliseconds"]?.int
            let excess = milliseconds.map { $0 - (delay ?? 0) }
            let (host, path) = split(url)
            rows.append(RequestRow(
                id: record["sequence"]?.int ?? index, time: date.map { clock.string(from: $0) } ?? "-", method: record["method"]?.string ?? "",
                graphQL: record["graphqlOperation"]?.string, url: url, host: host, path: path,
                outcome: RequestOutcome(status: status, failure: failure),
                status: failure == nil ? status.map(String.init) ?? "-" : Copy.logFailed,
                reason: failure.map(Copy.logFailure),
                destination: destination,
                target: record["target"]?.string,
                rule: RequestRuleLabel(id: ruleID, recordedName: record["rule"]?["name"]?.string, rules: rules),
                ruleID: ruleID,
                delay: delay.map(Copy.delayPhrase),
                bodies: Copy.logBodies(requestReplaced: record["requestBodyReplaced"]?.bool == true,
                                       responseReplaced: record["responseBodyReplaced"]?.bool == true,
                                       responseNotReplaced: record["responseBodyReplaced"]?.bool == false
                                           ? record["responseBodyNotReplacedStatus"]?.int : nil),
                duration: milliseconds.map(Copy.logDuration) ?? "-",
                excessMilliseconds: excess,
                slow: excess.map { $0 >= slowMilliseconds } ?? false))
        }
        return rows.reversed()
    }

    /// Host (with its port) and path; a URL that does not parse is all host.
    static func split(_ url: String) -> (host: String, path: String) {
        guard let parts = URLComponents(string: url), let host = parts.host.map(unbracketed), !host.isEmpty else { return (url, "") }
        let path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        return (hostWithPort(host, parts.port), path)
    }

    /// Foundation hands an IPv6 host back with or without its brackets.
    static func unbracketed(_ host: String) -> String {
        host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
    }

    /// An IPv6 host goes back in brackets so its port reads apart.
    static func hostWithPort(_ host: String, _ port: Int?) -> String {
        let bracketed = host.contains(":") ? "[\(host)]" : host
        return port.map { "\(bracketed):\($0)" } ?? bracketed
    }
}

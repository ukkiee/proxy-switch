import Foundation
import ProxySwitchApplication
import ProxySwitchCore

/// Whether a rule's target answered while the panel was open.
public enum ReachDot: Equatable, Sendable {
    /// Passthrough, or a rule that answers here: there is no target of ours to show.
    case none
    case unknown
    case up
    case down
}

public struct RuleRow: Identifiable, Equatable, Sendable {
    public let id: String
    /// Shown above the pattern when there is one.
    public let note: String?
    public let pattern: String
    public let isRegex: Bool
    public let target: String
    /// The only methods the rule takes, as `RuleMethod.text` writes them;
    /// nil for every method. Shown ahead of the target, so two rules on one
    /// pattern read apart.
    public let methods: String?
    /// `methods` as the row shows them: three or more cut to the first and a count (`Copy.methodsShort`).
    public let methodsShown: String?
    /// `methods` where even that leaves too little room (`Copy.methodsShortest`).
    public let methodsShortest: String?
    /// The only GraphQL names the rule takes, all of them; nil for every request.
    public let graphQL: String?
    /// `graphQL` as the row shows it, after the methods: the first and a count (`Copy.graphQLShort`).
    public let graphQLShown: String?
    /// What the row keeps of the target however narrow it gets: the port of a
    /// local target, the last two labels (and port) of a remote host.
    public let targetTail: String
    /// What the rule changes about the answer itself (delay, forced status,
    /// replaced body), shown after the target: such a rule gives no real
    /// answer, easily forgotten.
    public let response: String?
    /// `response` as the row shows it, in the short words of `Copy.forcedStatusShort`.
    public let responseShown: String?
    /// Set when the rule answers here without asking the target: the row then
    /// shows no target and no dot, and the status outlasts every word beside it.
    public let forcedStatus: Int?
    public let enabled: Bool
    public let isCLI: Bool
    /// Shown beside the pattern, so rules on one site in two groups read apart.
    public let group: String?
    public let reach: ReachDot
    /// When the rule last took a request and how many, or that it has taken
    /// none: only for an enabled rule while routing is on. In full, as
    /// VoiceOver reads it; the row shows `activityShort` or `activityTime`.
    public let activity: String?
    public let activityShort: String?
    /// `activityShort` without the count, for a row with no room for it.
    public let activityTime: String?
    /// Shown ahead of its save: the Controller has not answered yet.
    public let saving: Bool

    /// The target, then what the rule makes of the answer (a forced status, a
    /// delay); a rule that answers here has no target to name.
    public var targetLine: String {
        [forcedStatus == nil ? target : nil, response].compactMap(\.self).joined(separator: " · ")
    }

    /// The pattern as the row's accessibility names read it: after its
    /// methods, as a request line is written, and its GraphQL names, so two
    /// rules on one pattern have two names.
    public var spokenPattern: String {
        [methods, graphQL, pattern].compactMap(\.self).joined(separator: " ")
    }
}

/// The Controller's counts as last read, with when: the row's "3 min ago" is
/// worked out from that moment and does not tick on its own.
public struct RuleHitsSeen: Equatable, Sendable {
    public let hits: [String: RuleHit]
    public let readAt: Date

    public init(hits: [String: RuleHit], readAt: Date) {
        self.hits = hits
        self.readAt = readAt
    }
}

public enum RuleRows {
    /// `answers` is keyed by `TargetProbe.key`; a target not asked yet is unknown.
    /// `saving`: a rule on its way to the Controller, shown in the place it
    /// will take (its old row when it replaces a rule, `RuleBook.position` when new).
    /// `removing`: a rule being deleted, already out of the list.
    /// `hits`: nil while routing is not on or nothing has been read.
    public static func rows(_ rules: [Rule], saving: Rule? = nil, removing: String? = nil, answers: [String: Bool],
                            hits: RuleHitsSeen? = nil) -> [RuleRow] {
        var shown = rules.filter { $0.id != removing }
        if let saving {
            if let index = shown.firstIndex(where: { $0.id == saving.id }) { shown[index] = saving } else { shown = RuleBook.adding(saving, to: shown) }
        }
        return shown.map { rule in
            let reach: ReachDot
            if let key = TargetProbe.key(rule) {
                reach = answers[key].map { $0 ? .up : .down } ?? .unknown
            } else {
                reach = .none
            }
            let (pattern, isRegex): (String, Bool) = switch rule.match {
            case .pattern(let text, _): (text, false)
            case .regex(let source, _, _): (source, true)
            }
            let seen = rule.enabled ? hits : nil
            func response(short: Bool) -> String? {
                Copy.ruleRowResponse(delayMilliseconds: rule.delayMilliseconds, forcedStatus: rule.forcedStatus,
                                     replacesResponseBody: rule.replaceResponseBody != nil, short: short)
            }
            return RuleRow(id: rule.id, note: rule.note, pattern: pattern, isRegex: isRegex, target: targetText(rule.target),
                           methods: rule.methods.map(RuleMethod.text), methodsShown: rule.methods.map(Copy.methodsShort),
                           methodsShortest: rule.methods.map(Copy.methodsShortest),
                           graphQL: rule.graphQLOperations.map(GraphQLOperation.text), graphQLShown: rule.graphQLOperations.map(Copy.graphQLShort),
                           targetTail: targetTail(rule.target),
                           response: response(short: false), responseShown: response(short: true), forcedStatus: rule.forcedStatus,
                           enabled: rule.enabled,
                           isCLI: rule.source == .cli, group: rule.group, reach: reach,
                           activity: seen.map { Copy.ruleActivity($0.hits[rule.id], now: $0.readAt) },
                           activityShort: seen.map { Copy.ruleActivityShort($0.hits[rule.id], now: $0.readAt) },
                           activityTime: seen.map { Copy.ruleActivityTime($0.hits[rule.id], now: $0.readAt) },
                           saving: rule.id == saving?.id)
        }
    }

    /// The pattern or regex after the rule's methods and GraphQL names, as `RuleRow.spokenPattern` reads it.
    public static func matchText(_ rule: Rule) -> String {
        let pattern = switch rule.match {
        case .pattern(let text, _): text
        case .regex(let source, _, _): source
        }
        return [rule.methods.map(RuleMethod.text), rule.graphQLOperations.map(GraphQLOperation.text), pattern].compactMap(\.self).joined(separator: " ")
    }

    /// The end of `targetText` the row never cuts: ":3000", "acme.test",
    /// "example.com:8443", or the whole text when it is short anyway.
    public static func targetTail(_ target: RuleTarget) -> String {
        switch target {
        case .local(let port):
            return ":\(port)"
        case .remote(let origin):
            guard let parts = URLComponents(string: origin), let host = parts.host else { return origin }
            let labels = host.split(separator: ".")
            let end = labels.count > 2 ? labels.suffix(2).joined(separator: ".") : host
            return end + (parts.port.map { ":\($0)" } ?? "")
        case .passthrough:
            return Copy.passthroughTarget
        }
    }

    public static func targetText(_ target: RuleTarget) -> String {
        switch target {
        case .local(let port): "localhost:\(port)"
        case .remote(let origin): origin
        case .passthrough: Copy.passthroughTarget
        }
    }
}

/// The address the panel asks to see whether a target is up.
public enum TargetProbe {
    public static let timeout = Duration.seconds(2)
    /// How often the dots are refreshed while the panel stays open.
    public static let interval = Duration.seconds(5)

    public static func key(_ target: RuleTarget) -> String? {
        switch target {
        case .local(let port): "http://localhost:\(port)/"
        case .remote(let origin): origin.hasSuffix("/") ? origin : origin + "/"
        case .passthrough: nil
        }
    }

    /// As `key` of its target; nil for a rule that answers here, which never
    /// asks the target, so whether that is up changes nothing.
    public static func key(_ rule: Rule) -> String? { rule.forcedStatus == nil ? key(rule.target) : nil }

    /// Each target once, in the order the rules name them.
    public static func targets(_ rules: [Rule]) -> [String] {
        var seen = Set<String>()
        return rules.compactMap { key($0) }.filter { seen.insert($0).inserted }
    }

    /// Any HTTP answer, an error page included, means something listens.
    public static func answered(_ result: Result<HTTPReply, HTTPFailure>) -> Bool {
        if case .success = result { return true }
        return false
    }
}

/// Local servers that did not answer the last target check. The panel
/// checks every target while it is open; once it closes, only the servers
/// found down are checked on, until they answer.
public struct LocalTargetWatch: Equatable, Sendable {
    private var answers: [String: Bool] = [:]

    public init() {}

    /// A whole check. `answers`: keyed by `TargetProbe.key`.
    public mutating func record(answers: [String: Bool]) {
        self.answers = answers
    }

    /// Newer answers for some targets; the others stand.
    public mutating func update(answers: [String: Bool]) {
        self.answers.merge(answers) { _, newer in newer }
    }

    /// Only the enabled local targets of `rules` count, as they are now:
    /// a rule switched off since the check no longer has a server to miss.
    public func down(rules: [Rule]) -> [String] {
        missing(rules).map(\.name)
    }

    /// The `TargetProbe.key` of each server in `down(rules:)`.
    public func downKeys(rules: [Rule]) -> [String] {
        missing(rules).map(\.key)
    }

    private func missing(_ rules: [Rule]) -> [(name: String, key: String)] {
        var seen = Set<String>()
        return rules.filter(\.enabled).compactMap { rule in
            guard case .local(let port) = rule.target, let key = TargetProbe.key(rule), answers[key] == false,
                  seen.insert(key).inserted else { return nil }
            return ("localhost:\(port)", key)
        }
    }
}

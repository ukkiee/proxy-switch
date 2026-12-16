import Foundation
import ProxySwitchCore

/// What `map` asks for, before it becomes a rule.
public struct MapRequest: Equatable, Sendable {
    public var pattern: String
    public var target: String
    public var name: String?
    /// Stored as `RuleBook.normalizedNote` gives it back.
    public var note: String?
    public var regex: Bool = false
    /// Regex rules: the hosts the PAC file sends to the engine.
    public var hosts: [String] = []
    /// Pattern rules: forward without the pattern's path.
    public var strip: Bool = false
    /// Regex rules: the path prefix to take off.
    public var stripPrefix: String?
    public var keepHost: Bool = false
    public var rewriteOrigin: Bool = false
    public var headers: [HeaderSetting] = []
    public var cors: Bool = false
    public var cacheOff: Bool = false
    public var responseHeaders: [ResponseHeader] = []
    public var keepResponseAddresses: Bool = false
    public var delayMilliseconds: Int?
    public var forcedStatus: Int?

    public init(pattern: String, target: String) {
        self.pattern = pattern
        self.target = target
    }
}

public enum MapOutcome: String, Codable, Sendable {
    case added
    /// A rule with the same --name was replaced in place, keeping its id.
    case replaced
    /// The same rule was already there; it is switched on.
    case alreadyPresent
}

/// Rule list edits, as pure functions over the settings, so every path that
/// changes rules (socket, tests) shares one set of checks.
public enum RuleEdits {
    /// "3000" or "localhost:3000" is a local port; an http(s) URL is a remote
    /// origin; "passthrough" keeps the real server.
    public static func target(_ text: String) throws(ControlError) -> RuleTarget {
        if text == "passthrough" { return .passthrough }
        if let port = Int(text) { return .local(port: port) }
        for prefix in ["localhost:", "http://localhost:"] where text.hasPrefix(prefix) {
            if let port = Int(text.dropFirst(prefix.count)) { return .local(port: port) }
        }
        if text.hasPrefix("http://") || text.hasPrefix("https://") { return .remote(text) }
        throw ControlError(.usage, "target must be a port, localhost:<port>, an http(s) origin or passthrough", detail: .string(text))
    }

    public static func rule(from request: MapRequest, id: String) throws(ControlError) -> Rule {
        let match: RuleMatch
        if request.regex {
            guard !request.strip else { throw ControlError(.usage, "--strip is for patterns; a regex rule takes --strip-prefix") }
            match = .regex(request.pattern, hosts: request.hosts, stripPrefix: request.stripPrefix)
        } else {
            guard request.hosts.isEmpty, request.stripPrefix == nil else {
                throw ControlError(.usage, "--host and --strip-prefix need --regex")
            }
            match = .pattern(request.pattern, stripPath: request.strip)
        }
        let rule = Rule(id: id, name: request.name, note: RuleBook.normalizedNote(request.note), enabled: true, source: .cli,
                        match: match, target: try target(request.target),
                        keepHost: request.keepHost, rewriteOrigin: request.rewriteOrigin, headers: request.headers,
                        cors: request.cors, cacheOff: request.cacheOff, responseHeaders: request.responseHeaders,
                        keepResponseAddresses: request.keepResponseAddresses,
                        delayMilliseconds: request.delayMilliseconds, forcedStatus: request.forcedStatus)
        let problems = RuleBook.problems(in: ConfigFile(rules: [rule]))
        guard problems.isEmpty else {
            throw ControlError(.invalidRule, "the rule does not pass the checks", detail: .array(problems.map { .string(describe($0.reason)) }))
        }
        return rule
    }

    /// Adds the rule and switches it on. The same --name replaces that rule;
    /// another rule on the same match with a different target or options is a
    /// conflict. "Same" and "conflict" are the import's own judgments, which
    /// leave the note out: a rule already there takes the note given here,
    /// and keeps its own when none is.
    public static func map(_ request: MapRequest, into config: ConfigFile, newID: () -> String) throws(ControlError) -> (ConfigFile, Rule, MapOutcome) {
        var rules = config.rules
        var replacedIndex: Int?
        var id = newID()
        if let name = request.name, let index = rules.firstIndex(where: { $0.name == name }) {
            let again = try rule(from: request, id: rules[index].id)
            if let plan = try? ImportPlan.make(importing: ConfigFile(rules: [again]).encoded(), into: [rules[index]], mode: .append, newID: newID),
               !plan.duplicates.isEmpty {
                rules[index].enabled = true
                if let note = again.note { rules[index].note = note }
                return (ConfigFile(rules: rules), rules[index], .alreadyPresent)
            }
            id = rules[index].id
            rules.remove(at: index)
            replacedIndex = index
        }
        let rule = try rule(from: request, id: id)

        for (index, existing) in rules.enumerated() {
            let plan: ImportPlan
            do {
                plan = try ImportPlan.make(importing: ConfigFile(rules: [rule]).encoded(), into: [existing], mode: .append, newID: newID)
            } catch {
                throw ControlError(.invalidRule, "the rule does not pass the checks")
            }
            if !plan.duplicates.isEmpty, replacedIndex == nil || existing.name == rule.name {
                rules[index].enabled = true
                if let note = rule.note { rules[index].note = note }
                return (ConfigFile(rules: rules), rules[index], .alreadyPresent)
            }
            if let conflict = plan.conflicts.first {
                throw ControlError(.ruleConflict, conflict.reason == .nameTaken ? "another rule has this name" : "another rule has this pattern with a different target or options",
                                   detail: .object(["existing": summary(existing)]))
            }
        }
        if let replacedIndex {
            rules.insert(rule, at: replacedIndex)
            return (ConfigFile(rules: rules), rule, .replaced)
        }
        rules.append(rule)
        return (ConfigFile(rules: rules), rule, .added)
    }

    /// The one rule `reference` names: an id, a name, or a pattern written
    /// in any form that reads the same.
    public static func find(_ reference: String, in rules: [Rule]) throws(ControlError) -> Int {
        if let index = rules.firstIndex(where: { $0.id == reference }) { return index }
        if let index = rules.firstIndex(where: { $0.name == reference }) { return index }
        let wanted = (try? SimplePattern(parsing: reference))?.text
        let hits = rules.indices.filter { index in
            switch rules[index].match {
            case .pattern(let text, _):
                guard let wanted, let parsed = try? SimplePattern(parsing: text) else { return false }
                return parsed.text == wanted
            case .regex(let source, _, _):
                return source == reference
            }
        }
        switch hits.count {
        case 0: throw ControlError(.notFound, "no rule has this id, name or pattern", detail: .string(reference))
        case 1: return hits[0]
        default:
            throw ControlError(.ambiguousRule, "several rules have this pattern; name one by id or name",
                               detail: .array(hits.map { summary(rules[$0]) }))
        }
    }

    public static func summary(_ rule: Rule) -> JSONValue {
        var object: [String: JSONValue] = ["id": .string(rule.id), "match": .string(matchText(rule.match)), "target": .string(targetText(rule.target)),
                                           "enabled": .bool(rule.enabled), "source": .string(rule.source.rawValue)]
        if let name = rule.name { object["name"] = .string(name) }
        if let note = rule.note { object["note"] = .string(note) }
        return .object(object)
    }

    public static func matchText(_ match: RuleMatch) -> String {
        switch match {
        case .pattern(let text, _): text
        case .regex(let source, _, _): "regex " + source
        }
    }

    public static func targetText(_ target: RuleTarget) -> String {
        switch target {
        case .local(let port): "localhost:\(port)"
        case .remote(let url): url
        case .passthrough: "passthrough"
        }
    }

    public static func describe(_ reason: RuleProblem.Reason) -> String {
        String(describing: reason)
    }
}

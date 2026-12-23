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
    public var forcedBody: String?
    /// Stored as `RuleGroups.normalizedName` gives it back.
    public var group: String?
    /// nil takes every method (`Rule.methods`).
    public var methods: Set<RuleMethod>?
    /// nil takes every request (`Rule.graphQLOperations`).
    public var graphQLOperations: Set<String>?
    public var dropHeaders: [String] = []
    public var dropResponseHeaders: [String] = []
    public var cookies: [CookieSetting] = []
    public var dropCookies: [String] = []
    /// Set-Cookie values, one line each (`Rule.responseCookies`).
    public var responseCookies: [String] = []
    public var dropResponseCookies: [String] = []
    public var replaceRequestBody: String?
    public var replaceResponseBody: String?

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
                        delayMilliseconds: request.delayMilliseconds, forcedStatus: request.forcedStatus, forcedBody: request.forcedBody,
                        group: request.group.map(RuleGroups.normalizedName), methods: request.methods,
                        graphQLOperations: request.graphQLOperations, dropHeaders: request.dropHeaders, dropResponseHeaders: request.dropResponseHeaders,
                        cookies: request.cookies, dropCookies: request.dropCookies,
                        responseCookies: request.responseCookies, dropResponseCookies: request.dropResponseCookies,
                        replaceRequestBody: request.replaceRequestBody.map { RequestBodySetting(text: $0) },
                        replaceResponseBody: request.replaceResponseBody)
        let problems = RuleBook.problems(in: ConfigFile(rules: [rule]))
        guard problems.isEmpty else {
            let refused = problems.contains { $0.reason == .responseOptionsOnPassthrough }
                ? passthroughOptionsRefused(rule, given: (request.cors, request.cacheOff, request.keepResponseAddresses)) : nil
            throw ControlError(.invalidRule, refused ?? "the rule does not pass the checks", detail: .array(problems.map { .string(describe($0.reason)) }))
        }
        return rule
    }

    /// What to give instead, for the options Core refuses on a passthrough
    /// rule as one reason (`responseOptionsOnPassthrough`). `given`: the
    /// options this command turns on. One it does not came with the rule, so
    /// leaving it out is no help: it takes the flag that turns it off, as one
    /// `before`, the rule as saved, already had. `clearsStatus`: the command
    /// takes the status off, so the way out is not to give one.
    static func passthroughOptionsRefused(_ rule: Rule, before: Rule? = nil, given: (cors: Bool, cacheOff: Bool, keepAddresses: Bool),
                                          clearsStatus: Bool = false) -> String {
        func off(_ flag: String, _ given: Bool, _ had: Bool?) -> String {
            guard given else { return "add --no-\(flag)" }
            return had == true ? "give --no-\(flag) instead of --\(flag)" : "leave out --\(flag)"
        }
        var parts: [String] = []
        if rule.cors, rule.forcedStatus == nil {
            let without = off("cors", given.cors, before?.cors)
            // A replaced response body cannot stand beside a status.
            let withStatus = clearsStatus || rule.replaceResponseBody != nil ? "" : "add --status CODE or "
            parts.append("takes CORS only with a forced status (\(withStatus)\(without))")
        }
        if rule.cacheOff { parts.append("cannot turn caching off (\(off("cache-off", given.cacheOff, before?.cacheOff)))") }
        if rule.keepResponseAddresses {
            parts.append("has no target whose addresses to keep (\(off("keep-addresses", given.keepAddresses, before?.keepResponseAddresses)))")
        }
        return "a passthrough rule " + parts.joined(separator: ", ")
    }

    /// Adds the rule and switches it on. The same --name replaces that rule;
    /// another rule on the same match with a different target or options is a
    /// conflict. "Same" and "conflict" are the import's own judgments, which
    /// leave the note out: a rule already there takes the note given here,
    /// and keeps its own when none is. Rules in different groups may share a
    /// match, but not while one in another group is on: that one would take
    /// the requests, so the result is refused rather than reported as added.
    public static func map(_ request: MapRequest, into config: ConfigFile, newID: () -> String) throws(ControlError) -> (ConfigFile, Rule, MapOutcome) {
        let placed = try place(request, into: config, newID: newID)
        let blocking = RuleGroups.onInOtherGroups(sameMatchAs: placed.1, in: placed.0.rules)
        guard blocking.isEmpty else {
            throw ControlError(.ruleConflict, onInOtherGroupMessage(blocking, wanted: placed.1.group, in: config.rules),
                               detail: .object(["existing": .array(blocking.map(summary))]))
        }
        return placed
    }

    /// How to clear the way: switch groups when the wanted group already has
    /// rules to switch to, else turn the other group off; a rule in no group
    /// is turned off by itself.
    static func onInOtherGroupMessage(_ blocking: [Rule], wanted: String?, in rules: [Rule]) -> String {
        var steps: [String] = []
        if let wanted, rules.contains(where: { $0.group == wanted }) { steps.append("pxs group use \(shellWord(wanted))") }
        var seen = Set<String>()
        for rule in blocking {
            if let group = rule.group {
                if seen.insert(group).inserted { steps.append("pxs group off \(shellWord(group))") }
            } else {
                steps.append("pxs rules disable \(rule.id)")
            }
        }
        return "a rule in another group is on for this pattern and would take its requests; first run " + steps.joined(separator: " or ")
    }

    /// A word a shell reads back as `text`: quoted when it holds more than
    /// letters, digits and "-_.".
    static func shellWord(_ text: String) -> String {
        let plain = text.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0) }
        return plain ? text : "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func place(_ request: MapRequest, into config: ConfigFile, newID: () -> String) throws(ControlError) -> (ConfigFile, Rule, MapOutcome) {
        var rules = config.rules
        var replacedIndex: Int?
        var id = newID()
        if let name = request.name, let index = rules.firstIndex(where: { $0.name == name }) {
            let again = try rule(from: request, id: rules[index].id)
            if let plan = try? ImportPlan.make(importing: ConfigFile(rules: [again]).encoded(), into: [rules[index]], mode: .append, newID: newID),
               !plan.duplicates.isEmpty {
                rules[index].enabled = true
                if let note = again.note { rules[index].note = note }
                return (config.replacing(rules: rules), rules[index], .alreadyPresent)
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
            if !plan.duplicates.isEmpty {
                // The named rule would become a second one on this match, which no request reaches.
                guard replacedIndex == nil else {
                    throw ControlError(.ruleConflict, "another rule already has this pattern, target and options", detail: .object(["existing": summary(existing)]))
                }
                rules[index].enabled = true
                if let note = rule.note { rules[index].note = note }
                return (config.replacing(rules: rules), rules[index], .alreadyPresent)
            }
            if let conflict = plan.conflicts.first {
                throw ControlError(.ruleConflict, conflict.reason == .nameTaken ? "another rule has this name" : "another rule has this pattern with a different target or options",
                                   detail: .object(["existing": summary(existing)]))
            }
        }
        if let replacedIndex {
            // Its own place, or higher when a rule there would now take its requests first.
            rules.insert(rule, at: min(replacedIndex, RuleBook.position(of: rule, in: rules)))
            return (config.replacing(rules: rules), rule, .replaced)
        }
        return (config.replacing(rules: RuleBook.adding(rule, to: rules)), rule, .added)
    }

    /// `pxs rules copy`: the rule `reference` names, copied whole onto
    /// `pattern` (a regex rule's: another regex) and added where `RuleBook.position` puts a new
    /// rule, on or off as the original is. Only a rule in the settings file is found, as
    /// for every other edit: project rules live in their own file. A copy on
    /// the match of a rule in its group is a conflict: one of the two would
    /// never be reached; on the same match with methods or GraphQL names that
    /// share none (`methods` and `graphQLOperations`, else the original's) it is not. Another group's rule on
    /// that match is judged as `map` judges it.
    public static func copy(_ reference: String, pattern: String, name: String?, methods: Set<RuleMethod>? = nil, graphQLOperations: Set<String>? = nil,
                            into config: ConfigFile, newID: () -> String) throws(ControlError) -> (ConfigFile, Rule) {
        let rules = config.rules
        let original = rules[try find(reference, in: rules)]
        var copy = original.copy(id: newID(), match: original.match.replacingPattern(with: pattern), name: name, source: .cli)
        if let methods { copy.methods = methods }
        if let graphQLOperations { copy.graphQLOperations = graphQLOperations }
        let problems = RuleBook.problems(in: ConfigFile(rules: [copy]))
        guard problems.isEmpty else {
            throw ControlError(.invalidRule, "the rule does not pass the checks", detail: .array(problems.map { .string(describe($0.reason)) }))
        }
        if let clash = rules.first(where: { $0.group == copy.group && RuleBook.sameMatch($0, copy) }) {
            throw ControlError(.ruleConflict, "another rule has this pattern and \(sharedText(copy)); give the copy another pattern, other methods or other GraphQL names",
                               detail: .object(["existing": summary(clash)]))
        }
        if let name, let holder = rules.first(where: { $0.name == name }) {
            throw ControlError(.ruleConflict, "another rule has this name", detail: .object(["existing": summary(holder)]))
        }
        if copy.enabled { try checkOtherGroups(copy, in: rules) }
        return (config.replacing(rules: RuleBook.adding(copy, to: rules)), copy)
    }

    /// What two rules on one match have in common when they clash (`RuleBook.sameMatch`).
    private static func sharedText(_ rule: Rule) -> String {
        rule.graphQLOperations == nil ? "one of these methods" : "one of these methods and GraphQL names"
    }

    /// `rule`, edited in place in `rules`, against every other rule as
    /// `copy` judges a copy: no rule in its group on its match with a method
    /// and a GraphQL name in common, and, while it is on, none on in another group.
    public static func checkClash(_ rule: Rule, in rules: [Rule]) throws(ControlError) {
        let found = clash(rule, in: rules)
        switch found {
        case nil: return
        case .sameGroup(let holder)?:
            throw ControlError(.ruleConflict, "another rule has this pattern and \(sharedText(rule))", detail: .object(["existing": summary(holder)]),
                               matchClash: found)
        case .otherGroups(let blocking)?:
            throw ControlError(.ruleConflict, onInOtherGroupMessage(blocking, wanted: rule.group, in: rules),
                               detail: .object(["existing": .array(blocking.map(summary))]), matchClash: found)
        }
    }

    /// Whether an edit is held to `checkClash`: its methods, GraphQL names or
    /// group are not those of a rule in `before`, the ones the person knew it
    /// as. A new pattern counts only with `isSwitched`, the switch set
    /// elsewhere since the edit was opened: neither side saw it beside the
    /// rules it now meets.
    package static func holdsToClash(_ rule: Rule, from before: [Rule], isSwitched: Bool) -> Bool {
        before.contains {
            $0.methods != rule.methods || $0.graphQLOperations != rule.graphQLOperations || $0.group != rule.group || (isSwitched && $0.match != rule.match)
        }
    }

    /// Why `checkClash` refuses `rule`, for a caller that words it itself
    /// (the panel's form); nil when it would not.
    public static func clash(_ rule: Rule, in rules: [Rule]) -> MatchClash? {
        if let holder = rules.first(where: { $0.id != rule.id && $0.group == rule.group && RuleBook.sameMatch($0, rule) }) {
            return .sameGroup(holder)
        }
        guard rule.enabled else { return nil }
        let blocking = RuleGroups.onInOtherGroups(sameMatchAs: rule, in: rules)
        return blocking.isEmpty ? nil : .otherGroups(blocking)
    }

    private static func checkOtherGroups(_ rule: Rule, in rules: [Rule]) throws(ControlError) {
        let blocking = RuleGroups.onInOtherGroups(sameMatchAs: rule, in: rules)
        guard blocking.isEmpty else {
            throw ControlError(.ruleConflict, onInOtherGroupMessage(blocking, wanted: rule.group, in: rules),
                               detail: .object(["existing": .array(blocking.map(summary))]))
        }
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
        if let group = rule.group { object["group"] = .string(group) }
        if let methods = rule.methods { object["methods"] = .array(methods.sorted().map { .string($0.rawValue) }) }
        if let names = rule.graphQLOperations { object["graphqlOperations"] = .array(names.sorted().map(JSONValue.string)) }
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

/// A rule `RuleEdits.checkClash` refuses: another rule in its group on its
/// match, or, while it is on, rules on in other groups that would hide it.
public enum MatchClash: Equatable, Sendable {
    case sameGroup(Rule)
    case otherGroups([Rule])
}

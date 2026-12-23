import Foundation

/// Groups are labels on rules (`Rule.group`) and commands that switch many
/// rules in one save. No group state is stored: whether a group is on is read
/// from its rules' own switches, so the panel's switch for a rule is always
/// the whole truth about that rule.
public enum RuleGroups {
    /// As long as a rule name may be.
    public static let nameLimit = RuleBook.nameLimit

    /// Not blank, at most `nameLimit` characters, no control character, and no
    /// whitespace around it: "a" and " a" would be two groups that read the same.
    public static func isValidName(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && name.count <= nameLimit
            && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
            && !name.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    /// A group name as typed, the way it is stored: without surrounding
    /// whitespace. A blank one stays blank, so the check refuses it.
    public static func normalizedName(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public enum State: String, Equatable, Sendable {
        /// Every rule in the group is on.
        case on
        /// Some are on, some off.
        case partial
        /// None is on.
        case off
    }

    public struct Group: Equatable, Sendable {
        public let name: String
        public let ruleCount: Int
        public let enabledCount: Int

        public init(name: String, ruleCount: Int, enabledCount: Int) {
            self.name = name
            self.ruleCount = ruleCount
            self.enabledCount = enabledCount
        }

        public var state: State {
            enabledCount == 0 ? .off : enabledCount == ruleCount ? .on : .partial
        }
    }

    /// Every group, in the order its first rule appears in the list.
    public static func groups(_ rules: [Rule]) -> [Group] {
        var order: [String] = []
        var counts: [String: (rules: Int, enabled: Int)] = [:]
        for rule in rules {
            guard let name = rule.group else { continue }
            if counts[name] == nil { order.append(name) }
            counts[name, default: (0, 0)].rules += 1
            if rule.enabled { counts[name, default: (0, 0)].enabled += 1 }
        }
        return order.map { Group(name: $0, ruleCount: counts[$0]?.rules ?? 0, enabledCount: counts[$0]?.enabled ?? 0) }
    }

    public enum SwitchError: Error, Equatable, Sendable {
        /// No rule is in a group of this name.
        case noSuchGroup(String)
        /// The group's rules holding a request value an export left out
        /// (`Rule.missingRequestValues`), with what each is missing: such a
        /// rule cannot be on, so nothing was switched.
        case needsRequestValues([RuleMissingValues])
    }

    /// The group's rules on, every other group's rules off, rules in no group
    /// as they are. All or nothing, as `turnOn`.
    public static func use(_ name: String, in rules: [Rule]) throws(SwitchError) -> [Rule] {
        try turnOn(name, in: rules).map { rule in
            var rule = rule
            if let group = rule.group, group != name { rule.enabled = false }
            return rule
        }
    }

    /// The group's rules on; every other rule as it is. All or nothing: when
    /// one of the group's rules cannot be on, no rule changes.
    public static func turnOn(_ name: String, in rules: [Rule]) throws(SwitchError) -> [Rule] {
        guard rules.contains(where: { $0.group == name }) else { throw .noSuchGroup(name) }
        let blocked = rules.filter { $0.group == name && $0.lacksRequestValues }
            .map { RuleMissingValues(id: $0.id, values: $0.missingRequestValues) }
        guard blocked.isEmpty else { throw .needsRequestValues(blocked) }
        return rules.map { rule in
            var rule = rule
            if rule.group == name { rule.enabled = true }
            return rule
        }
    }

    /// The group's rules off; every other rule as it is.
    public static func off(_ name: String, in rules: [Rule]) throws(SwitchError) -> [Rule] {
        guard rules.contains(where: { $0.group == name }) else { throw .noSuchGroup(name) }
        return rules.map { rule in
            var rule = rule
            if rule.group == name { rule.enabled = false }
            return rule
        }
    }

    /// The enabled rules outside `rule`'s group (rules in no group count as
    /// one more group) that could take `rule`'s requests (`RuleBook.sameMatch`).
    /// The first enabled rule on a match takes its requests, so with one of
    /// these on, `rule` would never be reached by its own pattern.
    public static func onInOtherGroups(sameMatchAs rule: Rule, in rules: [Rule]) -> [Rule] {
        rules.filter { other in
            other.id != rule.id && other.enabled && other.group != rule.group && RuleBook.sameMatch(rule, other)
        }
    }
}

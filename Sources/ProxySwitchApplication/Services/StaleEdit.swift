import ProxySwitchCore

/// A rule saved elsewhere since the person last knew it. Told to them before
/// what the edit screen holds goes over it.
public struct StaleEdit: Equatable, Sendable {
    /// The rule as the person last knew it: as they were last told of it, or
    /// as the screen opened it when they were not.
    public let opened: Rule
    /// The rule as it was saved when this was told.
    public let now: Rule

    public init(opened: Rule, now: Rule) {
        self.opened = opened
        self.now = now
    }

    /// What changed; empty when some of it has no name.
    public var values: [RuleValue] { now.values(changedFrom: opened.savedOver(now)) }
}

extension Rule {
    /// This rule as an edit screen saves it over `saved`. What the screen has
    /// no field for and no other value depends on stays as it is there.
    func savedOver(_ saved: Rule) -> Rule {
        var rule = self
        (rule.id, rule.name, rule.enabled, rule.source, rule.group) = (saved.id, saved.name, saved.enabled, saved.source, saved.group)
        return rule
    }

    /// Whether the two are one rule to an edit screen, byte for byte. Compared
    /// whole, so a setting added to `Rule` later is compared too.
    func isSameToEdit(as other: Rule) -> Bool {
        ConfigFile(rules: [savedOver(other)]).isIdentical(to: ConfigFile(rules: [other]))
    }
}

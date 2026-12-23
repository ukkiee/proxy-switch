import Foundation
import Testing
@testable import ProxySwitchCore

/// `Rule.group` as stored and checked, the group switches, and how an import
/// treats two rules on one pattern. The expected values follow the rules in
/// docs/design.md "규칙 그룹": a group is a label, `use` turns its rules on
/// and other groups' off and leaves rules in no group, `turnOn` and `off`
/// turn only its own on or off, and rules in different groups may share a pattern.
@Suite struct RuleGroupsTests {
    func grouped(_ id: String, _ pattern: String, _ target: RuleTarget, group: String?, enabled: Bool = true) -> Rule {
        var rule = patternRule(id, pattern, target, enabled: enabled)
        rule.group = group
        return rule
    }

    var sample: [Rule] { [
        grouped("l-1", "app.example.com", .local(port: 3000), group: "local"),
        grouped("l-2", "api.example.com", .local(port: 4000), group: "local", enabled: false),
        grouped("s-1", "app.example.com", .remote("https://staging.example.com"), group: "staging", enabled: false),
        grouped("n-1", "cdn.example.com", .passthrough, group: nil, enabled: false),
        grouped("n-2", "docs.example.com", .local(port: 5000), group: nil),
    ] }

    @Test func aRuleWithoutAGroupWritesNoKeyAndAGroupReadsBack() throws {
        let plain = patternRule("a", "app.example.com", .local(port: 3000))
        let text = String(decoding: ConfigFile(rules: [plain]).encoded(), as: UTF8.self)
        #expect(!text.contains("group"))
        let labelled = grouped("b", "app.example.com", .remote("https://staging.example.com"), group: "staging")
        #expect(try ConfigFile.parse(ConfigFile(rules: [plain, labelled]).encoded()).rules == [plain, labelled])
        let written = #"{"version":1,"rules":[{"id":"a","enabled":true,"match":{"kind":"pattern","pattern":"app.example.com"},"#
            + #""target":{"kind":"local","port":3000},"group":"local"}]}"#
        #expect(try ConfigFile.parse(Data(written.utf8)).rules.first?.group == "local")
    }

    @Test func aGroupThatIsNotTextDoesNotRead() {
        let written = #"{"version":1,"rules":[{"id":"a","enabled":true,"match":{"kind":"pattern","pattern":"app.example.com"},"#
            + #""target":{"kind":"local","port":3000},"group":3}]}"#
        #expect(throws: ConfigFileError.wrongType(at: "rules[0].group")) { try ConfigFile.parse(Data(written.utf8)) }
    }

    // Up to 80 characters, the rule name's limit; nothing blank, no
    // surrounding whitespace, no control character.
    @Test(arguments: [
        ("staging", true), ("스테이징 확인", true), (String(repeating: "g", count: 80), true),
        ("", false), ("   ", false), (" staging", false), ("staging ", false), ("stag\u{7}ing", false), ("a\nb", false),
        (String(repeating: "g", count: 81), false),
    ])
    func groupNamesAreChecked(_ name: String, _ allowed: Bool) {
        let problems = RuleBook.problems(in: ConfigFile(rules: [grouped("a", "app.example.com", .local(port: 3000), group: name)]))
        #expect(problems.map(\.reason) == (allowed ? [] : [.groupInvalid]))
    }

    @Test func aTypedNameLosesTheSpaceAroundIt() {
        #expect(RuleGroups.normalizedName("  staging \n") == "staging")
        #expect(!RuleGroups.isValidName(RuleGroups.normalizedName("   ")))
    }

    @Test func groupsAreListedInListOrderWithTheirState() {
        var rules = sample
        rules.append(grouped("s-2", "api.example.com", .remote("https://staging.example.com"), group: "staging", enabled: false))
        #expect(RuleGroups.groups(rules) == [
            RuleGroups.Group(name: "local", ruleCount: 2, enabledCount: 1),
            RuleGroups.Group(name: "staging", ruleCount: 2, enabledCount: 0),
        ])
        #expect(RuleGroups.groups(rules).map(\.state) == [.partial, .off])
        #expect(RuleGroups.Group(name: "x", ruleCount: 3, enabledCount: 3).state == .on)
        #expect(RuleGroups.groups([patternRule("a", "app.example.com", .local(port: 3000))]).isEmpty)
    }

    @Test func useTurnsTheGroupOnAndOtherGroupsOffAndLeavesTheRest() throws {
        let switched = try RuleGroups.use("staging", in: sample)
        #expect(switched.map(\.enabled) == [false, false, true, false, true])
        #expect(switched.map(\.id) == sample.map(\.id))
        let back = try RuleGroups.use("local", in: switched)
        #expect(back.map(\.enabled) == [true, true, false, false, true])
    }

    @Test func turnOnTurnsOnlyThatGroupOnAndLeavesEveryOtherRule() throws {
        var rules = sample
        rules.append(grouped("s-2", "api.example.com", .remote("https://staging.example.com"), group: "staging", enabled: false))
        // l-1 and n-2 stay on, l-2 and n-1 stay off.
        #expect(try RuleGroups.turnOn("staging", in: rules).map(\.enabled) == [true, false, true, false, true, true])
        // Partly on: the rest of the group comes on too.
        #expect(try RuleGroups.turnOn("local", in: rules).map(\.enabled) == [true, true, false, false, true, false])
        #expect(try RuleGroups.turnOn("local", in: rules).map(\.id) == rules.map(\.id))
    }

    @Test func turnOnIsAllOrNothing() {
        var rules = sample
        rules.append(grouped("s-2", "api.example.com", .remote("https://staging.example.com"), group: "staging", enabled: false))
        rules[5].headers = [HeaderSetting(name: "Authorization", value: nil)]
        #expect(throws: RuleGroups.SwitchError.needsRequestValues([RuleMissingValues(id: "s-2", values: [.headerValue])])) {
            try RuleGroups.turnOn("staging", in: rules)
        }
        #expect(throws: RuleGroups.SwitchError.noSuchGroup("qa")) { try RuleGroups.turnOn("qa", in: rules) }
    }

    @Test func offTurnsOnlyThatGroupOff() throws {
        let all = sample.map { rule in
            var rule = rule
            rule.enabled = true
            return rule
        }
        #expect(try RuleGroups.off("local", in: all).map(\.enabled) == [false, false, true, true, true])
    }

    @Test func aNameNoRuleHasIsRefused() {
        #expect(throws: RuleGroups.SwitchError.noSuchGroup("qa")) { try RuleGroups.use("qa", in: sample) }
        #expect(throws: RuleGroups.SwitchError.noSuchGroup("qa")) { try RuleGroups.off("qa", in: sample) }
        // Names are compared as written.
        #expect(throws: RuleGroups.SwitchError.noSuchGroup("Local")) { try RuleGroups.use("Local", in: sample) }
    }

    @Test func useRefusesAGroupWithARuleThatCannotBeOn() {
        var rules = sample
        rules[2].headers = [HeaderSetting(name: "Authorization", value: nil)]
        #expect(throws: RuleGroups.SwitchError.needsRequestValues([RuleMissingValues(id: "s-1", values: [.headerValue])])) {
            try RuleGroups.use("staging", in: rules)
        }
    }

    @Test func onlyAnEnabledRuleOnTheSameMatchInAnotherGroupBlocks() {
        let wanted = grouped("new", "APP.example.com", .remote("https://qa.example.com"), group: "qa")
        // l-1 is on, in another group, on the same pattern written another way.
        #expect(RuleGroups.onInOtherGroups(sameMatchAs: wanted, in: sample).map(\.id) == ["l-1"])
        var quiet = sample
        quiet[0].enabled = false
        #expect(RuleGroups.onInOtherGroups(sameMatchAs: wanted, in: quiet).isEmpty)
        // A rule in no group is a group of its own here.
        let ungrouped = grouped("new", "docs.example.com", .local(port: 6000), group: "qa")
        #expect(RuleGroups.onInOtherGroups(sameMatchAs: ungrouped, in: sample).map(\.id) == ["n-2"])
        // The same group is the import's judgment, not this one.
        let sameGroup = grouped("new", "app.example.com", .local(port: 3001), group: "local")
        #expect(RuleGroups.onInOtherGroups(sameMatchAs: sameGroup, in: sample).isEmpty)
    }

    func plan(_ incoming: [Rule], into existing: [Rule]) throws -> ImportPlan {
        try ImportPlan.make(importing: ConfigFile(rules: incoming).encoded(), into: existing, mode: .append, newID: { "fresh" })
    }

    @Test func anImportComparesRulesWithinOneGroup() throws {
        let local = grouped("l-1", "app.example.com", .local(port: 3000), group: "local")
        // Same pattern, same group, other target: a conflict.
        let otherTarget = try plan([grouped("x", "app.example.com", .local(port: 3001), group: "local")], into: [local])
        #expect(otherTarget.conflicts.map(\.reason) == [.sameMatchDifferentRule])
        #expect(otherTarget.additions.isEmpty)
        // Same pattern, other group: added.
        let staging = try plan([grouped("x", "app.example.com", .remote("https://staging.example.com"), group: "staging", enabled: false)], into: [local])
        #expect(staging.additions.map(\.id) == ["x"])
        #expect(staging.conflicts.isEmpty)
        // All the same, the group included: skipped.
        let same = try plan([grouped("x", "app.example.com", .local(port: 3000), group: "local")], into: [local])
        #expect(same.duplicates.map(\.id) == ["x"])
        // All the same but the group: added, a rule in another group.
        let moved = try plan([grouped("x", "app.example.com", .local(port: 3000), group: nil)], into: [local])
        #expect(moved.additions.map(\.group) == [nil])
        #expect(moved.duplicates.isEmpty && moved.conflicts.isEmpty)
    }

    @Test func theScopeCarriesTheGroup() {
        #expect(RuleScope(grouped("a", "app.example.com", .local(port: 3000), group: "local")).group == "local")
        #expect(RuleScope(patternRule("a", "app.example.com", .local(port: 3000))).group == nil)
    }
}

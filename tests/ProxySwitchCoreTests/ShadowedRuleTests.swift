import Foundation
import Testing
@testable import ProxySwitchCore

/// Rules with GraphQL names that a list keeps below one that takes their requests first.
@Suite struct ShadowedRuleTests {
    func rule(_ id: String, _ names: Set<String>?, methods: Set<RuleMethod>? = nil, pattern: String = "api.example.com/graphql", enabled: Bool = true) -> Rule {
        var one = patternRule(id, pattern, .local(port: 3000), enabled: enabled)
        one.graphQLOperations = names
        one.methods = methods
        return one
    }

    func told(_ rules: [Rule]) -> [String] {
        RuleBook.shadowed(in: rules).map { "\($0.index):\($0.rule.id) by \($0.byIndex):\($0.by.id)" }
    }

    @Test func onlyARuleWithNamesBelowAnOnRuleThatTakesItsRequestsIsShadowed() {
        #expect(told([rule("rest", nil), rule("user", ["GetUser"]), rule("cart", ["GetCart"])]) == ["1:user by 0:rest", "2:cart by 0:rest"])
        #expect(told([rule("user", ["GetUser"]), rule("rest", nil)]).isEmpty)
        #expect(told([rule("off", nil, enabled: false), rule("user", ["GetUser"])]).isEmpty)
        #expect(told([rule("off", nil, enabled: false), rule("on", nil), rule("user", ["GetUser"])]) == ["2:user by 1:on"])
        #expect(told([rule("gets", nil, methods: [.GET]), rule("user", ["GetUser"], methods: [.POST])]).isEmpty)
        #expect(told([rule("gets", nil, methods: [.GET]), rule("user", ["GetUser"], methods: [.GET, .POST])]) == ["1:user by 0:gets"])
        #expect(told([rule("site", nil, pattern: "app.example.com"), rule("user", ["GetUser"])]).isEmpty)
        #expect(told([rule("one", nil), rule("two", nil)]).isEmpty)
        // The pattern as it is read, not as it is typed.
        #expect(told([rule("rest", nil, pattern: "API.example.com/graphql"), rule("user", ["GetUser"])]).count == 1)
    }

    /// For each method the first rule above that takes it, and only for the methods the rule has.
    @Test func eachMethodIsToldWithTheRuleThatTakesItFirst() {
        func told(_ rules: [Rule]) -> [String] {
            RuleBook.shadowed(in: rules).map { "\($0.rule.id) \($0.methods.map(RuleMethod.text) ?? "whole") by \($0.by.id)" }
        }
        let reads = rule("reads", nil, methods: [.GET, .HEAD]), writes = rule("writes", nil, methods: [.POST]), rest = rule("rest", nil)
        #expect(told([reads, writes, rule("save", ["Save"], methods: [.GET, .POST, .PUT])]) == ["save GET by reads", "save POST by writes"])
        #expect(told([reads, rest, rule("save", ["Save"], methods: [.GET, .POST])]) == ["save GET by reads", "save POST by rest"])
        // The second takes nothing the first leaves.
        #expect(told([reads, rule("get", nil, methods: [.GET]), rule("save", ["Save"], methods: [.GET])]) == ["save whole by reads"])
        #expect(told([writes, rule("save", ["Save"])]) == ["save POST by writes"])
        #expect(told([rest, reads, rule("save", ["Save"])]) == ["save whole by rest"])
        #expect(told([rule("every", nil, methods: Set(RuleMethod.allCases)), rule("save", ["Save"])]) == ["save whole by every"])
        #expect(told([rule("off", nil, enabled: false), reads, rule("save", ["Save"], methods: [.GET, .PUT])]) == ["save GET by reads"])
    }

    /// The order a file was exported in comes back, hand-made order included.
    @Test func aReplacingImportKeepsTheFilesOrderAndTellsWhatIsShadowed() throws {
        let exported = [rule("rest", nil), rule("user", ["GetUser"]), rule("web", nil, pattern: "app.example.com")]
        let plan = try ImportPlan.make(importing: RuleExport.export(exported, headerValues: .include), into: [rule("old", nil)], mode: .replace, newID: { "n" })
        #expect(plan.result == exported)
        #expect(plan.shadowed.map(\.rule.id) == ["user"] && plan.shadowed.map(\.by.id) == ["rest"])
    }

    /// An added rule goes above the one for the rest, so only an order the list already had is told.
    @Test func anAddingImportShadowsNothingItselfAndTellsWhatAlreadyWas() throws {
        let file = RuleExport.export([rule("rest", nil), rule("cart", ["GetCart"])], headerValues: .include)
        func plan(into existing: [Rule]) throws -> ImportPlan { try ImportPlan.make(importing: file, into: existing, mode: .append, newID: { "n" }) }
        #expect(try plan(into: []).result.map(\.id) == ["cart", "rest"])
        #expect(try plan(into: []).shadowed.isEmpty)
        let already = try plan(into: [rule("all", nil), rule("user", ["GetUser"])])
        #expect(already.result.map(\.id) == ["cart", "all", "user"])
        #expect(already.shadowed.map(\.rule.id) == ["user"])
    }
}

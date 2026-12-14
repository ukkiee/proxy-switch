import Foundation
import Testing
@testable import ProxySwitchCore

@Suite struct TransferTests {
    let existing: [Rule] = [
        patternRule("a", "a.test", .local(port: 3000)),
        patternRule("b", "b.test", .local(port: 4000), name: "bee"),
    ]

    func importing(_ rules: [Rule], mode: ImportMode = .append) throws -> ImportPlan {
        var counter = 0
        return try ImportPlan.make(importing: RuleExport.export(rules, headerValues: .include), into: existing, mode: mode) {
            counter += 1
            return "new-\(counter)"
        }
    }

    @Test func warnsOnlyWhenARuleCarriesHeaderValues() {
        #expect(!RuleExport.carriesHeaderValues(existing))
        #expect(RuleExport.carriesHeaderValues([patternRule("x", "x.test", .local(port: 1), headers: [HeaderSetting(name: "X-A", value: "1")])]))
    }

    @Test func exportWithoutValuesKeepsNamesOnly() throws {
        let rules = [patternRule("x", "x.test", .local(port: 1), enabled: false, headers: [HeaderSetting(name: "Authorization", value: "Bearer secret")])]
        let data = RuleExport.export(rules, headerValues: .omit)
        #expect(!String(decoding: data, as: UTF8.self).contains("secret"))
        let back = try ConfigFile.parse(data).rules
        #expect(back == [patternRule("x", "x.test", .local(port: 1), enabled: false, headers: [HeaderSetting(name: "Authorization", value: nil)])])
        #expect(try ConfigFile.parse(RuleExport.export(rules, headerValues: .include)).rules == rules)
    }

    @Test func previewSortsAdditionsDuplicatesAndConflicts() throws {
        let plan = try importing([
            patternRule("other-id", "a.test", .local(port: 3000), enabled: false, name: "renamed"),
            patternRule("c1", "A.TEST/", .local(port: 3000)),
            patternRule("c2", "a.test", .local(port: 3001)),
            patternRule("a", "c.test", .local(port: 5000)),
            patternRule("c3", "d.test", .local(port: 6000), name: "bee"),
            patternRule("c4", "e.test", .local(port: 7000), headers: [HeaderSetting(name: "X-Token", value: nil)]),
        ])
        #expect(plan.duplicates.map(\.id) == ["other-id", "c1"])
        #expect(plan.conflicts.map(\.incoming.id) == ["c2", "c3"])
        #expect(plan.conflicts.map(\.existing.id) == ["a", "b"])
        #expect(plan.conflicts.map(\.reason) == [.sameMatchDifferentRule, .nameTaken])
        #expect(plan.additions == [
            patternRule("new-1", "c.test", .local(port: 5000)),
            patternRule("c4", "e.test", .local(port: 7000), enabled: false, headers: [HeaderSetting(name: "X-Token", value: nil)]),
        ])
        #expect(plan.needHeaderValues == ["c4"])
        #expect(plan.removed == [])
        #expect(plan.result == existing + plan.additions)
    }

    @Test func aConflictNamesTheRuleAsItWillBeInTheList() throws {
        let plan = try importing([
            patternRule("a", "c.test", .local(port: 5000)),
            patternRule("b", "c.test", .local(port: 6000)),
            patternRule("v", "v.test", .local(port: 7000), headers: [HeaderSetting(name: "X-Token", value: nil)]),
            patternRule("w", "v.test", .local(port: 7001)),
        ])
        #expect(plan.additions.map(\.id) == ["new-1", "v"])
        #expect(plan.conflicts.map(\.incoming.id) == ["b", "w"])
        #expect(plan.conflicts.map(\.existing) == plan.additions)
        for conflict in plan.conflicts { #expect(plan.result.contains(conflict.existing)) }
    }

    @Test func aRuleRepeatedInTheFileIsAddedOnce() throws {
        let plan = try importing([patternRule("x", "x.test", .local(port: 1)), patternRule("y", "x.test", .local(port: 1))])
        #expect(plan.additions.map(\.id) == ["x"])
        #expect(plan.duplicates.map(\.id) == ["y"])
    }

    @Test func aMissingHeaderValueMatchesAnyValue() throws {
        let current = [patternRule("t", "t.test", .local(port: 1), headers: [HeaderSetting(name: "X-Token", value: "abc")])]
        let incoming = RuleExport.export(current, headerValues: .omit)
        let plan = try ImportPlan.make(importing: incoming, into: current, mode: .append) { "unused" }
        #expect(plan.duplicates.map(\.id) == ["t"])
        #expect(plan.additions.isEmpty)
    }

    @Test func replaceTakesTheImportedListWhole() throws {
        let incoming = [
            patternRule("a", "a.test", .local(port: 3000)),
            patternRule("z", "z.test", .local(port: 9000), headers: [HeaderSetting(name: "X-Token", value: nil)]),
        ]
        let plan = try importing(incoming, mode: .replace)
        #expect(plan.removed == existing)
        #expect(plan.result == [
            patternRule("a", "a.test", .local(port: 3000)),
            patternRule("z", "z.test", .local(port: 9000), enabled: false, headers: [HeaderSetting(name: "X-Token", value: nil)]),
        ])
        #expect(plan.needHeaderValues == ["z"])
    }

    @Test func anImportFileGetsTheSameChecks() {
        let broken = RuleExport.export([Rule(id: "r", match: .regex("(", hosts: ["a.test"], stripPrefix: nil), target: .local(port: 1))], headerValues: .include)
        #expect(throws: ConfigFileError.invalidRules([RuleProblem(index: 0, id: "r", reason: .regexDoesNotCompile)])) {
            try ImportPlan.make(importing: broken, into: [], mode: .append) { "unused" }
        }
        #expect(throws: ConfigFileError.unsupportedVersion(9)) {
            try ImportPlan.make(importing: Data(#"{"version": 9, "rules": []}"#.utf8), into: [], mode: .append) { "unused" }
        }
    }

    @Test func theImportedListSavesCleanly() throws {
        let plan = try importing([patternRule("a", "c.test", .local(port: 5000), name: "cee")])
        #expect(RuleBook.problems(in: ConfigFile(rules: plan.result)) == [])
    }
}

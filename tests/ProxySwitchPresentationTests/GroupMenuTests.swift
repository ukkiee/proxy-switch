import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

/// The panel's side of groups: the menu, the row label, and the edit form
/// keeping a group it has no field for.
@Suite struct GroupMenuTests {
    func rule(_ id: String, group: String?, enabled: Bool) -> Rule {
        Rule(id: id, enabled: enabled, match: .pattern("\(id).example.com", stripPath: false), target: .local(port: 3000), group: group)
    }

    @Test func noGroupMeansNoMenu() {
        #expect(GroupMenu.items([rule("a", group: nil, enabled: true)]).isEmpty)
    }

    @Test func anActiveGroupIsCheckedAndChoosingItAgainTurnsItOff() {
        let items = GroupMenu.items([
            rule("a", group: "local", enabled: true), rule("b", group: "local", enabled: true),
            rule("c", group: "staging", enabled: true), rule("d", group: "staging", enabled: false),
            rule("e", group: "qa", enabled: false),
        ])
        #expect(items.map(\.group.name) == ["local", "staging", "qa"])
        #expect(items.map(\.checked) == [true, false, false])
        #expect(items.map(\.choice) == [.off, .use, .use])
    }

    @Test(arguments: [Language.korean, .english])
    func theSummaryNamesTheGroupsWithAnyRuleOn(_ language: Language) {
        Language.$current.withValue(language) {
            let groups = [RuleGroups.Group(name: "local", ruleCount: 2, enabledCount: 2),
                          RuleGroups.Group(name: "staging", ruleCount: 2, enabledCount: 1),
                          RuleGroups.Group(name: "qa", ruleCount: 1, enabledCount: 0)]
            let summary = Copy.groupsMenuSummary(groups) ?? ""
            #expect(summary.hasPrefix("local, staging"))
            #expect(!summary.contains("qa"))
            #expect(Copy.groupsMenuSummary([groups[2]]) == nil)
            #expect(Copy.groupMenuItem(groups[0]) == "local")
            #expect(Copy.groupMenuItem(groups[1]) != "staging")
        }
    }

    @Test func aRowCarriesItsGroup() {
        let rows = RuleRows.rows([rule("a", group: "local", enabled: true), rule("b", group: nil, enabled: true)], answers: [:])
        #expect(rows.map(\.group) == ["local", nil])
    }

    @Test func editingARuleKeepsItsGroup() throws {
        let original = rule("a", group: "staging", enabled: false)
        var form = RuleForm(rule: original)
        form.note = "changed"
        let saved = try RuleFormCheck.check(form, id: original.id, source: original.source, others: []).get()
        #expect(saved.group == "staging")
        #expect(saved.note == "changed")
        #expect(try RuleFormCheck.check(RuleForm(rule: original), id: original.id, source: original.source, others: []).get() == original)
    }

    @Test func aNewRuleFromTheFormHasNoGroup() throws {
        var form = RuleForm()
        form.pattern = "app.example.com"
        form.target = "3000"
        #expect(try RuleFormCheck.check(form, id: "n", source: .app, others: []).get().group == nil)
    }

    @Test func theImportPreviewNamesTheGroup() throws {
        let incoming = rule("a", group: "qa", enabled: true)
        let preview = try ImportPreview.make(data: RuleExport.export([incoming], headerValues: .include), current: []).get()
        #expect(preview.additions.first?.options.contains(Copy.importGroup("qa")) == true)
    }
}

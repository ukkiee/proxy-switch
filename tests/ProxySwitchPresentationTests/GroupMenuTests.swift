import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

/// The panel's side of groups: the menu, the row label and the form's field.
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
        #expect(items.map(\.choice) == [.off, .on, .on])
    }

    @Test(arguments: [(Language.korean, "그룹"), (.english, "Group")])
    func theMenusTitleLeadsWithTheWord(_ language: Language, _ word: String) {
        Language.$bound.withValue(language) {
            let on = RuleGroups.Group(name: "demo", ruleCount: 1, enabledCount: 1)
            let off = RuleGroups.Group(name: "qa", ruleCount: 1, enabledCount: 0)
            #expect(Copy.groupsMenuTitle([on, off]) == "\(word) demo")
            #expect(Copy.groupsMenuTitle([off]) == word)
            #expect(Copy.groupsMenuTitle([on, RuleGroups.Group(name: "local", ruleCount: 2, enabledCount: 2)]) == "\(word) demo, local")
        }
    }

    @Test(arguments: [Language.korean, .english])
    func theSummaryNamesTheGroupsWithAnyRuleOn(_ language: Language) {
        Language.$bound.withValue(language) {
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

    /// Leaving the group reads apart from a group with the field's own word for none,
    /// and stands apart from one named as the item itself.
    @Test(arguments: [(Language.korean, "없음", "그룹 없음"), (.english, "None", "No group")])
    func leavingTheGroupIsNoGroupsName(_ language: Language, _ none: String, _ leave: String) throws {
        try Language.$bound.withValue(language) {
            #expect(Copy.groupNone == none)
            let original = rule("a", group: "work", enabled: true)
            let groups = ["work", none, leave]
            for (typed, checked) in [("work", [false, true, false, false]), (" \(none) ", [false, false, true, false]),
                                     (leave, [false, false, false, true]), (" ", [true, false, false, false])] {
                let sections = GroupMenu.formChoices(saved: groups, typed: typed)
                #expect(sections.map { $0.map(\.title) } == [[leave], groups])
                #expect(sections.flatMap(\.self).map(\.checked) == checked, "\(typed)")
            }
            let kept = try GroupMenu.formChoices(saved: groups, typed: "work").flatMap(\.self).map { choice in
                var form = RuleForm(rule: original)
                form.group = choice.name
                return try saved(form, original).group
            }
            #expect(kept == [nil, "work", none, leave])
        }
    }

    private func saved(_ form: RuleForm, _ rule: Rule) throws -> Rule {
        try RuleFormCheck.check(form, id: rule.id, source: rule.source, others: []).get()
    }

    @Test func theFormSetsChangesAndRemovesTheGroup() throws {
        let plain = rule("a", group: nil, enabled: true), grouped = rule("a", group: "staging", enabled: true)
        #expect(RuleForm(rule: plain).group == "")
        #expect(RuleForm(rule: grouped).group == "staging")
        var form = RuleForm(rule: plain)
        form.group = "  local\n "
        #expect(try saved(form, plain).group == "local")
        form = RuleForm(rule: grouped)
        form.group = "qa"
        #expect(try saved(form, grouped).group == "qa")
        for blank in ["", "   "] {
            form.group = blank
            #expect(try saved(form, grouped).group == nil)
        }
    }

    @Test func aGroupNameTooLongIsSaidUnderItsField() {
        var form = RuleForm(rule: rule("a", group: nil, enabled: true))
        form.group = String(repeating: "g", count: 80)
        #expect(throws: Never.self) { try RuleFormCheck.check(form, id: "a", source: .app, others: []).get() }
        form.group = String(repeating: "g", count: 81)
        guard case .failure(let errors) = RuleFormCheck.check(form, id: "a", source: .app, others: []) else {
            Issue.record("saved")
            return
        }
        #expect(errors.of(.group) == [Copy.groupInvalid])
        #expect(errors.of(.general).isEmpty && errors.onForm)
        // Typing in the field takes the error down.
        var typed = form
        typed.group = "g"
        #expect(RuleFormCheck.edited(errors, from: form, to: typed, id: "a", source: .app, others: []).isEmpty)
    }

    /// The group alone does not open Advanced, so the form is as tall as before.
    @Test func aGroupDoesNotOpenAdvanced() {
        #expect(!RuleForm(rule: rule("a", group: "staging", enabled: true)).showsAdvanced)
    }

    @Test func aDuplicateStartsInTheOriginalsGroup() {
        #expect(RuleForm(duplicating: rule("a", group: "staging", enabled: true)).group == "staging")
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

    @Test func aNewRuleFromTheFormHasNoGroupUntilOneIsTyped() throws {
        var form = RuleForm()
        form.pattern = "app.example.com"
        form.target = "3000"
        #expect(try RuleFormCheck.check(form, id: "n", source: .app, others: []).get().group == nil)
        form.group = "demo"
        #expect(try RuleFormCheck.check(form, id: "n", source: .app, others: []).get().group == "demo")
    }

    @Test func theImportPreviewNamesTheGroup() throws {
        let incoming = rule("a", group: "qa", enabled: true)
        let preview = try ImportPreview.make(data: RuleExport.export([incoming], headerValues: .include), current: []).get()
        #expect(preview.additions.first?.options.contains(Copy.importGroup("qa")) == true)
    }
}

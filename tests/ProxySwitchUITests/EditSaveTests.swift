import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import ProxySwitchUI
import Testing

/// What a save from the panel's form asks of the Controller.
@MainActor @Suite struct EditSaveTests {
    func rule(_ id: String, _ path: String, port: Int, _ methods: Set<RuleMethod>) -> Rule {
        Rule(id: id, match: .pattern("app.example.com" + path, stripPath: false), target: .local(port: port), methods: methods)
    }

    /// The edit screen saves as an edit of the rule it was opened on, with the
    /// rule as it read it, whether pxs changed that rule or deleted it since:
    /// a deleted rule is the Controller's notFound, never a new rule.
    @Test(arguments: [false, true])
    func anEditSavesAsAnEditOfItsRuleWhateverTheListSaysNow(_ deleted: Bool) throws {
        let opened = rule("r", "/a", port: 3000, [.GET]), donor = rule("d", "/d", port: 4000, [.POST])
        let store = PanelStore(situation: AppSituation(status: ControllerStatus(power: .off, rules: [opened, donor]), certificate: nil))
        store.openEdit("r")
        store.form.methods = [.POST]
        store.form.pattern = "app.example.com/b"
        var changed = opened
        changed.methods = [.POST]
        store.situation = AppSituation(status: ControllerStatus(power: .off, rules: deleted ? [donor] : [changed, donor]), certificate: nil)

        let save = try store.checkForm(newID: { "new" }).get()
        guard case .replace(let id, let saved, let read) = save else {
            Issue.record("saved as \(save)")
            return
        }
        #expect(id == "r" && saved.id == "r")
        #expect(saved.methods == [.POST])
        #expect(read?.methods == [.GET])
    }

    @Test func theAddScreenSavesAsAnAddAndADuplicateAsOne() throws {
        let original = rule("r", "/a", port: 3000, [.GET])
        let store = PanelStore(situation: AppSituation(status: ControllerStatus(power: .off, rules: [original]), certificate: nil))
        store.openAdd(pattern: "app.example.com/n")
        store.form.target = "3000"
        #expect(try store.checkForm(newID: { "new" }).get() == .add(store.checkForm(newID: { "new" }).get().rule, duplicate: false))
        store.openEdit("r")
        store.openDuplicate()
        store.form.pattern = "app.example.com/c"
        guard case .add(let copy, true) = try store.checkForm(newID: { "new" }).get() else {
            Issue.record("the duplicate was not saved as one")
            return
        }
        #expect(copy.id == "new")
    }

    /// notFound from an edit's save says the rule was deleted; from an add it
    /// keeps the general words.
    @Test func aDeletedRulesEditSaysItWasDeleted() {
        let edit = FormSave.replace(id: "r", rule("r", "/a", port: 3000, [.GET]), opened: nil)
        let add = FormSave.add(rule("r", "/a", port: 3000, [.GET]), duplicate: false)
        let error = ControlError(.notFound, "no rule has this id")
        for (language, deleted) in [(Language.korean, "지워"), (.english, "deleted")] {
            let words = Language.$bound.withValue(language) { (edit.failure(error), add.failure(error)) }
            #expect(words.0.contains(deleted), "\(language)")
            #expect(!words.1.contains(deleted), "\(language)")
        }
    }
}

extension FormSave {
    var rule: Rule {
        switch self {
        case .add(let rule, _), .replace(_, let rule, _): rule
        }
    }
}

/// The Controller refused a duplicate as a match clash, then the methods
/// changed and a clash of the other kind is left: the words under the form
/// are the ones for the clash there is now.
@MainActor @Suite struct ClashKindTests {
    func onAPI(_ id: String, _ methods: Set<RuleMethod>, group: String?) -> Rule {
        var rule = Rule(id: id, match: .pattern("app.example.com/api", stripPath: false), target: .local(port: 3000), methods: methods)
        rule.group = group
        return rule
    }

    @Test(arguments: [false, true])
    func theRefusalTakesTheWordsOfTheClashLeft(_ otherGroup: Bool) {
        let original = onAPI("r", [.GET], group: otherGroup ? "a" : nil)
        let writes = onAPI("w", [.POST], group: otherGroup ? "b" : nil)
        for (language, groupWord) in [(Language.korean, "묶음"), (.english, "group")] {
            let store = PanelStore(situation: AppSituation(status: ControllerStatus(power: .off, rules: [original, writes]), certificate: nil))
            store.form = RuleForm(duplicating: original)
            store.form.methods = [.POST]
            store.formFailure = "refused"
            store.formFailureClash = otherGroup ? .sameGroup(writes) : .otherGroups([writes])
            store.form.methods = [.POST, .PUT]
            Language.$bound.withValue(language) { store.formMethodsChanged() }
            switch store.formFailureClash {
            case .sameGroup?: #expect(!otherGroup)
            case .otherGroups?: #expect(otherGroup)
            case nil: Issue.record("the clash was taken away")
            }
            let words = store.formFailure ?? ""
            #expect(words != "refused")
            #expect(words.contains(groupWord) == otherGroup, "\(language)")
        }
    }
}

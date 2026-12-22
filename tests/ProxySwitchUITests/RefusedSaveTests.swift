import AppKit
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import ProxySwitchUI
import Testing

/// The Controller refuses a save after the panel has left the form: what was
/// typed comes back with the reason, whenever the panel was closed.
@MainActor @Suite struct RefusedSaveTests {
    enum Closing: CaseIterable, Sendable { case never, beforeTheRefusal, afterTheRefusal }

    let saved = Rule(id: "r", match: .pattern("app.example.com/a", stripPath: false), target: .local(port: 3000))
    let refusal = ControlError(.ruleConflict, "another rule has this name")

    func panel() -> PanelStore {
        PanelStore(situation: AppSituation(status: ControllerStatus(power: .off, rules: [saved]), certificate: nil))
    }

    /// Opens the rule, types a body and saves, as the save button does.
    func saveTyped(_ store: PanelStore) throws -> (FormSave, PanelStore.HandedForm) {
        store.openEdit("r")
        store.form.response.body = RewriteBody(replaces: true, text: "typed")
        let save = try store.checkForm(newID: { "new" }).get()
        return (save, store.handOverForm())
    }

    @Test(arguments: [true, false], Closing.allCases)
    func theTypedFormComesBackWithTheReason(_ fromLog: Bool, _ closing: Closing) throws {
        let store = panel()
        if fromLog { store.openLog() }
        let (save, handed) = try saveTyped(store)
        #expect(store.navigation.screen == (fromLog ? .log : .main))
        if closing == .beforeTheRefusal { store.panelClosed() }
        store.saveRefused(save, refusal, handed: handed)
        if closing == .afterTheRefusal { store.panelClosed() }

        #expect(store.navigation.screen == .edit(ruleID: "r"))
        #expect(store.form.response.body.text == "typed")
        #expect(store.formFailure == Copy.failure(refusal))
        #expect(store.actionFailure == nil)
    }

    /// Another rule's form opened meanwhile keeps what is typed there.
    @Test(arguments: [true, false])
    func aFormOpenedMeanwhileIsNotReplaced(_ closed: Bool) throws {
        let store = panel()
        store.openLog()
        let (save, handed) = try saveTyped(store)
        if closed { store.panelClosed() }
        store.openAdd(pattern: "other.example.com")
        store.saveRefused(save, refusal, handed: handed)

        #expect(store.navigation.screen == .add)
        #expect(store.form.pattern == "other.example.com")
        #expect(store.formFailure == nil)
        #expect(store.keptForm?.reason == Copy.failure(refusal))
        // With that form open, the kept one does not take its place.
        store.reopenKeptForm()
        #expect(store.form.pattern == "other.example.com" && store.keptForm != nil)
    }

    /// On another screen the refusal is said and the screen stays.
    @Test func settingsOpenedMeanwhileStay() throws {
        let store = panel()
        let (save, handed) = try saveTyped(store)
        store.openSettings()
        store.saveRefused(save, refusal, handed: handed)
        #expect(store.navigation.screen == .settings)
        #expect(store.keptForm?.reason == Copy.failure(refusal))
    }

    /// The kept form stays through the panel closing and another rule's
    /// edit, and opens again as it was typed, with the reason under it, once.
    @Test func theKeptFormIsOfferedUntilItIsOpened() throws {
        let store = panel()
        let (save, handed) = try saveTyped(store)
        store.openSettings()
        store.saveRefused(save, refusal, handed: handed)
        store.panelClosed()
        store.openAdd(pattern: "other.example.com")
        store.back()
        #expect(store.keptForm != nil)

        let shown = store.refusedSaves
        store.reopenKeptForm()
        #expect(store.navigation.screen == .edit(ruleID: "r"))
        #expect(store.form.response.body.text == "typed")
        #expect(store.formFailure == Copy.failure(refusal) && store.refusedSaves == shown + 1)
        #expect(store.keptForm == nil)
        #expect(try store.checkForm(newID: { "new" }).get() == save)
        store.back()
        #expect(store.navigation.screen == .main)
    }

    /// Of two refused forms the later is kept; dismissing lets it go.
    @Test func theLatestRefusedFormIsKeptAndCanBeDismissed() throws {
        let store = panel()
        for typed in ["first", "second"] {
            store.openAdd(pattern: "\(typed).example.com")
            store.form.target = "3000"
            let save = try store.checkForm(newID: { "new" }).get()
            let handed = store.handOverForm()
            store.openSettings()
            store.saveRefused(save, refusal, handed: handed)
            store.back()
        }
        #expect(store.keptForm?.notice.contains("second.example.com") == true)
        store.dismissKeptForm()
        store.reopenKeptForm()
        #expect(store.keptForm == nil && store.navigation.screen == .main)
    }

    /// Errors another form was left with are not said about the one that comes back.
    @Test func anotherFormsErrorsDoNotComeWithIt() throws {
        let store = panel()
        let (save, handed) = try saveTyped(store)
        store.openAdd()
        guard case .failure(let errors) = store.checkForm(newID: { "new" }) else {
            Issue.record("an empty form was saved")
            return
        }
        store.showFormErrors(errors)
        store.back()
        store.saveRefused(save, refusal, handed: handed)
        #expect(store.navigation.screen == .edit(ruleID: "r"))
        #expect(store.formErrors.isEmpty)
    }
}

/// The edit screen's actions on the saved rule, by what the list has.
@MainActor @Suite(.serialized) struct GoneRuleTests {
    let rules = ["r", "k"].map { Rule(id: $0, match: .pattern("\($0).example.com", stripPath: false), target: .local(port: 3000)) }

    /// "복제" and "규칙 삭제" act on the saved rule: they go when it does,
    /// also while the screen is open. Cancel and save stay.
    @Test func aDeletedRulesScreenOffersNoDuplicateAndNoDelete() async {
        let window = EditorWindow(rules: rules)
        window.store.openEdit("r")
        await window.settle()
        #expect(window.buttonNames.isSuperset(of: [Copy.duplicateRule, Copy.delete, Copy.save, Copy.cancel]))
        window.store.situation = AppSituation(status: ControllerStatus(power: .off, rules: [rules[1]]), certificate: nil)
        await window.settle()
        #expect(window.store.navigation.screen == .edit(ruleID: "r"))
        #expect(window.buttonNames.isDisjoint(with: [Copy.duplicateRule, Copy.delete]))
        #expect(window.buttonNames.isSuperset(of: [Copy.save, Copy.cancel]))
    }
}

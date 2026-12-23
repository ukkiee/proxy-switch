import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import ProxySwitchUI
import Testing

/// The form's side of a save over a rule that changed since it was opened.
@MainActor @Suite struct StaleFormTests {
    let opened = Rule(id: "r", match: .pattern("app.example.com/a", stripPath: false), target: .local(port: 3000))

    func panel(_ rules: [Rule]) -> PanelStore { PanelStore(situation: AppSituation(status: ControllerStatus(power: .off, rules: rules), certificate: nil)) }

    func told(_ save: FormSave) -> Rule? {
        if case .replace(_, _, _, let told) = save { return told }
        return nil
    }

    /// The rule as another program left it.
    var there: Rule {
        var now = opened
        (now.note, now.target) = ("theirs", .local(port: 4000))
        return now
    }
    var stale: ControlError { ControlError(.ruleConflict, "changed", staleEdit: StaleEdit(opened: opened, now: there)) }

    /// Back on screen at once, or opened again from the main screen: the
    /// next save carries what was told, and says so in words.
    @Test(arguments: [false, true])
    func theNextSaveCarriesWhatWasTold(_ kept: Bool) throws {
        let store = panel([opened])
        store.openEdit("r")
        store.form.note = "mine"
        let save = try store.checkForm(newID: { "new" }).get()
        #expect(told(save) == nil)
        let handed = store.handOverForm()
        if kept { store.openSettings() }
        store.saveRefused(save, stale, handed: handed)
        if kept {
            #expect(store.keptForm?.notice.contains(Copy.failure(stale)) == true)
            store.back()
            store.reopenKeptForm()
        }
        #expect(store.form.note == "mine")
        for (language, words) in [(Language.korean, ["메모", "대상", "덮어"]), (.english, ["note", "target", "replace"])] {
            let said = Language.$bound.withValue(language) { store.formFailure } ?? ""
            #expect(words.allSatisfy(said.contains), "\(said)")
        }
        let again = try store.checkForm(newID: { "new" }).get()
        #expect(told(again) == there)
        // Refused for another reason, the answer still stands.
        store.saveRefused(again, ControlError(.settingsWriteFailed, "disk"), handed: store.handOverForm())
        #expect(told(try store.checkForm(newID: { "new" }).get()) == there)
        // The rule opened anew was read as it is now.
        store.back()
        store.openEdit("r")
        #expect(told(try store.checkForm(newID: { "new" }).get()) == nil)
    }

    /// pxs moved the rule to another group, gave its name away and turned it
    /// off: the form is judged with the name and switch of now, and with its
    /// own group.
    @Test func theFormIsJudgedWithWhatItHasNoFieldFor() throws {
        var named = opened
        (named.name, named.group) = ("mine", "a")
        let store = panel([named])
        store.openEdit("r")
        store.form.methods = [.GET]
        var moved = named
        (moved.name, moved.group, moved.enabled) = (nil, "b", false)
        var other = Rule(id: "o", match: .pattern("app.example.com/a", stripPath: false), target: .local(port: 4000))
        (other.name, other.group, other.enabled) = ("mine", "b", false)
        store.situation = AppSituation(status: ControllerStatus(power: .off, rules: [moved, other]), certificate: nil)
        let rule = try store.checkForm(newID: { "new" }).get().rule
        #expect(rule.name == nil && rule.group == "a" && !rule.enabled)
    }

    /// The errors under a form are in the language the settings over it were changed to.
    @Test func errorsAreReworded() throws {
        let store = panel([opened])
        Language.$bound.withValue(.korean) {
            store.openEdit("r")
            store.form.target = "nowhere at all"
            if case .failure(let errors) = store.checkForm(newID: { "new" }) { store.showFormErrors(errors) }
        }
        Language.$bound.withValue(.english) {
            store.jump(to: .settings)
            store.settings.language = .english
            #expect(store.formErrors.of(.target) == [Copy.targetInvalid])
        }
    }
}

import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import ProxySwitchUI
import Testing

/// The Controller refused a save as a match clash and the form came back
/// with that failure under it: choosing methods that end the clash takes it
/// away; a clash that stays, and any other failure, stay until the next save.
@MainActor @Suite struct FormFailureTests {
    func onAPI(_ id: String, _ methods: Set<RuleMethod>) -> Rule {
        Rule(id: id, match: .pattern("app.example.com/api", stripPath: false), target: .local(port: 3000), methods: methods)
    }

    func store(failure clash: MatchClash?) -> PanelStore {
        let original = onAPI("r", [.GET]), writes = onAPI("w", [.POST])
        let store = PanelStore(situation: AppSituation(status: ControllerStatus(power: .off, rules: [original, writes]), certificate: nil))
        store.form = RuleForm(duplicating: original)
        store.form.methods = [.POST]
        store.formRefusal = FormRefusal(save: .add(original, duplicate: true),
                                        error: ControlError(clash == nil ? .settingsWriteFailed : .ruleConflict, "refused", matchClash: clash))
        return store
    }

    @Test func aMethodChangeThatEndsTheClashTakesTheFailureAway() {
        let cleared = store(failure: .sameGroup(onAPI("w", [.POST])))
        cleared.form.methods = [.PUT]
        cleared.formMethodsChanged()
        #expect(cleared.formFailure == nil)

        let still = store(failure: .sameGroup(onAPI("w", [.POST])))
        still.form.methods = [.POST, .PUT]
        still.formMethodsChanged()
        #expect(still.formFailure == Copy.matchClash(.sameGroup(onAPI("w", [.POST]))))
    }

    @Test func anotherFailureStaysThroughAMethodChange() {
        let other = store(failure: nil)
        other.form.methods = [.PUT]
        other.formMethodsChanged()
        #expect(other.formFailure == Copy.failure(ControlError(.settingsWriteFailed, "refused")))
    }
}

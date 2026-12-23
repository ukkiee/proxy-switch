import AppKit
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import ProxySwitchUI
import Testing

/// The form's group field on screen, and the group menu's way to the app.
@MainActor @Suite(.serialized) struct GroupFieldTests {
    static func rule(_ id: String, group: String?, enabled: Bool = true) -> Rule {
        Rule(id: id, enabled: enabled, match: .pattern("\(id).example.com", stripPath: false), target: .local(port: 3000), group: group)
    }

    @Test func aChosenGroupGoesToTheAppAsTheMenuSaidIt() {
        let window = EditorWindow(rules: [Self.rule("a", group: "local"), Self.rule("b", group: "qa", enabled: false)])
        for item in window.store.groupItems { window.store.chooseGroup(item) }
        #expect(window.actions.groupsTurnedOff == ["local"])
        #expect(window.actions.groupsTurnedOn == ["qa"])
    }

    @Test func theFieldsMenuOffersTheSavedGroupsInListOrder() {
        let window = EditorWindow(rules: [Self.rule("a", group: "qa"), Self.rule("b", group: nil), Self.rule("c", group: "local"),
                                          Self.rule("d", group: "qa")])
        #expect(window.store.savedGroups == ["qa", "local"])
    }

    @Test func aRefusedGroupNameUnfoldsAdvanced() async {
        let window = EditorWindow(rules: [Self.rule("a", group: nil)])
        window.store.openEdit("a")
        window.store.form.group = String(repeating: "g", count: 81)
        #expect(!window.store.form.showsAdvanced)
        guard case .failure(let errors) = window.store.checkForm(newID: { "new" }) else {
            Issue.record("saved")
            return
        }
        window.store.showFormErrors(errors)
        #expect(window.store.form.showsAdvanced)
        await window.settle()
        #expect(window.field(holding: window.store.form.group) != nil)
        #expect(window.texts.contains(Copy.groupInvalid))
    }
}

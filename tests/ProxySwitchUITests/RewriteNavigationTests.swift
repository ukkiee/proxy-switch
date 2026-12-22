import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import ProxySwitchUI
import Testing

/// Where a refused save takes the editor, and that its screen saves as the form below it.
@MainActor @Suite struct RewriteNavigationTests {
    func store(_ rules: [Rule]) -> PanelStore {
        PanelStore(situation: AppSituation(status: ControllerStatus(power: .off, rules: rules), certificate: nil))
    }

    let served = Rule(id: "r", match: .pattern("app.example.com/api", stripPath: false), target: .local(port: 3000),
                      responseHeaders: [ResponseHeader(name: "X-A", value: "1")])

    /// An error only in the editor opens its screen on the tab that holds it;
    /// one on the form's own fields keeps the form in view.
    @Test func aRefusedSaveShowsTheEditorWhereItsErrorIs() throws {
        let panel = store([served])
        panel.openEdit("r")
        panel.form.response.headers.append(RewriteRow(name: "Location", value: "/"))
        guard case .failure(let errors) = panel.checkForm(newID: { "new" }) else {
            Issue.record("the save passed")
            return
        }
        panel.showFormErrors(errors)
        #expect(panel.navigation.screen == .rewrites)
        #expect(panel.form.rewriteTab == .response)
        // The editor's screen is over the edit screen, which still saves as an edit of its rule.
        #expect(panel.editingID == "r")
        panel.back()
        #expect(panel.navigation.screen == .edit(ruleID: "r"))

        panel.form.target = "nowhere"
        guard case .failure(let both) = panel.checkForm(newID: { "new" }) else {
            Issue.record("the save passed")
            return
        }
        panel.showFormErrors(both)
        #expect(panel.navigation.screen == .edit(ruleID: "r"))
    }

    /// Under the target, the editor's tab switches and no screen opens.
    @Test func theInlineEditorOnlySwitchesTab() throws {
        let panel = store([])
        panel.openAddRewrite()
        panel.form.pattern = "app.example.com/api"
        panel.form.response.body = RewriteBody(replaces: true)
        guard case .failure(let errors) = panel.checkForm(newID: { "new" }) else {
            Issue.record("the save passed")
            return
        }
        panel.showFormErrors(errors)
        #expect(panel.navigation.screen == .add)
        #expect(panel.form.rewriteTab == .response)
    }

    /// A rule form stays when the panel closes, its editor's screen too.
    @Test func theEditorScreenSurvivesClosingThePanel() {
        var navigation = PanelNavigation()
        navigation.push(.add)
        navigation.push(.rewrites)
        navigation.panelClosed()
        #expect(navigation.screen == .rewrites && navigation.formScreen == .add)
    }

    /// A new row is added once while an unnamed one waits, so pressing
    /// "add" twice does not leave a blank row behind.
    @Test func anUnnamedRowIsReusedByAdd() {
        let panel = store([])
        panel.openAddRewrite()
        let first = panel.addRewriteRow(.cookies, .response)
        #expect(panel.addRewriteRow(.cookies, .response) == first)
        #expect(panel.form.response.cookies.count == 1)
        panel.removeRewriteRow(first, .cookies, .response)
        #expect(panel.form.response.cookies.isEmpty)
    }
}

import AppKit
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import ProxySwitchUI
import Testing

/// What a refused save shows on the form's own screens: its first error is
/// asked for every time, and an error goes once its cause does.
@MainActor @Suite(.serialized) struct EditorErrorTests {
    /// What the app does with a save the form's own check refuses.
    func refuse(_ window: EditorWindow) {
        guard case .failure(let errors) = window.store.checkForm(newID: { "new" }) else {
            Issue.record("the save passed")
            return
        }
        window.store.showFormErrors(errors)
    }

    /// The screens scroll to the first error whenever the count of refused
    /// saves moves. The scroll itself needs a display that is on, so what is
    /// held here is the count: the same error again and the Controller's
    /// refusal move it too.
    @Test(arguments: [true, false])
    func everyRefusedSaveAsksForItsErrorAgain(_ underTarget: Bool) {
        let window = EditorWindow()
        if underTarget { window.store.openAddRewrite() } else { window.store.openAdd() }
        window.store.form.pattern = "app.example.com"
        if !underTarget { window.store.form.target = "3000" }
        window.store.form.request.headers = [RewriteRow(name: "Host", action: .drop)]
        for count in 1...2 {
            refuse(window)
            #expect(window.store.refusedSaves == count)
            #expect(window.store.navigation.screen == (underTarget ? .add : .rewrites))
            if !underTarget { window.store.back() }
        }
        window.store.show(FormRefusal(save: .add(Rule(id: "r", match: .pattern("app.example.com", stripPath: false), target: .local(port: 3000)), duplicate: false),
                                       error: ControlError(.settingsWriteFailed, "refused")))
        #expect(window.store.refusedSaves == 3)
    }

    // MARK: Errors whose cause went away

    func inline(_ fill: (inout RuleForm) -> Void) async -> EditorWindow {
        let window = EditorWindow()
        window.store.openAddRewrite()
        window.store.form.pattern = "app.example.com"
        fill(&window.store.form)
        await window.settle()
        return window
    }

    /// A header the replaced response body clears: keeping the body ends
    /// that error, and the forbidden header beside it is still said.
    @Test func keepingTheBodyEndsOnlyTheErrorItCaused() async throws {
        let window = await inline {
            $0.request.headers = [RewriteRow(name: "Range", value: "bytes=0-9"), RewriteRow(name: "Connection", value: "close")]
            $0.response.body = RewriteBody(replaces: true, text: "{}")
        }
        refuse(window)
        #expect(window.store.formErrors.of(.headers).count == 2)
        window.store.form.response.body.replaces = false
        await window.settle()
        #expect(window.store.formErrors.of(.headers) == [Copy.headerForbidden("Connection")])
    }

    /// One row put right leaves what is said about another row.
    @Test func fixingOneRowLeavesTheOthersError() async throws {
        let window = await inline {
            $0.request.headers = [RewriteRow(name: "Host", value: "x"), RewriteRow(name: "Connection", value: "close")]
        }
        refuse(window)
        window.store.form.request.headers[0].name = "X-Host"
        await window.settle()
        #expect(window.store.formErrors.of(.headers) == [Copy.headerForbidden("Connection")])
    }

    @Test func turningCacheOffBackEndsTheHeadersClashWithIt() async throws {
        let window = EditorWindow()
        window.store.openAdd(pattern: "app.example.com")
        window.store.form.target = "3000"
        window.store.form.cacheOff = true
        window.store.form.response.headers = [RewriteRow(name: "Cache-Control", value: "private")]
        await window.settle()
        refuse(window)
        #expect(window.store.formErrors.any(on: .response))
        window.store.back()
        await window.settle()
        window.store.form.cacheOff = false
        await window.settle()
        #expect(window.store.formErrors.isEmpty)
    }

    /// A Cookie header next to request cookies is said under the cookies and
    /// ends with the header.
    @Test func removingTheCookieHeaderEndsItsClashWithTheCookies() async throws {
        let window = await inline {
            $0.request.headers = [RewriteRow(name: "Cookie", value: "a=1")]
            $0.request.cookies = [RewriteRow(name: "beta", value: "1")]
        }
        refuse(window)
        #expect(window.store.formErrors.of(.cookies).count == 1)
        window.store.form.request.headers = []
        await window.settle()
        #expect(window.store.formErrors.isEmpty)
    }

    /// What is said under the whole form stays while its cause does, and goes with it.
    @Test func anErrorOfTheWholeFormFollowsItsCause() async throws {
        let window = await inline {
            $0.methods = [.GET]
            $0.request.body = RewriteBody(replaces: true, text: "{}")
        }
        refuse(window)
        let said = window.store.formErrors.of(.general)
        #expect(said.count == 1)
        window.store.form.note = "memo"
        await window.settle()
        #expect(window.store.formErrors.of(.general) == said)
        window.store.form.methods = [.GET, .POST]
        await window.settle()
        #expect(window.store.formErrors.isEmpty)
    }

    /// Typing after a refusal never brings up an error the save did not show.
    @Test func typingBringsNoNewError() async throws {
        let window = await inline { $0.request.headers = [RewriteRow(name: "Host", value: "x")] }
        refuse(window)
        let shown = window.store.formErrors
        window.store.form.request.cookies = [RewriteRow(name: "a b", value: "1")]
        window.store.form.response.headers = [RewriteRow(name: "Location", value: "/")]
        window.store.form.request.headers.append(RewriteRow(name: "Connection", value: "close"))
        await window.settle()
        #expect(window.store.formErrors == shown)
    }
}

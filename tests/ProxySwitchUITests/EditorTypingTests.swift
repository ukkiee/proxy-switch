import AppKit
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import ProxySwitchUI
import Testing

/// Typing in the form as AppKit sees it: a syllable still being composed is
/// on screen, so it is in the form whichever way its field goes away, and
/// Return belongs to a body area only while that area has the keys.
@MainActor @Suite(.serialized) struct EditorTypingTests {
    /// The add screen with the editor under the target, both bodies replaced.
    func inline() async -> EditorWindow {
        let window = EditorWindow()
        window.store.openAddRewrite()
        window.store.form.pattern = "app.example.com"
        window.store.form.note = "memo"
        window.store.form.request.headers = [RewriteRow(name: "X-A", value: "one")]
        window.store.form.request.body = RewriteBody(replaces: true, text: "abc")
        window.store.form.response.body = RewriteBody(replaces: true, text: "other")
        await window.settle()
        return window
    }

    /// The editor on its own screen over the add screen.
    func separate() async -> EditorWindow {
        let window = EditorWindow()
        window.store.openAdd(pattern: "app.example.com")
        window.store.form.target = "3000"
        window.store.form.request.body = RewriteBody(replaces: true, text: "abc")
        window.store.openRewrites()
        await window.settle()
        return window
    }

    func composeInBody(_ window: EditorWindow, _ text: String = "한") async throws -> NSTextView {
        let body = try #require(window.body)
        #expect(window.focus(body))
        await window.settle()
        body.moveToEnd()
        body.compose(text)
        #expect(body.hasMarkedText())
        return body
    }

    enum Exit: CaseIterable { case tab, keep, save, close, resign, enlarge, fields }

    @Test(arguments: Exit.allCases)
    func aComposedSyllableInTheBodyStays(_ exit: Exit) async throws {
        let window = await inline()
        let body = try await composeInBody(window)
        #expect(body.string == "abc한")
        switch exit {
        case .tab: window.store.form.rewriteTab = .response
        case .keep: window.store.setReplacesBody(false, .request)
        case .enlarge: window.store.openBodyEditor()
        case .fields: window.store.chooseBodyFormat(.form, .request)
        case .save: #expect(try window.store.checkForm(newID: { "new" }).get().rule.replaceRequestBody?.text == "abc한")
        case .close: window.store.panelClosed()
        case .resign: window.focus(nil)
        }
        await window.settle()
        #expect(window.store.form.request.body.text == "abc한")
        #expect(window.store.form.response.body.text == "other")
        if exit == .enlarge { #expect(window.body?.string == "abc한") }
    }

    /// The same on the enlarged screen, on the way back to the form.
    @Test func aComposedSyllableStaysThroughTheEnlargedScreen() async throws {
        let window = await inline()
        window.store.openBodyEditor()
        await window.settle()
        _ = try await composeInBody(window)
        window.store.back()
        await window.settle()
        #expect(window.store.navigation.screen == .add)
        #expect(window.body?.string == "abc한" && window.store.form.request.body.text == "abc한")
    }

    /// The panel closed over the enlarged screen opens on it again with what was typed.
    @Test func theEnlargedScreenSurvivesClosingThePanel() async throws {
        let window = await inline()
        window.store.openBodyEditor()
        await window.settle()
        _ = try await composeInBody(window)
        window.store.panelClosed()
        await window.settle()
        #expect(window.store.navigation.screen == .bodyEditor && window.store.navigation.formScreen == .add)
        #expect(window.body?.string == "abc한" && window.store.form.request.body.text == "abc한")
    }

    /// Choosing a format writes over the header value being composed, and
    /// the field does not put its own text back when it lets the keys go.
    @Test func aChosenFormatWinsOverAHeaderValueBeingComposed() async throws {
        let window = await inline()
        window.store.form.request.headers = [RewriteRow(name: "Content-Type", value: "odd")]
        await window.settle()
        #expect(window.focus(window.field(holding: "odd")))
        await window.settle()
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.moveToEnd()
        editor.compose("한")
        window.store.chooseBodyFormat(.json, .request)
        await window.settle()
        window.focus(nil)
        await window.settle()
        #expect(window.store.form.request.headers.map(\.value) == ["application/json"])
        #expect(window.field(holding: "application/json") != nil)
    }

    /// A form field's value composes as a header's does, and the row keeps it when another goes.
    @Test func aComposedSyllableInAFormFieldStays() async throws {
        let window = await inline()
        window.store.form.request.body.text = "a=one&b=two"
        window.store.chooseBodyFormat(.form, .request)
        await window.settle()
        #expect(window.body == nil)
        let field = try #require(window.field(holding: "two"))
        #expect(window.focus(field))
        await window.settle()
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.moveToEnd()
        editor.compose("한")
        window.store.chooseBodyFormat(.text, .request)
        await window.settle()
        #expect(window.store.form.request.body.text == "a=one&b=two%ED%95%9C")
        #expect(window.body?.string == "a=one&b=two%ED%95%9C")
    }

    @Test func aComposedSyllableStaysThroughBackAndIsSavedAndReopened() async throws {
        let window = await separate()
        _ = try await composeInBody(window)
        window.store.back()
        await window.settle()
        #expect(window.store.form.request.body.text == "abc한")
        #expect(try window.store.checkForm(newID: { "new" }).get().rule.replaceRequestBody?.text == "abc한")
        window.store.openRewrites()
        await window.settle()
        #expect(window.body?.string == "abc한")
    }

    /// Composing that is called off leaves nothing behind.
    @Test func aCancelledSyllableIsNotKept() async throws {
        let window = await inline()
        let body = try await composeInBody(window)
        body.compose("")
        window.store.form.rewriteTab = .response
        await window.settle()
        #expect(window.store.form.request.body.text == "abc")
    }

    /// A redraw while a syllable is composed leaves the composition alone; a
    /// text set from outside replaces it, and the old syllable does not come back.
    @Test func aRedrawKeepsComposingAndAnOutsideTextReplacesIt() async throws {
        let window = await inline()
        let body = try #require(window.body)
        // Taking the keys redraws the area, here with a syllable already begun.
        #expect(window.focus(body))
        body.moveToEnd()
        body.compose("하")
        await window.settle()
        #expect(body.hasMarkedText() && body.string == "abc하")
        body.compose("한")
        #expect(body.string == "abc한")
        // The size under the area counts what is on screen.
        #expect(window.store.form.request.body.text == "abc한")

        window.store.form.request.body.text = "outside"
        await window.settle()
        #expect(body.string == "outside" && !body.hasMarkedText())
        #expect(window.store.form.request.body.text == "outside")
    }

    /// The one-line fields compose the same way.
    @Test(arguments: [Exit.tab, .save, .close])
    func aComposedSyllableInAOneLineFieldStays(_ exit: Exit) async throws {
        let window = await inline()
        // The row's value goes with its tab; the note stays on screen, and a save reads it.
        let field = try #require(window.field(holding: exit == .tab ? "one" : "memo"))
        #expect(window.focus(field))
        await window.settle()
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.moveToEnd()
        editor.compose("한")
        switch exit {
        case .tab: window.store.form.rewriteTab = .response
        case .save: #expect(try window.store.checkForm(newID: { "new" }).get().rule.note == "memo한")
        default: window.store.panelClosed()
        }
        await window.settle()
        #expect(exit == .tab ? window.store.form.request.headers.map(\.value) == ["one한"] : window.store.form.note == "memo한")
    }

    /// A row's value goes when "remove" is chosen, or with the whole row.
    @Test(arguments: [false, true])
    func aRowThatGoesWhileItsValueIsComposed(_ deleted: Bool) async throws {
        let window = await inline()
        window.store.form.request.headers.append(RewriteRow(name: "X-B", value: "two"))
        await window.settle()
        let field = try #require(window.field(holding: "two"))
        #expect(window.focus(field))
        await window.settle()
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.moveToEnd()
        editor.compose("한")
        if deleted {
            window.store.removeRewriteRow(window.store.form.request.headers[1].id, .headers, .request)
        } else {
            window.store.form.request.headers[1].action = .drop
        }
        await window.settle()
        #expect(window.store.form.request.headers.map(\.value) == (deleted ? ["one"] : ["one", "two한"]))
        #expect(window.store.form.request.headers.last?.action == (deleted ? .set : .drop))
    }

    // MARK: Return

    enum Gone: CaseIterable { case tab, keep, back, otherField, resign, newForm, fields, enlargedAndBack }

    /// Return is the body's while it has the keys, and the save button's
    /// again however the body goes.
    @Test(arguments: Gone.allCases)
    func returnSavesAgainOnceTheBodyIsGone(_ gone: Gone) async throws {
        let window = gone == .back ? await separate() : await inline()
        let body = try #require(window.body)
        #expect(window.focus(body))
        await window.settle()
        #expect(window.store.editingBody)
        window.pressReturn()
        #expect(window.actions.saves == 0)
        switch gone {
        case .tab: window.store.form.rewriteTab = .response
        case .keep: window.store.setReplacesBody(false, .request)
        case .fields: window.store.chooseBodyFormat(.form, .request)
        case .enlargedAndBack:
            window.store.openBodyEditor()
            await window.settle()
            #expect(window.focus(window.body))
            await window.settle()
            #expect(window.store.editingBody)
            window.store.back()
        case .back: window.store.back()
        case .otherField: window.focus(window.field(holding: "memo"))
        case .resign: window.focus(nil)
        case .newForm:
            window.store.back()
            window.store.openAdd()
            #expect(!window.store.editingBody)
        }
        await window.settle()
        #expect(!window.store.editingBody)
        window.pressReturn()
        #expect(window.actions.saves == 1)
    }

    /// One rule's edit screen gives way to another's: the first body area is
    /// taken down once its screen has faded, after the second has the keys.
    /// That late goodbye does not hand Return back to the save button.
    @Test func aLateGoodbyeLeavesTheNextBodyItsReturn() async throws {
        let rules = ["a", "b"].map {
            Rule(id: $0, match: .pattern("\($0).example.com", stripPath: false), target: .passthrough,
                 replaceRequestBody: RequestBodySetting(text: $0))
        }
        let window = EditorWindow(rules: rules)
        window.store.openEdit("a")
        await window.settle()
        let first = try #require(window.body)
        #expect(window.focus(first))
        await window.settle()
        window.store.back()
        window.store.openEdit("b")
        #expect(!window.store.editingBody)
        window.layout()
        let second = try #require(window.bodies.first { $0 !== first })
        #expect(first.window != nil, "the first area is already gone, so nothing comes late")
        #expect(window.focus(second))
        await window.settle()
        #expect(first.window == nil)
        #expect(window.store.editingBody)
        window.pressReturn()
        #expect(window.actions.saves == 0)
        // What the leaving area still said went to neither rule's text.
        #expect(window.store.form.request.body.text == "b")
    }

    private func grouped(_ id: String, _ group: String?) -> Rule {
        Rule(id: id, match: .pattern("\(id).example.com", stripPath: false), target: .local(port: 3000), group: group)
    }

    // MARK: The group field

    /// An edit screen with Advanced open and a syllable still composing in the group field.
    private func composing(rules: [Rule]) async throws -> (window: EditorWindow, editor: NSTextView) {
        let window = EditorWindow(rules: rules)
        window.store.openEdit("a")
        window.store.form.showsAdvanced = true
        window.store.form.group = "seed"
        await window.settle()
        #expect(window.focus(try #require(window.field(holding: "seed"))))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.selectAll(nil)
        editor.compose("한")
        #expect(editor.hasMarkedText())
        return (window, editor)
    }

    @Test func aSaveTakesTheSyllableStillComposing() async throws {
        let (window, _) = try await composing(rules: [grouped("a", nil)])
        #expect(try window.store.checkForm(newID: { "new" }).get().rule.group == "한")
    }

    @Test func foldingAdvancedKeepsTheSyllableStillComposing() async throws {
        let (window, _) = try await composing(rules: [grouped("a", nil)])
        window.store.form.showsAdvanced = false
        await window.settle()
        #expect(window.store.form.group == "한")
    }

    @Test func aChoiceFromTheMenuIsNotOverwrittenByTheSyllableStillComposing() async throws {
        let (window, _) = try await composing(rules: [grouped("a", nil), grouped("b", "demo")])
        window.store.chooseFormGroup("demo")
        await window.settle()
        #expect(window.store.form.group == "demo")
        #expect(window.field(holding: "demo") != nil)
    }
}

import AppKit
import ProxySwitchCore
import ProxySwitchPresentation
import ProxySwitchUI
import Testing

/// The response tab's direct answer and delay, chosen and typed in a hidden
/// window and saved from there.
@MainActor @Suite struct DirectResponseScreenTests {
    /// Puts `text` in a one-line field and reports it as the field does after
    /// keys, then returns what the field shows. The keys are never taken: the
    /// other suites' windows run on this thread too, and a field holding the
    /// keys here disturbs where theirs go.
    @discardableResult
    func type(_ text: String, into field: NSTextField, of window: EditorWindow) async throws -> String {
        field.stringValue = text
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        await window.settle()
        return field.stringValue
    }

    /// The request tab of a direct answer keeps a body's own faults and leaves
    /// out how it would be sent; the server's answer brings that back.
    @Test func theRequestTabOfADirectAnswerDoesNotSayTheBodyGoesOut() async throws {
        let window = EditorWindow()
        let store = window.store
        store.openAddRewrite()
        store.form.pattern = "api.example.com"
        store.form.setReplacesBody(true, .request)
        store.form.chooseBodyFormat(.json, .request)
        store.form.request.body.text = "{"
        let whole = Copy.jsonProblem(.endsEarly, sentType: BodyFormat.json.contentType)
        let fault = String(whole.prefix { $0 != "." }) + "."
        #expect(fault != whole)
        await window.settle()
        #expect(window.texts.contains(whole))

        store.setAnswersDirectly(true)
        await window.settle()
        #expect(window.texts.contains(fault) && !window.texts.contains(whole))
        #expect(window.texts.contains(Copy.directRequestUnused))
        store.openBodyEditor()
        await window.settle()
        #expect(window.texts.contains(fault) && !window.texts.contains(whole))
        store.back()

        store.setAnswersDirectly(false)
        await window.settle()
        #expect(window.texts.contains(whole))
        #expect(window.body?.string == "{")

        // The answer's own body does go out, also a direct one's.
        store.setAnswersDirectly(true)
        store.form.rewriteTab = .response
        store.form.setReplacesBody(true, .response)
        store.form.chooseBodyFormat(.json, .response)
        store.form.response.body.text = "{"
        await window.settle()
        #expect(window.texts.contains(whole))
    }

    @Test func aDirectAnswerWithItsBodyAndDelayIsSavedFromTheScreen() async throws {
        let window = EditorWindow()
        let store = window.store
        store.openAddRewrite()
        store.form.pattern = "api.example.com"
        store.form.targetMode = .passthrough
        store.form.rewriteTab = .response
        await window.settle()
        // Only the rule's own answer is explained under the choice.
        #expect(!window.texts.contains(Copy.answerModeDirectExplained))

        #expect(window.press(Copy.answerModeDirect))
        await window.settle()
        #expect(store.form.answersDirectly)
        #expect(window.texts.contains(Copy.answerModeDirectExplained))
        #expect(window.texts.contains(Copy.directNeedsCORS))

        let status = try #require(window.field(holding: "200"))
        #expect(try await type("5x0 3", into: status, of: window) == "503")
        #expect(store.form.statusText == "503")

        #expect(window.press(Copy.bodyWrite))
        await window.settle()
        let body = try #require(window.body)
        body.insertText("down", replacementRange: NSRange(location: NSNotFound, length: 0))
        await window.settle()

        let delay = try #require(window.fields.first { ($0.placeholderString ?? $0.placeholderAttributedString?.string) == Copy.delayPlaceholder })
        #expect(try await type("2s", into: delay, of: window) == "2s")
        #expect(window.press(Copy.save))
        await window.settle()
        #expect(window.actions.saves == 1)
        guard case .failure(let errors) = store.checkForm(newID: { "new" }) else {
            Issue.record("the save passed with a delay that is no number")
            return
        }
        store.showFormErrors(errors)
        await window.settle()
        #expect(window.texts.contains(Copy.delayNotANumber))

        try await type("1500", into: try #require(window.field(holding: "2s")), of: window)
        #expect(!window.texts.contains(Copy.delayNotANumber))
        let saved = try store.checkForm(newID: { "new" }).get().rule
        #expect(saved.target == .passthrough)
        #expect(saved.forcedStatus == 503)
        #expect(saved.forcedBody == "down")
        #expect(saved.replaceResponseBody == nil)
        #expect(saved.delayMilliseconds == 1500)

        // Back to the server's answer: the typed body is the replacement.
        #expect(window.press(Copy.answerModeServer))
        await window.settle()
        #expect(window.field(holding: "503") == nil)
        #expect(!window.texts.contains(Copy.answerModeDirectExplained))
        let replaced = try store.checkForm(newID: { "new" }).get().rule
        #expect(replaced.replaceResponseBody == "down")
        #expect(replaced.forcedStatus == nil && replaced.forcedBody == nil && replaced.delayMilliseconds == 1500)
    }
}

import AppKit
import ProxySwitchPresentation
import ProxySwitchUI
import Testing

/// The help with typing as AppKit hands the keys over: what the text, the
/// caret and the form hold after them, and what undo makes of each.
@MainActor @Suite(.serialized) struct TypingHelpWindowTests {
    enum Place: CaseIterable { case form, enlarged }

    func editing(_ text: String, _ format: BodyFormat?, in place: Place = .form) async throws -> (EditorWindow, NSTextView) {
        let window = EditorWindow()
        window.store.openAddRewrite()
        window.store.setReplacesBody(true, .request)
        window.store.form.request.body.text = text
        if let format { window.store.chooseBodyFormat(format, .request) }
        if place == .enlarged { window.store.openBodyEditor() }
        await window.settle()
        let body = try #require(window.body)
        #expect(window.focus(body))
        await window.settle()
        body.moveToEnd()
        return (window, body)
    }

    struct Session: Sendable {
        let format: BodyFormat?
        let keys: String
        /// The text at the end, "|" at the caret.
        let text: String
    }

    /// One text a format, typed as a person does: "⏎" is Return, "⌫" is Delete.
    @Test(arguments: Place.allCases, [
        Session(format: nil, keys: "{⏎\"a\": [1, {\"b\": \"c", text: "{\n  \"a\": [1, {\"b\": \"c|\"}]\n}"),
        Session(format: nil, keys: "[1", text: "[1|]"),
        Session(format: .json, keys: "[{\"a\": \"\\\"\"}, [⌫{⏎", text: "[{\"a\": \"\\\"\"}, {\n  |\n}]"),
        Session(format: .javaScript, keys: "f('a', () => {⏎g(`b`)⏎", text: "f('a', () => {\n  g(`b`)\n  |\n})"),
        Session(format: .html, keys: "<div class=\"a\">⏎<br>don't", text: "<div class=\"a\">\n  <br>don't|\n</div>"),
        Session(format: .xml, keys: "<a b='c'><d/>x</a>", text: "<a b='c'><d/>x</a>|"),
        Session(format: .text, keys: "{\"⏎<a>(", text: "{\"\n<a>(|"),
    ])
    func aTextTyped(_ place: Place, _ session: Session) async throws {
        let (window, body) = try await editing("", session.format, in: place)
        body.press(session.keys)
        #expect(body.marked == session.text)
        await window.settle()
        #expect(body.marked == session.text)
        #expect(window.store.form.request.body.text.sameBytes(as: body.string))
    }

    /// A form's body is text on its own screen only.
    @Test func aFormBodyIsLeftAlone() async throws {
        let (window, body) = try await editing("", .form, in: .enlarged)
        body.press("a={\"⏎<b>")
        #expect(body.marked == "a={\"\n<b>|")
        #expect(window.store.form.request.body.text == body.string)
    }

    struct Step: Sendable {
        let format: BodyFormat
        let before: String
        let keys: String
        let after: String
    }

    /// Each key comes back with one undo, apart from what was typed before
    /// it, and goes in again with one redo.
    @Test(arguments: [
        Step(format: .json, before: "[1, |]", keys: "{", after: "[1, {|}]"), Step(format: .json, before: "{|}", keys: "⏎", after: "{\n  |\n}"),
        Step(format: .json, before: "{|", keys: "⏎", after: "{\n  |\n}"), Step(format: .json, before: "{\n  |", keys: "}", after: "{\n}|"),
        Step(format: .json, before: "[|1|]", keys: "[", after: "[[|1|]]"), Step(format: .javaScript, before: "f|", keys: "(", after: "f(|)"),
        Step(format: .html, before: "<p|", keys: ">", after: "<p>|</p>"), Step(format: .html, before: "<p>|</p>", keys: "⏎", after: "<p>\n  |\n</p>"),
        Step(format: .xml, before: "<a><|", keys: "/", after: "<a></a>|"), Step(format: .json, before: "{\r\n  \"a\": [|]\r\n}", keys: "⏎", after: "{\r\n  \"a\": [\r\n    |\r\n  ]\r\n}"),
    ])
    func eachKeyIsOneUndo(_ step: Step) async throws {
        let (window, body) = try await editing("", step.format)
        // Typed, so there is a step before the one looked at. Undo groups by event, and each key is one.
        body.insertText(step.before.replacing("|", with: ""), replacementRange: body.selectedRange())
        body.select(step.before)
        let before = body.string
        await window.settle()
        body.press(step.keys)
        #expect(body.marked == step.after)
        let after = body.string
        await window.settle()
        body.press("x")
        await window.settle()
        body.undoManager?.undo()
        #expect(body.string == after)
        body.undoManager?.undo()
        #expect(body.string == before)
        body.undoManager?.redo()
        #expect(body.string == after)
        await window.settle()
        #expect(window.store.form.request.body.text.sameBytes(as: after))
    }

    @Test func deletingAPairIsOneUndo() async throws {
        let (window, body) = try await editing("", .json)
        body.press("[{")
        #expect(body.marked == "[{|}]")
        await window.settle()
        body.press("⌫")
        #expect(body.marked == "[|]")
        body.undoManager?.undo()
        #expect(body.string == "[{}]")
        body.undoManager?.redo()
        #expect(body.string == "[]")
    }

    /// Only a half put in is passed over, and only until the caret has left the pair.
    @Test func aPairIsForgottenOnceTheCaretLeaves() async throws {
        let (window, body) = try await editing("", .json)
        body.press("[1]")
        #expect(body.marked == "[1]|")
        body.press("]")
        #expect(body.marked == "[1]]|")
        body.press("{a")
        body.moveLeft(nil)
        body.moveRight(nil)
        body.press("}")
        #expect(body.marked == "[1]]{a}|")
        for back in [0, 5] {
            window.store.form.request.body.text = "1, "
            await window.settle()
            body.moveToEnd()
            body.press("{")
            // Before the pair, and past it.
            body.setSelectedRange(NSRange(location: back, length: 0))
            body.setSelectedRange(NSRange(location: 4, length: 0))
            body.press("}")
            #expect(body.marked == "1, {}|}")
            body.press("⌫⌫")
            #expect(body.marked == "1, |}")
        }
    }

    /// Brackets that were there, typed by hand or not, stay when one is deleted or typed again.
    @Test func whatWasThereIsNotTreatedAsAdded() async throws {
        let (_, body) = try await editing("{}", .json)
        body.setSelectedRange(NSRange(location: 1, length: 0))
        body.press("}")
        #expect(body.marked == "{}|}")
        body.select("{|}}")
        body.press("⌫")
        #expect(body.marked == "|}}")
    }

    /// Hangul: the input method finishes the syllable, and the key that ended it comes next.
    @Test(arguments: [("{", "[한{|}]"), ("\"", "[한\"|]"), ("⏎", "[한\n|]"), ("]", "[한]|"), ("⌫", "[|]")])
    func theKeyAfterASyllable(_ key: String, _ after: String) async throws {
        let (window, body) = try await editing("", .json)
        body.press("[")
        for composed in ["ㅎ", "하", "한"] {
            body.compose(composed)
            #expect(body.string == "[\(composed)]")
        }
        await window.settle()
        #expect(body.hasMarkedText())
        body.insertText("한", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(body.marked == "[한|]" && !body.hasMarkedText())
        body.press(key)
        #expect(body.marked == after)
        await window.settle()
        #expect(window.store.form.request.body.text.sameBytes(as: body.string))
    }

    /// A finished composition is what the person composed, an opening half or not.
    @Test func composingIsNotHelped() async throws {
        let (window, body) = try await editing("", .json)
        for finished in ["{", "\"", "["] {
            window.store.form.request.body.text = ""
            await window.settle()
            body.compose(finished)
            #expect(body.string == finished && body.hasMarkedText())
            body.insertText(finished, replacementRange: finished == "[" ? body.markedRange() : NSRange(location: NSNotFound, length: 0))
            #expect(body.marked == finished + "|" && !body.hasMarkedText())
            await window.settle()
        }
        window.store.form.request.body.text = "{}"
        await window.settle()
        body.select("|{}")
        body.compose("{")
        body.press("⏎")
        #expect(body.marked == "{\n|{}")
        body.compose("한")
        #expect(!window.pressShortcut("]", keyCode: 30, .command))
        #expect(body.string == "{\n한{}" && body.hasMarkedText())
    }

    /// Text that comes in otherwise than by a key goes in as it is.
    @Test func whatIsNotTypedIsNotHelped() async throws {
        let (window, body) = try await editing("", .json)
        let board = NSPasteboard(name: NSPasteboard.Name("proxy-switch-typing-help-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        for text in ["{", "\"", "[{"] {
            window.store.form.request.body.text = ""
            await window.settle()
            board.clearContents()
            board.setString(text, forType: .string)
            #expect(body.readSelection(from: board))
            #expect(body.string == text)
            await window.settle()
            window.store.form.request.body.text = ""
            await window.settle()
            // Several characters at once, as dictation gives them.
            body.insertText(text + " ", replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(body.string == text + " ")
            await window.settle()
        }
        // Then keys are helped again.
        body.press("{")
        #expect(body.string == "[{ {}")
        // A replacement elsewhere than the caret, as the accent menu makes.
        body.insertText("[", replacementRange: NSRange(location: 0, length: 1))
        #expect(body.string == "[{ {}")
    }

    /// Undone, or set from outside, a pair is no longer one that was put in.
    @Test func undoAndTextFromOutsideForgetThePair() async throws {
        let (window, body) = try await editing("", .json)
        body.press("{")
        body.undoManager?.undo()
        #expect(body.string.isEmpty)
        body.undoManager?.redo()
        body.select("{|}")
        body.press("}")
        #expect(body.marked == "{}|}")
        window.store.form.request.body.text = ""
        await window.settle()
        body.press("[")
        window.store.form.request.body.text = "[]"
        await window.settle()
        body.select("[|]")
        body.press("]")
        #expect(body.marked == "[]|]")
    }

    @Test func theShortcutsShiftTheChosenLines() async throws {
        let (window, body) = try await editing("a\n  b\nc", .text)
        body.select("|a\n  b|\nc")
        #expect(window.pressShortcut("]", keyCode: 30, .command))
        #expect(body.marked == "|  a\n    b|\nc")
        #expect(window.pressShortcut("[", keyCode: 33, .command) && window.pressShortcut("[", keyCode: 33, .command))
        #expect(body.marked == "|a\nb|\nc")
        #expect(window.store.form.request.body.text == body.string)
        body.undoManager?.undo()
        #expect(body.string == "a\n  b\nc")
        // The keys are the text's only while it has them.
        window.focus(window.fields.first)
        #expect(!window.pressShortcut("]", keyCode: 30, .command))
        #expect(body.string == "a\n  b\nc")
    }
}

extension NSTextView {
    /// The text with "|" at the caret, or around what is selected.
    var marked: String {
        let text = NSMutableString(string: string)
        let selected = selectedRange()
        if selected.length > 0 { text.insert("|", at: selected.upperBound) }
        text.insert("|", at: selected.location)
        return text as String
    }

    /// Selects what stands between the "|"s of `marked`, or puts the caret at the one.
    func select(_ marked: String) {
        let parts = marked.components(separatedBy: "|")
        setSelectedRange(NSRange(location: parts[0].utf16.count, length: parts.count == 3 ? parts[1].utf16.count : 0))
    }

    /// The keys as AppKit hands them to a text view once an input method has passed them on.
    func press(_ keys: String) {
        for key in keys {
            switch key {
            case "⏎": doCommand(by: #selector(insertNewline(_:)))
            case "⌫": doCommand(by: #selector(deleteBackward(_:)))
            default: insertText(String(key), replacementRange: NSRange(location: NSNotFound, length: 0))
            }
        }
    }
}

import AppKit
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import ProxySwitchUI
import Testing

/// The body editor and the form's fields where bytes, undo and room matter.
@MainActor @Suite(.serialized) struct BodyGuardTests {
    static let composed = "\u{AC00}", jamo = "\u{1100}\u{1161}"

    func editing(_ text: String, _ format: BodyFormat? = nil) async throws -> EditorWindow {
        let window = EditorWindow()
        window.store.openAddRewrite()
        window.store.form.pattern = "app.example.com"
        window.store.setReplacesBody(true, .request)
        window.store.form.request.body.text = text
        if let format { window.store.chooseBodyFormat(format, .request) }
        await window.settle()
        return window
    }

    /// Replaces the first character of the focused field with `text`.
    func retype(_ field: NSTextField?, _ text: String, in window: EditorWindow) async throws {
        #expect(window.focus(try #require(field)))
        await window.settle()
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText(text, replacementRange: NSRange(location: 0, length: 1))
        await window.settle()
    }

    // MARK: Bytes

    @Test func layingOutUsesTheBytesOnScreen() async throws {
        let window = try await editing("[\"\(Self.composed)\"]")
        let body = try #require(window.body)
        body.insertText(Self.jamo, replacementRange: NSRange(location: 2, length: 1))
        await window.settle()
        #expect(window.press(Copy.bodyIndent))
        await window.settle()
        #expect(body.string.sameBytes(as: "[\n  \"\(Self.jamo)\"\n]"))
        #expect(window.store.form.request.body.text.sameBytes(as: body.string))
    }

    /// Set from outside to the same syllable in other bytes, the editor shows those.
    @Test func theEditorFollowsAChangeOfBytesAlone() async throws {
        let window = try await editing(Self.composed, .text)
        window.store.form.request.body.text = Self.jamo
        await window.settle()
        #expect(try #require(window.body).string.sameBytes(as: Self.jamo))
    }

    /// Retyped in other bytes of the same letters and undone, a one-line field
    /// saves what it shows. The body's rows, the headers and the note alike.
    @Test func anUndoneOneLineFieldSavesWhatItShows() async throws {
        let window = try await editing("k=가1", .form)
        window.store.form.note = "가2"
        window.store.form.request.headers.append(RewriteRow(name: "X-A", value: "가3"))
        await window.settle()
        func saved() throws -> [String?] {
            guard case .add(let rule, _) = try window.store.checkForm(newID: { "new" }).get() else { return [] }
            return [rule.replaceRequestBody?.text, rule.note, rule.headers.last?.value]
        }
        let before = try saved()
        for text in ["가1", "가2", "가3"] {
            try await retype(window.field(holding: text), Self.jamo, in: window)
            let editor = try #require(window.firstResponder as? NSTextView)
            #expect(editor.string.utf8.count == 7)
            editor.undoManager?.undo()
            await window.settle()
            #expect(editor.string.utf8.count == 4)
        }
        for (one, other) in zip(try saved(), before) { #expect(one?.sameBytes(as: other ?? "") == true, "\(one ?? "") \(other ?? "")") }
    }

    /// Typed in at once after the keys moved from a row with the same value.
    @Test func typingInOneOfTwoLikeRowsLeavesTheOther() async throws {
        let window = try await editing("a=가&b=가", .form)
        let fields = window.fields.filter { $0.stringValue == "가" }
        #expect(window.focus(try #require(fields.first)))
        await window.settle()
        window.focus(fields[1])
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText(Self.jamo + "x", replacementRange: NSRange(location: 0, length: 1))
        await window.settle()
        #expect(window.store.form.request.body.fields.map(\.value) == ["가", "가x"])
        editor.insertText(Self.jamo, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        window.focus(fields[0])
        let first = try #require(window.firstResponder as? NSTextView)
        first.insertText(Self.jamo, replacementRange: NSRange(location: 0, length: 1))
        await window.settle()
        #expect(window.store.form.request.body.fields[0].value == "가" && window.store.form.request.body.text.hasPrefix("a=가&"))
    }

    // MARK: Undo and the keys

    @Test func afterLayingOutUndoIsAtHand() async throws {
        let window = try await editing("{\"a\":1}")
        window.focus(window.field(holding: "app.example.com"))
        await window.settle()
        #expect(window.press(Copy.bodyIndent))
        await window.settle()
        let body = try #require(window.body)
        #expect(window.firstResponder === body)
        body.undoManager?.undo()
        #expect(body.string == "{\"a\":1}")
    }

    @Test func returnIsUndoneApartFromWhatWasTypedBefore() async throws {
        let window = try await editing("", .text)
        let body = try #require(window.body)
        window.focus(body)
        await window.settle()
        body.insertText("a", replacementRange: body.selectedRange())
        body.insertText("b", replacementRange: body.selectedRange())
        // Undo groups what one turn of the run loop did.
        await window.settle()
        body.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await window.settle()
        #expect(body.string == "ab\n")
        body.undoManager?.undo()
        #expect(body.string == "ab")
    }

    // MARK: What is said

    /// With one problem said, another made by typing is said after the pause too.
    @Test func anotherProblemIsSaidAfterThePause() async throws {
        let type = "application/json"
        let window = try await editing("{\n\"a\": 1,,\n}", .json)
        #expect(window.texts.contains(Copy.jsonProblem(.line(2), sentType: type)))
        let body = try #require(window.body)
        body.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        try await Task.sleep(for: .milliseconds(150))
        window.layout()
        #expect(!window.texts.contains(Copy.jsonProblem(.line(1), sentType: type)))
        try await Task.sleep(for: .seconds(1))
        await window.settle()
        #expect(window.texts.contains(Copy.jsonProblem(.line(1), sentType: type)))
        #expect(!window.texts.contains(Copy.jsonProblem(.line(2), sentType: type)))
    }

    /// The button refuses a layout past the limit and says so; an edit takes the words away.
    @Test func aLayoutPastTheLimitIsNotMade() async throws {
        let deep = String(repeating: "[", count: 400) + String(repeating: "]", count: 400)
        let window = try await editing(deep)
        #expect(window.press(Copy.bodyIndent))
        await window.settle()
        guard case .overLimit(let bytes) = JSONLayout(deep) else {
            Issue.record("within the limit")
            return
        }
        let body = try #require(window.body)
        #expect(body.string == deep)
        #expect(window.texts.contains(Copy.bodyIndentOverLimit(bytes: bytes)))
        body.moveToEnd()
        body.insertText(" ", replacementRange: body.selectedRange())
        await window.settle()
        #expect(!window.texts.contains(Copy.bodyIndentOverLimit(bytes: bytes)))
    }

    /// A type of the person's own can be thousands of characters long.
    @Test(arguments: ["{", "a"])
    func aLongTypeTakesNoRoomFromTheEditor(_ text: String) async throws {
        var heights: [CGFloat] = []
        for type in ["application/vnd.api+json", "application/" + String(repeating: "long-", count: 800) + "+json"] {
            let window = try await editing(text)
            window.store.form.request.headers = [RewriteRow(name: "Content-Type", value: type)]
            window.store.openBodyEditor()
            await window.settle()
            heights.append(try #require(window.body?.enclosingScrollView).frame.height)
        }
        // A cut type may still take one line more than a short one.
        #expect(heights[1] > heights[0] - 40, "\(heights)")
    }

    // MARK: Many fields

    static func fields(_ count: Int) -> String { (0..<count).map { "k\($0)=v" }.joined(separator: "&") }

    @Test(arguments: [RewriteBody.fieldLimit, RewriteBody.fieldLimit + 1])
    func tooManyFieldsAreEditedAsText(_ count: Int) async throws {
        let window = try await editing(Self.fields(count), .form)
        #expect((window.body == nil) == (count <= RewriteBody.fieldLimit))
        #expect(window.texts.contains(Copy.formBodyAsText) == (count > RewriteBody.fieldLimit))
    }

    /// Typed down to a few fields, the text is still the one being typed in:
    /// the syllable goes on, Return breaks the line, and the rows wait for the next look.
    @Test(arguments: [false, true])
    func theEditorHoldsWhileTheFieldsGetFewer(_ enlarged: Bool) async throws {
        let window = try await editing(Self.fields(RewriteBody.fieldLimit + 1), .form)
        if enlarged {
            window.store.openBodyEditor()
            await window.settle()
        }
        let body = try #require(window.body)
        window.focus(body)
        await window.settle()
        body.setSelectedRange(NSRange(location: 0, length: body.string.utf16.count))
        for text in ["ㅎ", "하"] {
            body.compose(text)
            await window.settle()
            #expect(window.firstResponder === body && body.hasMarkedText() && body.string == text)
            #expect(window.store.form.request.body.text == text)
        }
        window.pressReturn()
        #expect(window.actions.saves == 0)
        if enlarged { window.store.back() } else {
            window.store.form.rewriteTab = .response
            await window.settle()
            window.store.form.rewriteTab = .request
        }
        await window.settle()
        #expect(window.body == nil && window.field(holding: "하") != nil)
    }

    @Test func theEnlargedTextHoldsWhileTheFieldsGetMore() async throws {
        let window = try await editing(Self.fields(RewriteBody.fieldLimit), .form)
        window.store.openBodyEditor()
        await window.settle()
        let body = try #require(window.body)
        window.focus(body)
        body.moveToEnd()
        body.insertText("&", replacementRange: body.selectedRange())
        body.compose("ㅎ")
        await window.settle()
        #expect(body.hasMarkedText())
        body.compose("하")
        await window.settle()
        #expect(window.store.form.request.body.text.hasSuffix("&하"))
        window.store.back()
        await window.settle()
        #expect(window.texts.contains(Copy.formBodyAsText))
    }

    enum Leaving: CaseIterable { case back, closedThere, closedOnTheForm }

    /// Typed down to one field, then away and back: the form shown again has
    /// the rows, and the text where there are still too many.
    @Test(arguments: Leaving.allCases, [false, true])
    func theFormShownAgainSettlesTheEditor(_ leaving: Leaving, _ onItsOwnScreen: Bool) async throws {
        for (typed, isRows) in [("a=1", true), (Self.fields(RewriteBody.fieldLimit + 2), false)] {
            var rule = Rule(id: "r", match: .pattern("app.example.com", stripPath: false), target: onItsOwnScreen ? .local(port: 3000) : .passthrough)
            rule.headers = [HeaderSetting(name: "Content-Type", value: BodyFormat.form.contentType)]
            rule.replaceRequestBody = RequestBodySetting(text: Self.fields(RewriteBody.fieldLimit + 1))
            let window = EditorWindow(rules: [rule])
            window.store.openEdit("r")
            if onItsOwnScreen { window.store.openRewrites() }
            await window.settle()
            let screen = window.store.navigation.screen
            let body = try #require(window.body)
            window.focus(body)
            body.insertText(typed, replacementRange: NSRange(location: 0, length: body.string.utf16.count))
            await window.settle()
            #expect(window.body === body && window.store.form.request.body.text == typed)
            if leaving != .closedOnTheForm { window.store.jump(to: .settings) }
            if leaving == .back { window.store.back() } else { window.store.panelClosed() }
            await window.settle()
            #expect(window.store.navigation.screen == screen && window.store.form.request.body.text == typed)
            #expect((window.body == nil) == isRows && window.texts.contains(Copy.formBodyAsText) != isRows)
        }
    }

    // MARK: The type sent and what is said of it

    /// The menu and the line under the text say `format`, automatic or chosen.
    func says(_ format: BodyFormat, _ problem: JSONProblem?, automatic: Bool = true, in window: EditorWindow) -> Bool {
        let types = [BodyFormat.json.contentType, BodyFormat.text.contentType, Self.ownType]
        let problems: [JSONProblem] = [.line(1), .trailingComma(line: 1)]
        let said = Set(window.texts).intersection(problems.flatMap { problem in types.map { Copy.jsonProblem(problem, sentType: $0) } })
        return said == Set(problem.map { [Copy.jsonProblem($0, sentType: format.contentType)] } ?? [])
            && window.values.contains(automatic ? Copy.bodyAutomatic(format) : Copy.bodyFormat(format))
    }
    static let ownType = "application/vnd.api+json"

    /// Short of the pause, and past it.
    func beforeThePause(_ window: EditorWindow) async throws {
        try await Task.sleep(for: .milliseconds(160))
        window.layout()
    }
    func afterThePause(_ window: EditorWindow) async throws {
        try await Task.sleep(for: .seconds(1))
        await window.settle()
    }

    /// Chosen while a warning about the text just typed waits: nothing of the type before it is left.
    @Test(arguments: [false, true])
    func aChosenFormatIsSaidAtOnce(_ toAutomatic: Bool) async throws {
        let window = try await editing(toAutomatic ? "[1,]" : "[1x]")
        if toAutomatic { window.store.form.request.headers = [RewriteRow(name: "Content-Type", value: Self.ownType)] }
        try await afterThePause(window)
        let body = try #require(window.body)
        body.insertText(toAutomatic ? "x" : ",", replacementRange: NSRange(location: 2, length: 1))
        try await beforeThePause(window)
        window.store.chooseBodyFormat(toAutomatic ? nil : .json, .request)
        let (format, problem): (BodyFormat, JSONProblem) = toAutomatic ? (.text, .line(1)) : (.json, .trailingComma(line: 1))
        try await beforeThePause(window)
        #expect(says(format, problem, automatic: toAutomatic, in: window))
        try await afterThePause(window)
        #expect(says(format, problem, automatic: toAutomatic, in: window))
    }

    /// Typing that leaves the same problem on the same line can still send another type.
    @Test func theSameProblemUnderAnotherTypeWaitsForThePause() async throws {
        let window = try await editing("[1,]")
        let body = try #require(window.body)
        for (typed, range, before, after) in [("x", NSRange(location: 4, length: 0), BodyFormat.json, BodyFormat.text),
                                              ("", NSRange(location: 4, length: 1), .text, .json)] {
            body.insertText(typed, replacementRange: range)
            try await beforeThePause(window)
            #expect(says(before, .trailingComma(line: 1), in: window))
            try await afterThePause(window)
            #expect(says(after, .trailingComma(line: 1), in: window))
        }
    }

    /// With nothing said yet the menu waits for the warning too; a problem that is gone goes at once.
    @Test func theMenuWaitsWithTheWarningAndNotWithItsEnd() async throws {
        let window = try await editing("1x]")
        let body = try #require(window.body)
        #expect(says(.text, nil, in: window))
        body.insertText("[", replacementRange: NSRange(location: 0, length: 0))
        try await beforeThePause(window)
        #expect(says(.text, nil, in: window))
        try await afterThePause(window)
        #expect(says(.text, .line(1), in: window))
        body.insertText("", replacementRange: NSRange(location: 2, length: 1))
        try await beforeThePause(window)
        #expect(says(.json, nil, in: window))
    }

    /// With no text yet the menu names no format, and none it will not stay at.
    @Test func theFirstTextNamesItsFormatAfterThePause() async throws {
        let window = try await editing("")
        try #require(window.body).insertText("{}", replacementRange: NSRange(location: 0, length: 0))
        try await beforeThePause(window)
        #expect(window.values.contains(Copy.bodyAutomatic(nil)))
        try await afterThePause(window)
        #expect(says(.json, nil, in: window))
    }

    /// The menu and the line under the text say one type, before and after the pause.
    @Test func theMenuAndTheWarningSayOneType() async throws {
        let window = try await editing("[1,]")
        let body = try #require(window.body)
        window.focus(body)
        await window.settle()
        func says(_ format: BodyFormat, _ problem: JSONProblem) -> Bool { self.says(format, problem, in: window) }
        #expect(says(.json, .trailingComma(line: 1)))
        body.insertText("x", replacementRange: NSRange(location: 2, length: 1))
        try await Task.sleep(for: .milliseconds(180))
        window.layout()
        #expect(says(.json, .trailingComma(line: 1)))
        try await Task.sleep(for: .seconds(1))
        await window.settle()
        #expect(says(.text, .line(1)))
        body.insertText(",", replacementRange: NSRange(location: 2, length: 1))
        try await Task.sleep(for: .milliseconds(180))
        window.layout()
        #expect(says(.text, .line(1)))
        try await Task.sleep(for: .seconds(1))
        await window.settle()
        #expect(says(.json, .trailingComma(line: 1)))
    }
}

/// The form under a screen opened from the status item's menu, and the
/// words of a refusal after the language changed.
@MainActor @Suite struct FormUnderSettingsTests {
    let rule = Rule(id: "r", match: .pattern("app.example.com/a", stripPath: false), target: .local(port: 3000))
    func panel() -> PanelStore { PanelStore(situation: AppSituation(status: ControllerStatus(power: .off, rules: [rule]), certificate: nil)) }

    @Test(arguments: [false, true], [false, true])
    func settingsFromTheMenuLeaveAWayBackToTheForm(_ closedThere: Bool, _ inBodyEditor: Bool) {
        let store = panel()
        store.openEdit("r")
        store.form.note = "typed"
        if inBodyEditor { store.openBodyEditor() }
        let screen = store.navigation.screen
        store.jump(to: .settings)
        #expect(store.navigation.screen == .settings)
        // Chosen again, as the update check does, it is not piled up.
        store.jump(to: .settings)
        if closedThere { store.panelClosed() } else { store.back() }
        #expect(store.navigation.screen == screen && store.form.note == "typed")
    }

    @Test func withNoFormTheMenuGoesStraightToSettings() {
        let store = panel()
        store.openLog()
        store.jump(to: .settings)
        #expect(store.navigation.stack == [.main, .settings])
        store.panelClosed()
        #expect(store.navigation.stack == [.main])
    }

    @Test func aHeldFormsReasonIsInTheLanguageItIsShownIn() throws {
        let store = panel()
        let error = ControlError(.ruleConflict, "another rule has this name")
        try Language.$bound.withValue(.korean) {
            store.openEdit("r")
            let save = try store.checkForm(newID: { "new" }).get()
            let handed = store.handOverForm()
            store.openSettings()
            store.saveRefused(save, error, handed: handed)
        }
        let english = Language.$bound.withValue(.english) { (store.keptForm?.reason, Copy.failure(error)) }
        #expect(english.0 == english.1)
        store.back()
        Language.$bound.withValue(.korean) { store.reopenKeptForm() }
        let shown = Language.$bound.withValue(.english) { store.formFailure }
        #expect(shown == english.1)
    }
}

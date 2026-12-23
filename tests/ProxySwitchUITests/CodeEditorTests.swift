import AppKit
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import ProxySwitchUI
import Testing

/// The code editor as AppKit has it: colours stay out of the text, a line
/// break keeps the indentation, and laying out JSON can be undone.
@MainActor @Suite(.serialized) struct CodeEditorTests {
    func editing(_ text: String, _ format: BodyFormat? = nil) async throws -> (EditorWindow, NSTextView) {
        let window = EditorWindow()
        window.store.openAddRewrite()
        window.store.setReplacesBody(true, .request)
        window.store.form.request.body.text = text
        if let format { window.store.chooseBodyFormat(format, .request) }
        await window.settle()
        let body = try #require(window.body)
        #expect(window.focus(body))
        await window.settle()
        return (window, body)
    }

    @Test func returnKeepsTheIndentationAndUndoesAsOne() async throws {
        let (window, body) = try await editing("{\n \t \"a\": 1")
        body.moveToEnd()
        body.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(body.string == "{\n \t \"a\": 1\n \t ")
        #expect(window.store.form.request.body.text == body.string)
        body.undoManager?.undo()
        #expect(body.string == "{\n \t \"a\": 1")
        // Inside the indentation only what is before the caret goes on.
        body.setSelectedRange(NSRange(location: 3, length: 0))
        body.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(body.string == "{\n \n \t \"a\": 1")
    }

    @Test func layingOutIsUndone() async throws {
        let text = "{\"b\":1.0,\"b\":[1e3]}"
        let (window, body) = try await editing(text)
        #expect(window.press(Copy.bodyIndent))
        await window.settle()
        let laidOut = "{\n  \"b\": 1.0,\n  \"b\": [\n    1e3\n  ]\n}"
        #expect(body.string == laidOut && window.store.form.request.body.text == laidOut)
        body.undoManager?.undo()
        await window.settle()
        #expect(body.string == text && window.store.form.request.body.text == text)
    }

    /// Drawn with colours, the text still has one colour and no marks of its own.
    @Test func coloursStayOutOfTheText() async throws {
        let (window, body) = try await editing("{\"a\": [1, true]}")
        body.moveToEnd()
        body.compose("한")
        await window.settle()
        window.draw()
        let storage = try #require(body.textStorage)
        var colours: Set<NSColor> = []
        storage.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let colour = value as? NSColor { colours.insert(colour) }
        }
        #expect(colours == [.labelColor])
        #expect(body.hasMarkedText() && body.string == "{\"a\": [1, true]}한")
        #expect(body.selectedRange().location == body.string.utf16.count)
    }

    /// Steps of a text set from outside would undo into another text.
    @Test func undoDoesNotReachPastATextFromOutside() async throws {
        let (window, body) = try await editing("abc")
        body.moveToEnd()
        body.insertText("def", replacementRange: body.selectedRange())
        window.store.form.request.body.text = "x"
        await window.settle()
        #expect(body.string == "x")
        #expect(body.undoManager?.canUndo == false)
    }

    /// Between its least and its most the area is as tall as the text; past that it scrolls inside.
    @Test func theAreaGrowsWithTheTextUpToItsMost() async throws {
        let (window, body) = try await editing("a")
        var heights: [CGFloat] = []
        for lines in [1, 10, 200] {
            window.store.form.request.body.text = Array(repeating: "a", count: lines).joined(separator: "\n")
            await window.settle()
            heights.append(try #require(body.enclosingScrollView).frame.height)
        }
        #expect(heights[0] == 80 && heights[1] > 80 && heights[1] < heights[2] && heights[2] == 208)
        window.store.openBodyEditor()
        await window.settle()
        #expect(try #require(window.body?.enclosingScrollView).frame.height > 500)
    }

    /// AppKit gives open scroll views the style the system prefers now. One
    /// that takes its width from the text made a layout that never ended, so
    /// this runs in a process of its own, which the alarm ends.
    @Test func aScrollerNeverTakesTheTextsWidth() async {
        await #expect(processExitsWith: .success) {
            alarm(60)
            try await CodeEditorTests.typeUnderAPreferredScroller()
        }
    }

    static func typeUnderAPreferredScroller() async throws {
        let json = "{\n  \"id\": 1,\n  \"name\": \"\",\n  \"on\": true,\n  \"memo\": \"\"\n}"
        for (text, key) in [("\n\n\n\n\n\"", "한"), (json, "한"), (json.replacing("\n", with: "\r\n"), "한"), (json, "🫠"), (String(repeating: "a\n", count: 40) + "\"", "한")] {
            for enlarged in [false, true] {
                let (window, body) = try await CodeEditorTests().editing(text)
                if enlarged {
                    window.store.openBodyEditor()
                    await window.settle()
                }
                let area = try #require(window.body)
                let scroll = try #require(area.enclosingScrollView)
                window.focus(area)
                scroll.scrollerStyle = .legacy
                window.layout()
                area.setSelectedRange(NSRange(location: text.utf16.count - (text.hasSuffix("}") ? (text.contains("\r") ? 4 : 3) : 1), length: 0))
                area.press(key)
                window.layout()
                try #require(scroll.contentView.frame.width == scroll.frame.width)
                try #require(window.store.form.request.body.text.sameBytes(as: area.string) && area.string.utf16.count == text.utf16.count + key.utf16.count)
                _ = body
            }
        }
    }

    /// A problem there at opening is said at once; one made by typing waits
    /// for a pause, and goes with the character that mends it.
    @Test func aProblemIsNotSaidWhileTyping() async throws {
        let (window, body) = try await editing("{\"a\": 1")
        let said = Copy.jsonProblem(.endsEarly, sentType: "text/plain; charset=utf-8")
        #expect(window.texts.contains(said))
        body.moveToEnd()
        body.insertText("}", replacementRange: body.selectedRange())
        await window.settle()
        #expect(!window.texts.contains(said))
        body.deleteBackward(nil)
        try await Task.sleep(for: .milliseconds(150))
        window.layout()
        #expect(!window.texts.contains(said))
        try await Task.sleep(for: .seconds(1))
        await window.settle()
        #expect(window.texts.contains(said))
    }

    /// A row that only takes a name away gives the name the value's room.
    @Test func aRowWithoutAValueWidensItsName() async throws {
        let window = EditorWindow()
        window.store.openAddRewrite()
        window.store.form.request.headers = [RewriteRow(name: "X-Set", value: "1"), RewriteRow(name: "X-Drop", action: .drop)]
        await window.settle()
        let set = try #require(window.field(holding: "X-Set")).frame.width
        let drop = try #require(window.field(holding: "X-Drop")).frame.width
        #expect(set < 110 && drop > 200)
        window.store.form.request.headers[1].action = .set
        await window.settle()
        #expect(window.field(holding: "X-Drop")?.frame.width == set)
    }

    /// Every colour of the editor reads on the ground it is drawn on: the
    /// panel's surface under the box's and the area's tint, and without the box.
    @Test func everyColourReadsOnItsGround() {
        let pairs = SyntaxSpan.Kind.allCases.map { ("\($0)", SyntaxColors.pair($0)) }
            + [("line number", SyntaxColors.lineNumber), ("problem line", SyntaxColors.problemLine)]
        for boxTint in [0, 0.04] {
            let dark = SRGB(white: SurfaceLook.surfaceWhiteDark).mixed(with: SRGB(white: 1), boxTint).mixed(with: SRGB(white: 1), 0.06)
            let light = SRGB(white: SurfaceLook.surfaceWhiteLight).mixed(with: SRGB(white: 0), boxTint).mixed(with: SRGB(white: 0), 0.06)
            for (name, pair) in pairs {
                #expect(pair.onDark.contrast(with: dark) >= 4.5, "\(name) on dark")
                #expect(pair.onLight.contrast(with: light) >= 4.5, "\(name) on light")
            }
        }
    }
}

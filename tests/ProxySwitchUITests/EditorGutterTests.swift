import AppKit
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
@testable import ProxySwitchUI
import Testing

/// The room left of a body's text: as wide as its line numbers need, and the
/// same with a warning or without.
@MainActor @Suite(.serialized) struct EditorGutterTests {
    typealias Place = TypingHelpWindowTests.Place

    private static let digit = ("0" as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)]).width

    /// Where the text's first letter starts, or would in an empty area, from the area's left edge.
    private func start(_ view: NSTextView) throws -> CGFloat {
        let manager = try #require(view.layoutManager), container = try #require(view.textContainer)
        manager.ensureLayout(for: container)
        // An empty text has no glyph to measure, only the line its caret is on.
        let line = manager.numberOfGlyphs == 0 ? manager.extraLineFragmentUsedRect : manager.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil)
        try #require(line.height > 0)
        return view.textContainerOrigin.x + line.minX + container.lineFragmentPadding
    }

    private func lines(_ count: Int) -> String { Array(repeating: "a", count: count).joined(separator: "\n") }

    private func editing(_ text: String, _ format: BodyFormat = .text, in place: Place) async throws -> (EditorWindow, NSTextView) {
        try await TypingHelpWindowTests().editing(text, format, in: place)
    }

    /// 5 to 6 points before the number and about 6 after it.
    private func expectRoom(for digits: Int, _ view: NSTextView, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let beside = try start(view) - CGFloat(digits) * Self.digit
        #expect(beside >= 11 && beside <= 13, "\(digits) digits: \(beside)", sourceLocation: sourceLocation)
    }

    @Test(arguments: Place.allCases)
    func theTextStartsRightAfterItsLineNumbers(_ place: Place) async throws {
        for (count, digits) in [(1, 1), (9, 1), (10, 2), (99, 2), (100, 3)] {
            let (_, body) = try await editing(lines(count), in: place)
            try expectRoom(for: digits, body)
        }
    }

    @Test(arguments: Place.allCases)
    func bothGraphQLAreasFollowTheirOwnLines(_ place: Place) async throws {
        let variables = "{\n" + (1...9).map { "\"v\($0)\": \($0)" }.joined(separator: ",\n") + "\n}"
        let window = try await GraphQLEditorTests().editing("", in: place)
        let (query, below) = try GraphQLEditorTests().areas(window)
        window.focus(below)
        below.insertText(variables, replacementRange: below.selectedRange())
        await window.settle()
        try expectRoom(for: 1, query)
        try expectRoom(for: 2, below)
    }

    /// The part of the area left of `x`, on line `number`, as drawn.
    private func picture(_ view: CodeTextView, line number: Int, upTo x: CGFloat) throws -> Data {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let manager = try #require(view.layoutManager)
        let row = manager.lineFragmentRect(forGlyphAt: (number - 1) * 2, effectiveRange: nil).offsetBy(dx: 0, dy: view.textContainerOrigin.y)
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        let image = try #require(bitmap.cgImage?.cropping(to: CGRect(x: 0, y: row.minY * scale, width: x * scale, height: row.height * scale)))
        return try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    /// Drawn alike on two lines, the sign cannot have their numbers with it.
    @Test func aWarningStandsInForItsNumberAndMovesNothing() async throws {
        let (_, body) = try await editing(lines(5), in: .form)
        let view = try #require(body as? CodeTextView)
        let before = try start(view)
        let numbers = (try picture(view, line: 2, upTo: before), try picture(view, line: 3, upTo: before))
        #expect(numbers.0 != numbers.1)
        view.problemLine = 2
        #expect(try start(view) == before)
        let second = try picture(view, line: 2, upTo: before)
        #expect(second != numbers.0)
        view.problemLine = 3
        #expect(try picture(view, line: 3, upTo: before) == second)
        view.problemLine = nil
        #expect(try start(view) == before)
        #expect(try picture(view, line: 2, upTo: before) == numbers.0)
    }

    /// The same through the form, where the warning comes and goes with the text.
    @Test func brokenJSONStartsWhereMendedJSONDoes() async throws {
        let (window, body) = try await editing("{\n  \"a\": 1\n  \"b\": 2\n}", .json, in: .form)
        let view = try #require(body as? CodeTextView)
        #expect(view.problemLine != nil)
        let broken = try start(view)
        window.store.form.request.body.text = "{\n  \"a\": 1,\n  \"b\": 2\n}"
        await window.settle()
        #expect(view.problemLine == nil)
        #expect(try start(view) == broken)
    }

    /// The caret's own line shows in the part of the text on screen.
    private func expectCaretShown(_ view: NSTextView, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let manager = try #require(view.layoutManager)
        let end = view.selectedRange().upperBound
        // At the end of a text without a line break after it, the caret is on the last letter's line.
        let line = end < view.string.utf16.count || !view.string.hasSuffix("\n")
            ? manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: min(end, view.string.utf16.count - 1)), effectiveRange: nil) : manager.extraLineFragmentRect
        #expect(view.visibleRect.insetBy(dx: 0, dy: -1).contains(NSPoint(x: view.visibleRect.midX, y: line.midY + view.textContainerOrigin.y)),
                "\(line) in \(view.visibleRect)", sourceLocation: sourceLocation)
    }

    /// One line more than the digits hold: the text moves by a digit, and by
    /// one back when undone. In a process of its own, which the alarm ends: a
    /// width that changes while typing is where a layout could go round without end.
    @Test func aDigitMoreMovesOnlyTheText() async {
        await #expect(processExitsWith: .success) {
            alarm(60)
            try await EditorGutterTests().crossEveryDigit()
        }
    }

    func crossEveryDigit() async throws {
        // Long enough to wrap, so the narrower width lays every line out anew.
        let long = String(repeating: "word ", count: 30)
        // The first area of a process scrolls short of its caret after Return, whatever the digits do.
        let (first, area) = try await editing(Array(repeating: long, count: 5).joined(separator: "\n"), in: .form)
        area.moveToEnd()
        area.press("⏎")
        await first.settle()
        for place in Place.allCases {
            for (count, digits) in [(9, 1), (99, 2)] {
                let text = Array(repeating: long, count: count).joined(separator: "\n")
                let (window, body) = try await editing(text, in: place)
                let before = try start(body)
                body.moveToEnd()
                body.scrollRangeToVisible(body.selectedRange())
                await window.settle()
                body.press("⏎")
                try #require(body.string == text + "\n" && body.selectedRange() == NSRange(location: text.utf16.count + 1, length: 0))
                await window.settle()
                try expectCaretShown(body)
                try #require(abs(start(body) - before - Self.digit) <= 1)
                await window.settle()
                body.undoManager?.undo()
                try #require(body.string == text && body.selectedRange() == NSRange(location: text.utf16.count, length: 0))
                await window.settle()
                try expectCaretShown(body)
                try #require(start(body) == before)
                await window.settle()
                body.undoManager?.redo()
                await window.settle()
                try #require(body.string == text + "\n" && body.selectedRange() == NSRange(location: text.utf16.count + 1, length: 0))
                try expectCaretShown(body)
                try #require(abs(start(body) - before - Self.digit) <= 1)
                try expectRoom(for: digits + 1, body)

                // A syllable composed over the lines past the ninth takes a digit away while it is unfinished.
                body.setSelectedRange(NSRange(location: text.utf16.count - 1, length: 2))
                body.compose("하")
                body.compose("한")
                await window.settle()
                try #require(body.hasMarkedText())
                try #require(start(body) == before)
                let composed = String(text.dropLast()) + "한"
                try #require(body.string == composed && window.store.form.request.body.text == composed)
                try #require(body.selectedRange() == NSRange(location: composed.utf16.count, length: 0))
            }
        }
    }
}

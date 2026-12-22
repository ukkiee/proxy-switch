import Foundation
@testable import ProxySwitchPresentation
import Testing

/// What each key makes of a text. "|" stands for the caret, two of them for
/// what is selected.
@Suite struct TypingHelpTests {
    struct Case: Sendable, CustomTestStringConvertible {
        let syntax: BodyFormat
        let before: String
        let key: String
        /// Nil when the key is left to do what it always does.
        let after: String?

        init(_ syntax: BodyFormat, _ before: String, _ key: String, _ after: String?) {
            (self.syntax, self.before, self.key, self.after) = (syntax, before, key, after)
        }
        var testDescription: String { "\(syntax) \(before.debugDescription) \(key.debugDescription)" }
    }

    static func read(_ marked: String) -> (text: String, selection: Range<Int>) {
        let parts = marked.components(separatedBy: "|")
        let start = parts[0].utf16.count
        return (parts.joined(), start..<(start + (parts.count == 3 ? parts[1].utf16.count : 0)))
    }

    static func mark(_ units: [UInt16], _ selection: Range<Int>) -> String {
        func text(_ range: Range<Int>) -> String { String(decoding: units[range], as: UTF16.self) }
        let end = text(selection.upperBound..<units.count)
        return text(0..<selection.lowerBound) + "|" + (selection.isEmpty ? "" : text(selection) + "|") + end
    }

    static func press(_ item: Case, isAutomatic: Bool = false) -> String? {
        let (text, selection) = read(item.before)
        let code = CodeText(text, item.syntax, isAutomatic: isAutomatic)
        let edit = switch item.key {
        case "\n": code.breakingLine(over: selection)
        case "in": code.shiftingLines(over: selection, .inward)
        case "out": code.shiftingLines(over: selection, .outward)
        default: code.typing(item.key.utf16.first!, over: selection)
        }
        guard let edit else { return nil }
        var units = code.units
        units.replaceSubrange(edit.range, with: Array(edit.text.utf16))
        return mark(units, edit.selection)
    }

    @Test(arguments: [
        Case(.json, "|", "{", "{|}"), Case(.json, "[|]", "[", "[[|]]"), Case(.json, "{|}", "\"", "{\"|\"}"),
        Case(.json, "{\"a\": |, \"b\": 1}", "\"", "{\"a\": \"|\", \"b\": 1}"), Case(.json, "{\"a\": | }", "{", "{\"a\": {|} }"),
        Case(.json, "|\n1", "[", "[|]\n1"), Case(.json, "|\r\n1", "[", "[|]\r\n1"), Case(.json, "|:1", "\"", "\"|\":1"),
        // Not a pair of JSON's.
        Case(.json, "|", "(", nil), Case(.json, "|", "'", nil), Case(.json, "|", "a", nil), Case(.json, "|", "}", nil),
        // Something to hold follows.
        Case(.json, "|1", "{", nil), Case(.json, "|\"a\"", "[", nil), Case(.json, "|{}", "[", nil),
        // Inside a quoted text, closed or not, a key's included.
        Case(.json, "\"a|\"", "{", nil), Case(.json, "{\"a |\": 1}", "[", nil), Case(.json, "\"a |", "[", nil), Case(.json, "[\"a |\n]", "\"", nil),
        Case(.json, "[\"a\"|]", "[", "[\"a\"[|]]"), Case(.json, "\"a\\\" |", "{", nil),
        // After a word or a backslash.
        Case(.json, "a|", "\"", nil), Case(.json, "한|", "\"", nil), Case(.json, "\\|", "\"", nil), Case(.json, "한|", "{", "한{|}"),
        Case(.javaScript, "f|", "(", "f(|)"), Case(.javaScript, "x = |;", "'", "x = '|';"), Case(.javaScript, "x = |", "`", "x = `|`"),
        Case(.javaScript, "f(|)", "{", "f({|})"), Case(.javaScript, "x = |", "\"", "x = \"|\""), Case(.javaScript, "don|", "'", nil),
        Case(.javaScript, "// a |", "{", nil), Case(.javaScript, "// a |", "'", nil), Case(.javaScript, "/* | */", "(", nil), Case(.javaScript, "/* */|", "(", "/* */(|)"),
        Case(.javaScript, "// a\n|", "(", "// a\n(|)"), Case(.javaScript, "`a\n|`", "{", nil), Case(.javaScript, "x = /a |/", "(", nil), Case(.javaScript, "x = /a/|", "(", "x = /a/(|)"),
        Case(.html, "<a href=|>", "\"", "<a href=\"|\">"), Case(.html, "<a href=|/>", "'", "<a href='|'/>"), Case(.html, "<a href=|", "\"", "<a href=\"|\""),
        Case(.html, "it |", "\"", nil), Case(.html, "<p>|</p>", "\"", nil), Case(.html, "<p |", "{", nil), Case(.html, "<a b='|'>", "\"", nil),
        Case(.html, "<!-- | -->", "\"", nil), Case(.html, "<script>|</script>", "\"", nil), Case(.html, "<style><a |</style>", "\"", nil), Case(.html, "</p |", "\"", nil),
        Case(.html, "<p < |", "\"", nil), Case(.xml, "<a b=|>", "\"", "<a b=\"|\">"), Case(.xml, "<a>|</a>", "\"", nil), Case(.xml, "<![CDATA[<a |]]>", "'", nil),
        Case(.text, "|", "{", nil), Case(.text, "|", "\"", nil), Case(.text, "|a|", "{", nil), Case(.form, "|", "{", nil), Case(.form, "a=|", "\"", nil),
    ])
    func closingHalves(_ item: Case) { #expect(Self.press(item) == item.after) }

    @Test(arguments: [
        Case(.json, "[|1, 2|]", "[", "[[|1, 2|]]"), Case(.json, "|abc|", "\"", "\"|abc|\""), Case(.javaScript, "|a\nb|", "(", "(|a\nb|)"), Case(.javaScript, "|a|", "`", "`|a|`"),
        Case(.html, "<a b=|c d|>", "'", "<a b='|c d|'>"), Case(.html, "|word|", "\"", nil), Case(.html, "<a |b><i |c>", "\"", nil), Case(.xml, "<a b=|c|/>", "\"", "<a b=\"|c|\"/>"),
        Case(.json, "|abc|", "}", nil), Case(.json, "|  |", "{", nil), Case(.javaScript, "|'|a'", "\"", nil),
    ])
    func wrapping(_ item: Case) { #expect(Self.press(item) == item.after) }

    @Test(arguments: [
        Case(.json, "{|}", "\n", "{\n  |\n}"), Case(.json, "  [|]", "\n", "  [\n    |\n  ]"), Case(.json, "{ | }", "\n", "{ \n  |\n}"), Case(.javaScript, "f(|)", "\n", "f(\n  |\n)"),
        Case(.json, "{\r\n  \"a\": {|}\r\n}", "\n", "{\r\n  \"a\": {\r\n    |\r\n  }\r\n}"),
        Case(.json, "{\n\t\"a\": {|}\n}", "\n", "{\n\t\"a\": {\n\t\t|\n\t}\n}"), Case(.json, "[{|},\n\t1]", "\n", "[{\n\t|\n},\n\t1]"),
        Case(.json, "{|\"a\": 1}", "\n", "{\n  |\"a\": 1}"), Case(.json, "{|abc|}", "\n", "{\n  |\n}"),
        Case(.json, "  \"a\": 1,|", "\n", "  \"a\": 1,\n  |"), Case(.json, " | {}", "\n", " \n | {}"), Case(.json, "{}|", "\n", "{}\n|"),
        // Nothing closes the bracket.
        Case(.json, "{|", "\n", "{\n  |\n}"), Case(.json, "{|  \n", "\n", "{\n  |\n}\n"), Case(.json, "[{|\n]", "\n", "[{\n  |\n}\n]"),
        Case(.json, "{|\n  \"}\": 1", "\n", "{\n  |\n}\n  \"}\": 1"), Case(.javaScript, "if (a) {| \n// }", "\n", "if (a) {\n  |\n}\n// }"),
        Case(.json, "{\n  \"a\": {|\n}", "\n", "{\n  \"a\": {\n    |\n  }\n}"),
        // Something does, or it cannot be told.
        Case(.json, "{|\n}", "\n", "{\n  |\n}"), Case(.json, "{|\n  \"a\": 1\n}", "\n", "{\n  |\n  \"a\": 1\n}"),
        Case(.json, "{\n  \"a\": {|\n  }\n", "\n", "{\n  \"a\": {\n    |\n  }\n"),
        Case(.json, "{|\n  \"a}", "\n", "{\n  |\n  \"a}"), Case(.javaScript, "{|\n/* }", "\n", "{\n  |\n/* }"),
        // Brackets that are text.
        Case(.json, "\"{|}\"", "\n", "\"{\n|}\""), Case(.javaScript, "// {|", "\n", "// {\n|"), Case(.text, "{|}", "\n", "{\n|}"), Case(.form, " {|", "\n", " {\n |"),
        Case(.html, "({|", "\n", "({\n|"), Case(.html, "<script>f({|})</script>", "\n", "<script>f({\n  |\n})</script>"), Case(.html, "<script>\nif (a) {|\n</script>}", "\n", "<script>\nif (a) {\n  |\n}\n</script>}"),
        Case(.html, " <ul class='a'>|</ul>", "\n", " <ul class='a'>\n   |\n </ul>"), Case(.html, "<P>|</p>", "\n", "<P>\n  |\n</p>"), Case(.html, "<p>|</b>", "\n", "<p>\n|</b>"),
        Case(.html, "<p>a|</p>", "\n", "<p>a\n|</p>"), Case(.html, "</p>|</p>", "\n", "</p>\n|</p>"), Case(.html, "<script>|</script>", "\n", "<script>\n  |\n</script>"),
        Case(.xml, "<a>|</a>", "\n", "<a>\n  |\n</a>"), Case(.xml, "<A>|</a>", "\n", "<A>\n|</a>"),
    ])
    func lineBreaks(_ item: Case) { #expect(Self.press(item) == item.after) }

    @Test(arguments: [
        Case(.json, "{\n  \"a\": [\n    1\n    |", "]", "{\n  \"a\": [\n    1\n  ]|"), Case(.json, "{\n  |  ", "}", "{\n}|  "), Case(.javaScript, "\tf(\n|", ")", "\tf(\n\t)|"),
        // The nearest bracket of its kind, past one of another left open.
        Case(.javaScript, "{\n  (\n    |", "}", "{\n  (\n}|"), Case(.json, "{\n  \"}\": 1\n  |", "}", "{\n  \"}\": 1\n}|"),
        Case(.json, "{\n|", "}", nil), Case(.json, "{\n  1|", "}", nil), Case(.json, "{\n  |1", "}", nil), Case(.json, "  |", "}", nil),
        Case(.javaScript, "{\n`\n  |", "}", nil), Case(.javaScript, "{\n/*\n  |*/", "}", nil), Case(.text, "{\n  |", "}", nil), Case(.xml, "{\n  |", "}", nil),
        Case(.html, "{\n<script>\n  {\n    |</script>", "}", nil), Case(.html, "<script>\n  {\n    |\n</script>", "}", "<script>\n  {\n  }|\n</script>"),
    ])
    func closingLines(_ item: Case) { #expect(Self.press(item) == item.after) }

    @Test(arguments: [
        Case(.html, "<div|", ">", "<div>|</div>"), Case(.html, "<div class=\"a\"|", ">", "<div class=\"a\">|</div>"), Case(.html, "<Div|\n<p></p>", ">", "<Div>|</Div>\n<p></p>"), Case(.html, "<a b=c|", ">", "<a b=c>|</a>"),
        Case(.html, "<br|", ">", nil), Case(.html, "<IMG src='a'|", ">", nil), Case(.xml, "<br|", ">", "<br>|</br>"), Case(.xml, "<ns:a-b|", ">", "<ns:a-b>|</ns:a-b>"), Case(.xml, "<한|", ">", "<한>|</한>"),
        Case(.html, "<div /|", ">", nil), Case(.html, "<!-- a|", ">", nil), Case(.html, "<!DOCTYPE html|", ">", nil), Case(.xml, "<?xml version='1.0'?|", ">", nil), Case(.html, "</div|", ">", nil),
        Case(.html, "<div|</div>", ">", nil), Case(.html, "<DIV|</div>", ">", nil), Case(.xml, "<A|</a>", ">", "<A>|</A></a>"), Case(.html, "<b|</body>", ">", "<b>|</b></body>"),
        Case(.html, "<div title=\"a|\"", ">", nil), Case(.html, "<div title=\"a|", ">", nil), Case(.html, "a |", ">", nil), Case(.html, "a <|", ">", nil), Case(.html, "<p>a|", ">", nil), Case(.html, "<div|>", ">", nil),
        Case(.html, "<script>if (a|", ">", nil), Case(.html, "<script>a <b|</script>", ">", nil), Case(.html, "<style>a <b|", ">", nil), Case(.html, "<style>a <b|</style>", ">", nil),
        Case(.html, "<script|", ">", "<script>|</script>"), Case(.html, "<script></script><b|", ">", "<script></script><b>|</b>"),
        Case(.html, "<div><p>a<|", "/", "<div><p>a</p>|"), Case(.html, "<div><p>a</p><|", "/", "<div><p>a</p></div>|"), Case(.html, "<div><br><img /><|", "/", "<div><br><img /></div>|"),
        Case(.html, "<div><p>a<|\n</div>", "/", "<div><p>a</p>|\n</div>"), Case(.html, "<div>a<|</div>", "/", nil), Case(.html, "<div><div>a<|</div>", "/", nil), Case(.html, "<div><b>a<|</div>", "/", "<div><b>a</b>|</div>"),
        Case(.html, "<div>a<| <div></div>", "/", "<div>a</div>| <div></div>"), Case(.html, "a<|", "/", nil), Case(.html, "<p><|p>", "/", nil), Case(.html, "<p>|", "/", nil), Case(.html, "<p><!-- <|", "/", nil), Case(.html, "<p a='<|'>", "/", nil),
        Case(.html, "<div><script>a()<|", "/", "<div><script>a()</script>|"), Case(.html, "<div><script>a<|</script>", "/", nil), Case(.html, "<script>'<|", "/", nil),
        Case(.xml, "<a><B/><c><|", "/", "<a><B/><c></c>|"), Case(.xml, "<a></A><|", "/", "<a></A></a>|"), Case(.json, "<a|", ">", nil), Case(.text, "<a><|", "/", nil),
    ])
    func tags(_ item: Case) { #expect(Self.press(item) == item.after) }

    @Test(arguments: [
        Case(.json, "a|b", "in", "  a|b"), Case(.json, "|a", "in", "  |a"), Case(.text, "|a\n\nb|\nc", "in", "|  a\n\n  b|\nc"), Case(.json, "a\n|b\n|c", "in", "a\n|  b\n|c"),
        Case(.form, "\ta\nb|", "in", "\ta\n\tb|"), Case(.json, "|\n", "in", "  |\n"), Case(.json, "x|a\r\nb|", "in", "  x|a\r\n  b|"),
        Case(.json, "    a|", "out", "  a|"), Case(.json, " |a", "out", "|a"), Case(.json, "|  a", "out", "|a"), Case(.json, "\t\ta|\n", "out", "\ta|\n"), Case(.json, "a|", "out", nil),
        Case(.json, "  |a\n b\nc|", "out", "|a\nb\nc|"), Case(.json, " | a|", "out", "|a|"),
    ])
    func shiftedLines(_ item: Case) { #expect(Self.press(item) == item.after) }

    /// Automatic reads as text until the key that makes it JSON.
    @Test(arguments: [
        Case(.text, "|", "{", "{|}"), Case(.text, " \n|", "[", " \n[|]"), Case(.text, "\u{FEFF}|", "{", "\u{FEFF}{|}"), Case(.text, "a |", "{", nil), Case(.text, "|", "\"", nil), Case(.text, "|a|", "{", "{|a|}"), Case(.text, " |1|\n", "[", " [|1|]\n"), Case(.text, "a |1|", "[", nil),
        Case(.text, "{|", "\n", "{\n  |\n}"),
    ])
    func automatic(_ item: Case) { #expect(Self.press(item, isAutomatic: true) == item.after) }

    /// Past what is read, quotes and brackets are not known; the indentation is.
    @Test func pastTheLimitOnlyIndentationIsKept() {
        let long = " {" + String(repeating: "a", count: BodyReading.limit)
        let code = CodeText(long, .json)
        let end = code.units.count
        #expect(code.typing(CodeText.unit("{"), over: end..<end) == nil && code.typing(CodeText.unit("\""), over: 1..<end) == nil)
        #expect(code.breakingLine(over: 2..<2) == TypingEdit(2..<2, Array("\n ".utf16), caret: 4))
        #expect(CodeText(String(long.prefix(BodyReading.limit)), .json).breakingLine(over: 2..<2).text == "\n   ")
    }

    @Test func aPairIsKnownWhileTheCaretIsInsideIt() {
        var added = AddedPairs()
        added.add(.init(open: 2, close: 3..<4))
        added.textChanged(3..<3, to: 5)
        #expect(added.all == [.init(open: 2, close: 8..<9)])
        added.textChanged(0..<1, to: 0)
        added.selectionChanged(to: 2..<7)
        #expect(added.all == [.init(open: 1, close: 7..<8)])
        added.textChanged(8..<9, to: 0)
        #expect(added.all == [.init(open: 1, close: 7..<8)])
        for outside in [1..<1, 8..<8, 0..<3, 2..<8] {
            var moved = added
            moved.selectionChanged(to: outside)
            #expect(moved.all.isEmpty)
        }
        for touching in [1..<2, 7..<8, 0..<3] {
            var changed = added
            changed.textChanged(touching, to: 1)
            #expect(changed.all.isEmpty)
        }
    }

    /// Lines moved by the shortcuts take their pairs along, whole tags included.
    @Test func shiftedLinesTakeTheirPairsAlong() throws {
        let code = CodeText("  <a>\n  <b>x</b>\n  </a>", .xml)
        var added = AddedPairs()
        added.add(.init(open: 4, close: 19..<23))
        added.add(.init(open: 10, close: 12..<16))
        let inward = try #require(code.shiftingLines(over: 11..<12, .inward))
        #expect(added.after(inward).all == [.init(open: 4, close: 21..<25), .init(open: 12, close: 14..<18)])
        let outward = try #require(code.shiftingLines(over: 11..<12, .outward))
        #expect(added.after(outward).all == [.init(open: 4, close: 17..<21), .init(open: 8, close: 10..<14)])
    }

    /// The colours of JSON know no comments; only the help reads them.
    @Test func jsonCommentsAreReadForTheHelpAlone() {
        let units = Array("[1] // [\n/* { */".utf16)
        #expect(!SyntaxSpans.find(units, .json).contains { $0.kind == .comment })
        #expect(CodeText("[1] // [", .json).spans == SyntaxSpans.find(Array("[1] // [".utf16), .json))
        #expect(SyntaxSpans.find(units, .json, jsonComments: true).filter { $0.kind == .comment }.map(\.range) == [4..<8, 9..<16])
    }

    /// Typed over is what was put in, and nothing else.
    @Test func onlyAnAddedHalfIsTypedOver() {
        let quoted = CodeText("[\"\\\"]", .json)
        var added = AddedPairs()
        let end = CodeText("{}", .json)
        #expect(end.typing(CodeText.unit("}"), over: 1..<1, added) == nil && end.deletingBackward(over: 1..<1, added) == nil)
        added.add(.init(open: 0, close: 1..<2))
        #expect(end.typing(CodeText.unit("}"), over: 1..<1, added) == TypingEdit(1..<1, [], caret: 2))
        #expect(end.typing(CodeText.unit("]"), over: 1..<1, added) == nil)
        #expect(end.deletingBackward(over: 1..<1, added) == TypingEdit(0..<2, [], caret: 0))
        // After a backslash a quote is part of the text.
        added = AddedPairs()
        added.add(.init(open: 1, close: 3..<4))
        #expect(quoted.typing(CodeText.unit("\""), over: 3..<3, added) == nil)
        #expect(quoted.deletingBackward(over: 3..<3, added) == nil)
    }
}

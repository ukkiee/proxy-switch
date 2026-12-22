import Foundation
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

@Suite struct JSONTextTests {
    /// Only white space moves: key order, a key given twice, numbers as
    /// written, escapes and Korean in both spellings stay byte for byte.
    @Test func layingOutChangesOnlyWhiteSpace() throws {
        let decomposed = "\u{1112}\u{1161}\u{11AB}"
        let text = "{\"b\":1.0,\"a\" :1e3,\t\"b\":-0.10E+05,\"id\":12345678901234567890123,\"s\":\"a\\u00e9\\/\\n \\\" {,}: 한\(decomposed)\","
            + "\"e\":{ },\"l\":[ ],\"n\":[[1,[true]],null,{\"x\":\"\"}]}"
        let expected = """
            {
              "b": 1.0,
              "a": 1e3,
              "b": -0.10E+05,
              "id": 12345678901234567890123,
              "s": "a\\u00e9\\/\\n \\\" {,}: 한\(decomposed)",
              "e": {},
              "l": [],
              "n": [
                [
                  1,
                  [
                    true
                  ]
                ],
                null,
                {
                  "x": ""
                }
              ]
            }
            """
        let once = try JSONText.read(text).get().indented
        #expect(Array(once.utf8) == Array(expected.utf8))
        #expect(try Array(JSONText.read(once).get().indented.utf8) == Array(expected.utf8))
        #expect(try JSONText.read(" \"a  b\" ").get().indented == "\"a  b\"")
    }

    /// The line named is the first that cannot be read on from, by every kind of line end.
    @Test(arguments: [
        ("{\n  \"a\": 1\n  \"b\": 2\n}", JSONProblem.line(3)),
        ("{\r\n  \"a\": 1,,\r\n}", .line(2)),
        ("[1,\r2,\r x]", .line(3)),
        ("{\n\"a\": \"open\n}", .line(2)),
        ("[1, 01]", .line(1)), ("[\n1.]", .line(2)), ("[1]\n\n]", .line(3)), ("{'a': 1}", .line(1)), ("[\n\"\\x\"]", .line(2)),
        ("[\n\n\"open", .line(3)),
        ("{\"a\": [1, 2]", .endsEarly), ("{\"a\":\n", .endsEarly), ("[1,", .endsEarly), ("{", .endsEarly),
    ])
    func aProblemNamesItsLine(_ text: String, _ problem: JSONProblem) {
        guard case .failure(let found) = JSONText.read(text) else {
            Issue.record("\(text) was read")
            return
        }
        #expect(found == problem)
        #expect(!RuleBook.parsesAsJSON(text, bareValues: true))
    }

    /// What this grammar reads the engine's parser does too. Where they part is in `JSONGrammarTests`.
    @Test(arguments: ["{}", "[]", " [ 1 , -2.5e-3 ] ", "{\"a\":{\"b\":[null,true,false]}}", "\"\"", "0", "-0", "\"\\ud83d\\ude00\"", "[1.0E+2]", "\u{FEFF}x",
                      "", "[1,,]", "[,]", "{,}", "{\"a\":1,,}", ",", "1,", "{\"a\"}", "[1 2]", "+1", ".5", "1.", "1e", "tru", "nulll", "NaN", "// a\n1", "[1]]", "\"\t\"",
                      "\"\\u12g4\"", "{a:1}", "[\"a\" \"b\"]"])
    func theEnginesParserAgrees(_ text: String) {
        let read = if case .success = JSONText.read(text) { true } else { false }
        #expect(read == RuleBook.parsesAsJSON(text, bareValues: true))
    }

    /// The gutter and the problem count lines alike.
    @Test func linesEndAtAnyLineBreak() {
        #expect(TextLines.starts(Array("a\nb\r\nc\rd\n".utf16)) == [0, 2, 5, 7, 9])
        #expect(TextLines.starts(Array("".utf16)) == [0])
        #expect((0...3).map { TextLines.line(at: $0, starts: [0, 1, 3]) } == [0, 1, 1, 2])
    }
}

/// Colours over text as people type it, half done included.
@Suite struct SyntaxSpansTests {
    func pieces(_ text: String, _ syntax: BodyFormat) -> [String] {
        let units = Array(text.utf16)
        return SyntaxSpans.find(units, syntax).map { "\($0.kind):" + String(decoding: units[$0.range], as: UTF16.self) }
    }

    @Test func eachFormatFindsItsParts() {
        #expect(pieces("{\"이름\" : \"a\\\"b\", \"n\":-1.5e3,true x", .json) == [
            "punctuation:{", "name:\"이름\"", "punctuation::", "string:\"a\\\"b\"", "punctuation:,", "name:\"n\"", "punctuation::",
            "number:-1.5e3", "punctuation:,", "keyword:true"])
        #expect(pieces("a &amp; <b c=\"1>\" d=e><!-- <i> --></b> 1 < 2", .html) == [
            "keyword:&amp;", "tag:<b", "name:c", "punctuation:=", "string:\"1>\"", "name:d", "punctuation:=", "string:e", "tag:>",
            "comment:<!-- <i> -->", "tag:</b", "tag:>"])
        #expect(pieces("<SCRIPT>if(/[/]x/g)</script><p>if", .html) == [
            "tag:<SCRIPT", "tag:>", "keyword:if", "string:/[/]x/g", "tag:</script", "tag:>", "tag:<p", "tag:>"])
        #expect(pieces("<a><![CDATA[<b>]]></a>", .xml) == ["tag:<a", "tag:>", "string:<![CDATA[<b>]]>", "tag:</a", "tag:>"])
        #expect(pieces("let r = /a\\/b/i; x = 4 / 2 // c", .javaScript) == ["keyword:let", "string:/a\\/b/i", "number:4", "number:2", "comment:// c"])
        #expect(pieces("a=1&b", .form) == ["name:a", "punctuation:=", "string:1", "punctuation:&", "name:b"])
        #expect(pieces("{\"a\"}", .text).isEmpty)
    }

    /// In order, inside the text and apart, whatever is cut off where.
    @Test(arguments: BodyFormat.allCases)
    func everyCutOffTextIsCoveredInOrder(_ syntax: BodyFormat) {
        let whole = Array("<!-- a --><script x='1'>`a${b}`/*c*/ '\\'</script><?p?> {\"k\\\"\": [1e+, \"한\"]} &#12; a=%20&b /[\\]/]/".utf16)
        for length in 0...whole.count {
            var end = 0
            for span in SyntaxSpans.find(Array(whole.prefix(length)), syntax) {
                #expect(span.range.lowerBound >= end && !span.range.isEmpty)
                end = span.range.upperBound
            }
            #expect(end <= length)
        }
    }
}

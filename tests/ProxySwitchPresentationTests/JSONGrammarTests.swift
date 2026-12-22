import Foundation
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

/// Where RFC 8259 and the engine's parser part: the grammar says what is
/// wrong, and the engine alone says what the body goes out as.
@Suite struct JSONGrammarTests {
    func problem(_ text: String, _ declared: String? = nil) -> JSONProblem? { BodyReading(text: text, declared: declared, syntax: .json).problem }
    func sent(_ text: String) -> String { BodyReading(text: text, declared: nil, syntax: .json).sentType }

    /// The engine calls these JSON and sends them so; no browser reads them.
    @Test(arguments: [("[1,]", 1), ("{\n  \"a\": 1,\n}", 2), ("{\"a\":[1,\n2\n,\n],}", 3), ("[[1,],2", 1)])
    func aTrailingCommaIsSaidByItsLine(_ text: String, _ line: Int) {
        #expect(problem(text) == .trailingComma(line: line))
        #expect(problem(text, "application/json") == .trailingComma(line: line))
        #expect(!BodyReading(text: text, declared: nil, syntax: .json).canIndent)
    }

    @Test func aTrailingCommaGoesOutAsJSONThatBrowsersCannotRead() {
        #expect(sent("[1,]") == "application/json" && RuleBook.parsesAsJSON("[1,]"))
        for (language, words) in [(Language.korean, ["2번째 줄", "끝 쉼표", "application/json", "브라우저"]), (.english, ["trailing comma", "line 2", "application/json", "browsers"])] {
            let said = Language.$bound.withValue(language) { Copy.jsonProblem(.trailingComma(line: 2), sentType: "application/json") }
            #expect(words.allSatisfy(said.contains), "\(said)")
        }
    }

    /// Sound by the grammar and refused by the engine: no line is blamed, and
    /// under a type of its own the body goes out as that, with nothing to say.
    @Test(arguments: ["[1e400]", "[\"\\ud800\"]", String(repeating: "[", count: 600) + String(repeating: "]", count: 600)])
    func whatOnlyTheEngineRefusesIsNoFaultOfTheText(_ text: String) {
        #expect(sent(text) == "text/plain; charset=utf-8")
        #expect(problem(text) == .sentAsText)
        #expect(problem(text, "application/json") == nil)
        #expect(BodyReading(text: text, declared: nil, syntax: .json).canIndent)
        let said = Language.$bound.withValue(.korean) { Copy.jsonProblem(.sentAsText, sentType: sent(text)) }
        #expect(said.contains("text/plain") && !said.contains("번째 줄"))
    }

    /// One byte order mark in front is no fault, and layout leaves it.
    @Test func aByteOrderMarkIsPassedOver() {
        #expect(sent("\u{FEFF}[1]") == "application/json" && problem("\u{FEFF}[1]") == nil)
        #expect(JSONText.looksLikeOne("\u{FEFF} [1]"))
        if case .text(let laidOut) = JSONLayout("\u{FEFF}[1]") { #expect(laidOut.sameBytes(as: "\u{FEFF}[\n  1\n]")) } else { Issue.record("not laid out") }
        #expect(problem("\u{FEFF}\u{FEFF}[1]") != nil && !RuleBook.parsesAsJSON("\u{FEFF}\u{FEFF}[1]"))
    }

    /// White space alone is not JSON; nothing at all is only not typed yet.
    @Test func whiteSpaceAloneUnderAJSONTypeIsAProblem() {
        for text in [" ", "\n\t "] { #expect(problem(text, "application/json") != nil) }
        #expect(problem("", "application/json") == nil)
    }

    /// A few KB of brackets would lay out into megabytes: told by its size, not built.
    @Test func aLayoutPastTheBodyLimitIsRefusedByItsSize() {
        let deep = String(repeating: "[", count: 5000) + "1" + String(repeating: "]", count: 5000)
        guard case .overLimit(let bytes) = JSONLayout(deep) else {
            Issue.record("laid out")
            return
        }
        // Two brackets and a line break a level, two spaces a level going in and coming out.
        #expect(bytes == 5000 * 2 + 1 + 5000 * 2 + 5000 * 5001 + 5000 * 4999)
        let fits = "[" + String(repeating: "1,", count: 100) + "1]"
        if case .text(let text) = JSONLayout(fits) { #expect(text.utf8.count == (try? JSONText.read(fits).get().indentedBytes)) } else { Issue.record("not laid out") }
    }

    // MARK: Lines

    /// Every character TextKit begins a new line after, CR LF as one.
    @Test(arguments: ["\n", "\r", "\r\n", "\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}"])
    func aLineEndsWhereTheScreenEndsIt(_ end: String) {
        #expect(TextLines.starts(Array("ab\(end)c".utf16)) == [0, 2 + end.utf16.count])
    }

    /// JSON takes these as white space: past them the fault is on the next line.
    @Test(arguments: ["\n", "\r", "\r\n"])
    func aProblemPastALineEndIsOnTheNextLine(_ end: String) {
        #expect(problem("[1]\(end)x") == .line(2))
        #expect(problem("[1,\(end)2,\(end)]") == .trailingComma(line: 2))
    }

    /// The separators are ordinary characters inside a JSON string, and lines all the same.
    @Test func aSeparatorInsideAStringCountsForTheProblemsLine() {
        #expect(problem("[\"a\u{2028}b\", 01]") == .line(2))
        #expect(problem("[\"한\u{2029}b\u{2028}\",\n x]") == .line(4))
    }

    @Test(arguments: ["\n", "\r\n", "\u{2028}", "\u{2029}"])
    func aScriptCommentEndsWithItsLine(_ end: String) {
        let units = Array("// a\(end)let".utf16)
        #expect(SyntaxSpans.find(units, .javaScript).map(\.kind) == [.comment, .keyword])
    }
}

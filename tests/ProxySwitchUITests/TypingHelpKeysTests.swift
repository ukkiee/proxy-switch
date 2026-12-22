import AppKit
import ProxySwitchPresentation
import ProxySwitchUI
import Testing

/// Runs of keys through the help with typing, each looked at three ways: the
/// text, what is selected, and the bytes the form holds.
@MainActor @Suite(.serialized) struct TypingHelpKeysTests {
    typealias Place = TypingHelpWindowTests.Place

    func editing(_ marked: String, _ format: BodyFormat?, in place: Place = .form) async throws -> (EditorWindow, NSTextView) {
        let (window, body) = try await TypingHelpWindowTests().editing(marked.replacing("|", with: ""), format, in: place)
        body.select(marked)
        return (window, body)
    }

    /// The keys, "⏎" for Return and "⌫" for Delete, "»" and "«" for Command-] and Command-[, "←" and "→" for the arrows.
    func press(_ keys: String, _ window: EditorWindow, _ body: NSTextView) {
        for key in keys {
            switch key {
            case "»": #expect(window.pressShortcut("]", keyCode: 30, .command))
            case "«": #expect(window.pressShortcut("[", keyCode: 33, .command))
            case "←": body.moveLeft(nil)
            case "→": body.moveRight(nil)
            default: body.press(String(key))
            }
        }
    }

    func expect(_ marked: String, _ window: EditorWindow, _ body: NSTextView, _ when: String = "", at place: SourceLocation = #_sourceLocation) {
        #expect(body.marked == marked, "\(when)", sourceLocation: place)
        #expect(window.store.form.request.body.text.sameBytes(as: body.string), "\(when)", sourceLocation: place)
    }

    struct Run: Sendable, CustomTestStringConvertible {
        let format: BodyFormat?
        let before: String
        let keys: String
        let after: String

        init(_ format: BodyFormat?, _ before: String, _ keys: String, _ after: String) {
            (self.format, self.before, self.keys, self.after) = (format, before, keys, after)
        }
        var testDescription: String { "\(format.map { "\($0)" } ?? "automatic") \(before.debugDescription) \(keys)" }
    }

    func run(_ item: Run, in place: Place = .form) async throws {
        let (window, body) = try await editing(item.before, item.format, in: place)
        press(item.keys, window, body)
        expect(item.after, window, body)
        await window.settle()
        expect(item.after, window, body, "settled")
    }

    // MARK: Undo

    /// Undone, a key gives back what was selected before it, and redone what
    /// was after it. Else the next key would replace what the undo put back.
    @Test(arguments: [
        Run(.json, "[1, |]", "{", "[1, {|}]"), Run(.json, "{|}", "⏎", "{\n  |\n}"), Run(.json, "{|", "⏎", "{\n  |\n}"), Run(.json, "[1,| 2]", "⏎", "[1,\n| 2]"),
        Run(.json, "[|1, 2|]", "[", "[[|1, 2|]]"), Run(.json, "{\n    |", "}", "{\n}|"), Run(.javaScript, "f|", "(", "f(|)"),
        Run(.json, "{\n  \"key\": |1\n}", "»", "{\n    \"key\": |1\n}"), Run(.json, "{\n  \"key\": |1\n}", "«", "{\n\"key\": |1\n}"),
        Run(.text, "o|ne\nt|wo", "»", "  o|ne\n  t|wo"), Run(.html, "<p|", ">", "<p>|</p>"), Run(.html, "<p>|</p>", "⏎", "<p>\n  |\n</p>"),
        Run(.xml, "<a><|", "/", "<a></a>|"), Run(.json, "{\r\n  \"한\": [|]\r\n}", "⏎", "{\r\n  \"한\": [\r\n    |\r\n  ]\r\n}"),
    ])
    func undoGivesBackTheSelection(_ item: Run) async throws {
        let (window, body) = try await editing(item.before, item.format)
        press(item.keys, window, body)
        expect(item.after, window, body, "typed")
        for turn in 1...2 {
            await window.settle()
            body.undoManager?.undo()
            expect(item.before, window, body, "undone \(turn)")
            await window.settle()
            body.undoManager?.redo()
            expect(item.after, window, body, "redone \(turn)")
        }
        await window.settle()
        body.undoManager?.undo()
        await window.settle()
        // The next key lands where the caret was, and replaces only what the person had chosen.
        let selected = body.selectedRange()
        let text = (body.string as NSString).replacingCharacters(in: selected, with: "2")
        body.press("2")
        #expect(body.string == text && body.selectedRange() == NSRange(location: selected.location + 1, length: 0))
        #expect(window.store.form.request.body.text.sameBytes(as: text))
    }

    /// What a key does with a pair put in comes back the same way.
    @Test func undoGivesBackTheCaretInAPair() async throws {
        for (keys, key, before, after) in [("[{", "⌫", "[{|}]", "[|]"), ("{⏎1⏎", "}", "{\n  1\n  |\n}", "{\n  1\n}|"), ("[1", "⏎", "[1|]", "[1\n|]")] {
            let (window, body) = try await editing("|", .json)
            press(keys, window, body)
            await window.settle()
            press(key, window, body)
            expect(after, window, body, "typed")
            await window.settle()
            body.undoManager?.undo()
            expect(before, window, body, "undone")
            await window.settle()
            body.undoManager?.redo()
            expect(after, window, body, "redone")
        }
        let (window, body) = try await editing("|", .html)
        press("<p>x</p", window, body)
        await window.settle()
        press(">", window, body)
        expect("<p>x</p>|", window, body)
        await window.settle()
        body.undoManager?.undo()
        expect("<p>x</p|</p>", window, body, "undone")
        await window.settle()
        body.undoManager?.redo()
        expect("<p>x</p>|", window, body, "redone")
    }

    @Test func undoingTheLayoutGivesBackTheCaret() async throws {
        let (window, body) = try await editing("{\"a\":|1}", .json)
        #expect(window.press(Copy.bodyIndent))
        await window.settle()
        expect("|{\n  \"a\": 1\n}", window, body)
        body.undoManager?.undo()
        await window.settle()
        expect("{\"a\":|1}", window, body, "undone")
        body.undoManager?.redo()
        await window.settle()
        expect("|{\n  \"a\": 1\n}", window, body, "redone")
    }

    // MARK: Pairs

    /// A pair put in for one format is only text once the format is another.
    @Test(arguments: Place.allCases, [BodyFormat.text, .form, .javaScript])
    func aNewFormatForgetsThePairs(_ place: Place, _ format: BodyFormat) async throws {
        // On the form a form body is edited as rows, not as text.
        if place == .form, format == .form { return }
        for (key, after) in [("]", "[]|]"), ("⌫", "|]")] {
            let (window, body) = try await editing("|", .json, in: place)
            press("[", window, body)
            await window.settle()
            window.store.chooseBodyFormat(format, .request)
            await window.settle()
            #expect(window.body === body)
            press(key, window, body)
            expect(after, window, body)
        }
    }

    /// The key that makes an automatic body JSON is no change of format to its own pair.
    @Test func theFirstPairOfAnAutomaticBodyIsKept() async throws {
        for (keys, after) in [("{}", "{}|"), ("[⌫", "|"), ("[1]", "[1]|")] {
            let (window, body) = try await editing("|", nil)
            for key in keys {
                press(String(key), window, body)
                await window.settle()
            }
            expect(after, window, body)
        }
    }

    @Test(arguments: [
        // Automatic, by the text once it is wrapped. What was chosen stays either way.
        Run(nil, "|123|", "[", "[|123|]"), Run(nil, " \n|123|", "{", " \n{|123|}"), Run(nil, "|한 글|", "[", "[|한 글|]"), Run(nil, "|[1]|", "\"", "\"|[1]|\""),
        // A letter stays in front: still text, where a key replaces what is chosen.
        Run(nil, "a |1|", "[", "a [|"),
        // Known as put in, as a pair around nothing is.
        Run(.json, "|123|", "[→]", "[123]|"), Run(.json, "|123|", "[⌫⌫", "|"), Run(.json, "|123|", "[4]", "[4]|"), Run(.json, "|🫠한|", "\"→\"", "\"🫠한\"|"),
        Run(nil, "|1|", "[{→}]", "[{1}]|"), Run(.javaScript, "|a|", "(→)", "(a)|"), Run(.html, "<a b=|c|>", "'→'", "<a b='c'|>"),
        // Past its end and back, it is not.
        Run(.json, "|1|", "[→→]", "[1]]|"),
        // Moved with its line.
        Run(.json, "|", "[»]", "  []|"), Run(.json, "|", "[»«]", "[]|"), Run(.json, "|", "{»⌫", "  |"), Run(.json, "|", "{»«⌫", "|"),
        Run(.json, "|", "[{»}]", "  [{}]|"), Run(.json, "|", "[{»⌫⌫", "  |"), Run(.json, "|", "[⏎{»\"a", "[\n    {\"a|\"}\n]"), Run(.json, "|", "[⏎{»«⌫⏎]", "[\n  \n]|"),
        Run(.json, "|", "{⏎»1⏎}", "{\n    1\n}|"), Run(.javaScript, "\t|", "(»)", "\t\t()|"), Run(.html, "|", "<b>»x</b>", "  <b>x</b>|"),
    ])
    func wrappedAndShiftedPairs(_ item: Run) async throws { try await run(item) }

    // MARK: What is quoted, and tags

    @Test(arguments: [
        Run(.javaScript, "let a = \"a\\\r\n| b\"", "{", "let a = \"a\\\r\n{| b\""), Run(.javaScript, "let a = \"a\\\r\n{| b\"", "⏎", "let a = \"a\\\r\n{\r\n| b\""),
        Run(.javaScript, "let a = \"a\\\n| b\"", "{", "let a = \"a\\\n{| b\""), Run(.javaScript, "let a = \"a\\\\\"\r\n|", "{", "let a = \"a\\\\\"\r\n{|}"),
        Run(.json, "/* | */", "[", "/* [| */"), Run(.json, "// |", "{", "// {|"), Run(.json, "// \"\n|", "[", "// \"\n[|]"),
        Run(.json, "{|\n// }\n  \"a\":1", "⏎", "{\n  |\n}\n// }\n  \"a\":1"), Run(.json, "{|\n/* } */", "⏎", "{\n  |\n}\n/* } */"),
        Run(.json, "[\n  \"https://a\"\n  |", "]", "[\n  \"https://a\"\n]|"), Run(.json, "{\"a\": \"https://b\", \"c\": |}", "[", "{\"a\": \"https://b\", \"c\": [|]}"),
        Run(.html, "<div|</div\n>", ">", "<div>|</div\n>"), Run(.html, "<div|</div\r\n>", ">", "<div>|</div\r\n>"), Run(.xml, "<x><a|</a >", ">", "<x><a>|</a >"),
        Run(.html, "<b|</body>", ">", "<b>|</b></body>"), Run(.html, "<div><x|</x", ">", "<div><x>|</x></x"),
        Run(.html, "<script-widget>|</script-widget>", "<b>", "<script-widget><b>|</b></script-widget>"), Run(.html, "<SCRIPT type=\"module\">|</SCRIPT>", "a <b>", "<SCRIPT type=\"module\">a <b>|</SCRIPT>"),
        Run(.html, "<script>|</script>", "<b>", "<script><b>|</script>"), Run(.html, "<script>'</script-a>|'</script>", "<b>", "<script>'</script-a><b>|'</script>"),
        Run(.html, "<div>abc|def", "</", "<div>abc</div>|def"), Run(.html, "<div>한|글 a", "</", "<div>한</div>|글 a"), Run(.html, "<p><|p>", "/", "<p></|p>"), Run(.html, "<p>a<|p >", "/", "<p>a</|p >"),
        Run(.html, "<b>x|</b>", "</", "<b>x</|</b>"),
        // The innermost tag alone, never one further out.
        Run(.html, "<div><b>|</b>", "</", "<div><b></|</b>"), Run(.xml, "<a><b>|</b>\n", "</", "<a><b></|</b>\n"), Run(.html, "<div><b>x|\n</div>", "</", "<div><b>x</b>|\n</div>"),
        Run(.html, "<div><b>x</b>|", "</", "<div><b>x</b></div>|"), Run(.html, "<div><div>a|</div>", "</", "<div><div>a</|</div>"),
    ])
    func quotesAndTags(_ item: Run) async throws { try await run(item) }

    /// One byte past what is read, the halves of a pair are deleted one by one.
    @Test func pastTheLimitAPairIsNotDeletedTogether() async throws {
        for (spaces, left) in [(BodyReading.limit - 2, ""), (BodyReading.limit - 1, "]")] {
            let (window, body) = try await editing(String(repeating: " ", count: spaces), .json)
            press("[", window, body)
            #expect(body.string.utf8.count == spaces + 2)
            press("⌫", window, body)
            #expect(body.string.utf8.count == spaces + left.count && body.string.hasSuffix(" " + left))
            #expect(body.selectedRange() == NSRange(location: spaces, length: 0))
            #expect(window.store.form.request.body.text.sameBytes(as: body.string))
        }
    }

    // MARK: Typed to the end

    /// Typed out by someone who closes everything, a text is what was typed:
    /// only the indentation in front of its lines is the help's.
    @Test(arguments: Place.allCases, [
        Run(.json, "|", "", "{\n\"a\":1\n}"), Run(.json, "|", "", "{\n}"), Run(.json, "|", "", "[\n1,\n2\n]"),
        Run(nil, "|", "", "{\n\"이름\": \"한글 값\",\n\"목록\": [\n\"가\",\n{\n\"나\": [1, {\"다\": \"라\"}]\n},\n[]\n],\n\"끝\": {\n\"빈\": null\n}\n}\n"),
        Run(.json, "|", "", "[{\n\"a\": \"\\\"}\",\n\"b\": [\n[1, 2],\n[3]\n]\n}, {\n\"a\": 1\n}]"),
        Run(.javaScript, "|", "", "function f(a, b) {\nif (a[0] === 'x') {\nreturn [a, \"}\"];\n} else {\ncall({\nkey: b,\n}, () => {\nlog(`n ${a}`);\n});\n}\n// it's }\n}\nf([\n1,\n], (2));\n"),
        Run(.html, "|", "", "<!DOCTYPE html>\n<div class=\"a\">\n<p>x</p>\n<ul>\n<li>a <b>c</b></li>\n<li>\nit's\n</li>\n</ul>\n<br>\n<img src='a'>\n<div>\n<div><div>한글</div></div>\n</div>\n</div>\n"),
        Run(.html, "|", "", "<DIV>\n<script>\nif (a) {\nf(\"</p>\");\n}\n</script>\n<style>\na { b: c }\n</style>\n</div>"),
        Run(.xml, "|", "", "<?xml version=\"1.0\"?>\n<목록 a='1'>\n<항목>값</항목>\n<ns:b-c/>\n<항목>\n<항목>둘</항목 >\n</항목>\n</목록>\n"),
    ])
    func aTextTypedToTheEnd(_ place: Place, _ item: Run) async throws {
        let (window, body) = try await editing("|", item.format, in: place)
        let typed = item.after
        for key in typed { body.press(key == "\n" ? "⏎" : String(key)) }
        func unindented(_ text: String) -> String {
            text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.drop { $0 == " " } }.joined(separator: "\n")
        }
        #expect(unindented(body.string) == typed)
        #expect(body.selectedRange() == NSRange(location: body.string.utf16.count, length: 0))
        for mark in "{}[]()<>\"'/" { #expect(body.string.count { $0 == mark } == typed.count { $0 == mark }, "\(mark)") }
        await window.settle()
        #expect(unindented(body.string) == typed)
        #expect(window.store.form.request.body.text.sameBytes(as: body.string))
    }

    @Test(arguments: [
        Run(.json, "|", "{⏎\"a\":1⏎}", "{\n  \"a\":1\n}|"), Run(.json, "|", "{⏎⏎}", "{\n  \n}|"), Run(.json, "a\r\n|", "[⏎1⏎]", "a\r\n[\r\n  1\r\n]|"),
        Run(.json, "|", "[{⏎1⏎}]", "[{\n  1\n}]|"), Run(.html, "|", "<p>⏎x⏎</p>", "<p>\n  x\n</p>|"), Run(.html, "|", "<P>⏎x⏎</p>", "<P>\n  x\n</p>|"),
        // Not the one put in, or not alone on its line, or not on the next one.
        Run(.json, "{\n  1\n  |\n}", "", "{\n  1\n  |\n}"), Run(.json, "{\n  1|\n}", "⏎}", "{\n  1\n}|\n}"), Run(.json, "|", "{⏎1⏎]", "{\n  1\n  ]|\n}"),
        // Another tag than the one waiting, a tag opened there, and a name mended on the way.
        Run(.html, "|", "<p>x</b>", "<p>x</b>|</p>"), Run(.html, "|", "<p>x<b>", "<p>x<b>|</b></p>"), Run(.html, "|", "<p>x</q⌫p>", "<p>x</p>|"), Run(.html, "|", "<p>x</ p>", "<p>x</ p>|</p>"),
        Run(.html, "<p>x|</p>", "</p>", "<p>x</p>|</p>"), Run(.html, "|", "<ul>⏎a </ul>", "<ul>\n  a </ul>|\n</ul>"),
        // Never typed over once the caret has been elsewhere.
        Run(.html, "|", "<p>→→</p>", "<p></</p>|p>"),
    ])
    func closingByHand(_ item: Run) async throws { try await run(item) }

    /// A name typed on after "</" had brought it is the one brought.
    @Test(arguments: [
        Run(.html, "<div>x|", "</div>", "<div>x</div>|"), Run(.html, "<div>x|", "</div>y", "<div>x</div>y|"), Run(.html, "<div><b>x|\n</div>", "</b>", "<div><b>x</b>|\n</div>"),
        Run(.html, "<div>x|", "</DIV>", "<div>x</DIV>|"), Run(.xml, "<a>\r\n  <목록>x|\r\n</a>", "</목록>", "<a>\r\n  <목록>x</목록>|\r\n</a>"),
        Run(.html, "<ul><li>x|", "</li></ul>", "<ul><li>x</li></ul>|"), Run(.html, "<div>x|", "</dib⌫v>", "<div>x</div>|"),
        // Anything else is typed as it is.
        Run(.html, "<div>x|", "</", "<div>x</div>|"), Run(.html, "<div>x|", "</d", "<div>x</div>d|"), Run(.html, "<div>x|", "</done", "<div>x</div>done|"),
        Run(.html, "<div>x|", "</ div>", "<div>x</div> div>|"), Run(.html, "<div>x|", "</>", "<div>x</div>>|"), Run(.xml, "<a>x|", "</A>", "<a>x</a>A>|"),
        // Nor is what was there already, or typed after the caret had been elsewhere.
        Run(.html, "<div>x|div", "</→→→>", "<div>x</div>div>|"), Run(.html, "<div>x|\n", "</→div>", "<div>x</div>\ndiv>|"),
    ])
    func aNameTypedAfterItWasFilled(_ item: Run) async throws { try await run(item) }

    /// A closing half typed at the end of a line takes the one put in below up to it.
    @Test(arguments: [
        Run(.json, "|", "{⏎\"a\":1}", "{\n  \"a\":1}|"), Run(.json, "|", "[⏎1]", "[\n  1]|"), Run(.javaScript, "f|", "(⏎a)", "f(\n  a)|"), Run(nil, "|", "{⏎\"가\":\"나\"}", "{\n  \"가\":\"나\"}|"),
        Run(.json, "a\r\n|", "{⏎1}", "a\r\n{\r\n  1}|"), Run(.json, "|", "[{⏎1}]", "[{\n  1}]|"), Run(.json, "|", "[⏎{⏎1}]", "[\n  {\n    1}]|"),
        // Quoted, commented, of another kind, for a bracket opened since, or in the line's middle.
        Run(.json, "|", "{⏎\"a}", "{\n  \"a}|\"\n}"), Run(.javaScript, "|", "{⏎// a}", "{\n  // a}|\n}"), Run(.json, "|", "{⏎1 /* }", "{\n  1 /* }|\n}"), Run(.json, "|", "{⏎1]", "{\n  1]|\n}"),
        Run(.json, "{\n  1|\n}", "}", "{\n  1}|\n}"),
    ])
    func aCloserTypedAtALinesEnd(_ item: Run) async throws { try await run(item) }

    @Test func aCloserStaysBelowForABracketOpenedSince() async throws {
        let (window, body) = try await editing("|", .javaScript)
        press("{⏎ab", window, body)
        body.moveLeft(nil)
        // Before a word it brings no closing half.
        press("{→}", window, body)
        expect("{\n  a{b}|\n}", window, body)
        body.moveLeft(nil)
        press("}", window, body)
        expect("{\n  a{b}|}\n}", window, body)
    }

    /// Where a "/" stands before the caret, what follows may be a comment that
    /// was read as code. The closing half is then typed like any letter, and
    /// what stands below stays there.
    @Test(arguments: [
        Run(.javaScript, "function f(x) |", "{⏎const y = x++ / 2; // }", "function f(x) {\n  const y = x++ / 2; // }|\n}"), Run(.javaScript, "function f(x) |", "{⏎const y = x++ / 2; /* }", "function f(x) {\n  const y = x++ / 2; /* }|\n}"),
        Run(.javaScript, "function f(x) |", "{⏎return this / 2; // }", "function f(x) {\n  return this / 2; // }|\n}"), Run(.javaScript, "function f(x) |", "{⏎return /}/; // }", "function f(x) {\n  return /}/; // }|\n}"),
        Run(.javaScript, "|", "[⏎a / 2]", "[\n  a / 2]|\n]"), Run(.javaScript, "f|", "(⏎/a/g)", "f(\n  /a/g)|\n)"),
        Run(.html, "<script>\r\nf(x) {|\r\n</script>", "⏎x++ / 2; // }", "<script>\r\nf(x) {\r\n  x++ / 2; // }|\r\n}\r\n</script>"),
        // A quoted one is no comment's, nor is one on another line, nor any in JSON, which has no division.
        Run(.javaScript, "|", "{⏎f(\"a//b\")}", "{\n  f(\"a//b\")}|"), Run(.javaScript, "|", "{⏎a / 2⏎b}", "{\n  a / 2\n  b}|"), Run(.javaScript, "|", "{⏎// a⏎}", "{\n  // a\n}|"),
        Run(.json, "|", "{⏎/* a */ 1}", "{\n  /* a */ 1}|"),
    ])
    func aCloserAfterASlash(_ item: Run) async throws { try await run(item) }

    /// Opened by hand, with no closing half put in, a bracket or tag is closed before the one around it.
    @Test(arguments: [
        Run(.json, "|", "[⏎1←[→⏎]", "[\n  [1\n  ]|\n]"), Run(.json, "|", "[⏎1←[→⏎]⏎]", "[\n  [1\n  ]\n]|"), Run(.javaScript, "|", "(⏎x←(→⏎)", "(\n  (x\n  )|\n)"),
        Run(.javaScript, "|", "{⏎1←(→⏎}", "{\n  (1\n}|\n}"), Run(.javaScript, "|", "{⏎1←(→}", "{\n  (1}|\n}"),
        Run(.html, "|", "<div>⏎>←<div→1⏎</div>", "<div>\n  <div>1\n  </div>|\n</div>"), Run(.html, "|", "<div>⏎>←<div→1⏎</div>⏎</div>", "<div>\n  <div>1\n  </div>\n</div>|"),
        Run(.xml, "|", "<a>⏎>←<a→1⏎</a>", "<a>\n  <a>1\n  </a>|\n</a>"), Run(.html, "|", "<div>>←<div→1</div>", "<div><div>1</div>|</div>"),
        // Each put in, or already closed.
        Run(.json, "|", "[⏎[⏎1⏎]⏎]", "[\n  [\n    1\n  ]\n]|"), Run(.json, "|", "[⏎1←[→]⏎]", "[\n  [1]\n]|"), Run(.html, "|", "<div>⏎<div>⏎1⏎</div>⏎</div>", "<div>\n  <div>\n    1\n  </div>\n</div>|"),
    ])
    func theInnermostIsClosedFirst(_ item: Run) async throws { try await run(item) }

    /// Without the beginning of a name, what follows "</" is text and no tag's rest.
    @Test(arguments: [
        Run(.html, "<b>2| > 1", "</", "<b>2</b>| > 1"), Run(.html, "<b>2|\r\n> 1", "</", "<b>2</b>|\r\n> 1"), Run(.html, "<b>2|3>1", "</", "<b>2</b>|3>1"), Run(.xml, "<b>2|-a>1", "</", "<b>2</b>|-a>1"),
        Run(.html, "<b>2<|b >", "/", "<b>2</|b >"), Run(.html, "<b>2<|b\r\n>", "/", "<b>2</|b\r\n>"), Run(.xml, "<한>2<|한>", "/", "<한>2</|한>"), Run(.xml, "<_a>2<|_a>", "/", "<_a>2</|_a>"), Run(.html, "<b>2<|>", "/", "<b>2</|>"),
    ])
    func whatFollowsAClosingTagsBeginning(_ item: Run) async throws { try await run(item) }

    /// The keys that are left alone are undone as letters are: nothing below them moves either way.
    @Test func undoAroundWhatIsLeftAlone() async throws {
        for (format, start, keys, key, after) in [
            (BodyFormat.javaScript, "f(x) |", "{⏎x++ / 2; // ", "}", "f(x) {\n  x++ / 2; // }|\n}"), (.json, "|", "[⏎1←[→⏎", "]", "[\n  [1\n  ]|\n]"),
            (.html, "|", "<div>⏎>←<div→1⏎</div", ">", "<div>\n  <div>1\n  </div>|\n</div>"), (.html, "<b>2<| > 1", "", "/", "<b>2</b>| > 1"),
        ] {
            let (window, body) = try await editing(start, format)
            for key in keys {
                press(String(key), window, body)
                await window.settle()
            }
            press(key, window, body)
            expect(after, window, body, "typed")
            await window.settle()
            body.undoManager?.undo()
            await window.settle()
            #expect(!body.string.sameBytes(as: after.replacing("|", with: "")))
            #expect(after.hasSuffix(body.string.suffix(2)), "\(body.string.debugDescription)")
            #expect(window.store.form.request.body.text.sameBytes(as: body.string))
            body.undoManager?.redo()
            await window.settle()
            expect(after, window, body, "redone")
        }
    }

    /// A name can be written in more than one way that HTML takes for the
    /// same. The caret follows the tag as it was typed, whatever the length
    /// of the one it replaces, and the next key lands there.
    @Test(arguments: [(Place.form, "abc"), (.form, "🫠 b"), (.form, ""), (.enlarged, "abc")])
    func theCaretFollowsTheNameAsTyped(_ place: Place, _ rest: String) async throws {
        let (joined, apart) = ("\u{D55C}", "\u{1112}\u{1161}\u{11AB}")
        for (open, typed) in [(apart, joined), (joined, apart)] {
            // Brought by "</", put in with the opening tag, and the same with a line of its own.
            for (start, keys, line) in [("<\(open)>x|", "</", ""), ("|", "<\(open)>x</", ""), ("|", "<\(open)>⏎x⏎</", "\n")] {
                let (window, body) = try await editing(start + rest, .html, in: place)
                press(keys, window, body)
                body.insertText(typed, replacementRange: NSRange(location: NSNotFound, length: 0))
                await window.settle()
                let (before, selected) = (body.string, body.selectedRange())
                press(">", window, body)
                let done = "<\(open)>" + (line.isEmpty ? "x" : "\n  x\n") + "</\(typed)>"
                let caret = NSRange(location: done.utf16.count, length: 0)
                func expectClosed(_ when: String) {
                    #expect(body.string.sameBytes(as: done + rest) && body.selectedRange() == caret, "\(when) \(body.string.debugDescription) \(body.selectedRange())")
                    #expect(window.store.form.request.body.text.sameBytes(as: body.string))
                }
                expectClosed("typed")
                await window.settle()
                body.undoManager?.undo()
                #expect(body.string.sameBytes(as: before) && body.selectedRange() == selected)
                #expect(window.store.form.request.body.text.sameBytes(as: before))
                await window.settle()
                body.undoManager?.redo()
                expectClosed("redone")
                press("!", window, body)
                #expect(body.string.sameBytes(as: done + "!" + rest))
                #expect(window.store.form.request.body.text.sameBytes(as: body.string))
            }
        }
    }

    /// Both come back with one undo, and go in again with one redo.
    @Test func undoGivesBackWhatWasTypedOut() async throws {
        for (format, start, keys, key, before, after) in [
            (BodyFormat.html, "<div>x|", "</div", ">", "<div>x</div>div|", "<div>x</div>|"), (.json, "|", "{⏎1", "}", "{\n  1|\n}", "{\n  1}|"),
        ] {
            let (window, body) = try await editing(start, format)
            press(keys, window, body)
            expect(before, window, body, "before")
            await window.settle()
            press(key, window, body)
            expect(after, window, body, "typed")
            for turn in 1...2 {
                await window.settle()
                body.undoManager?.undo()
                expect(before, window, body, "undone \(turn)")
                await window.settle()
                body.undoManager?.redo()
                expect(after, window, body, "redone \(turn)")
            }
        }
    }

    /// A tag's name still being composed is part of the tag typed out.
    @Test func aComposedClosingTag() async throws {
        let (window, body) = try await editing("|", .xml)
        body.press("<")
        body.compose("하")
        body.insertText("한", replacementRange: NSRange(location: NSNotFound, length: 0))
        body.press(">⏎x⏎</")
        body.compose("하")
        await window.settle()
        body.insertText("한", replacementRange: NSRange(location: NSNotFound, length: 0))
        body.press(">")
        expect("<한>\n  x\n</한>|", window, body)
    }
}

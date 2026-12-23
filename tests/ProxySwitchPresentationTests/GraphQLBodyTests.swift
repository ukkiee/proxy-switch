import Foundation
import ProxySwitchCore
@testable import ProxySwitchPresentation
import Testing

/// A GraphQL body as a query and its variables: the text is what is kept, and
/// an edit changes the bytes of its own value alone.
@Suite struct GraphQLBodyTests {
    static let document = "query GetUser($id: ID!) {\n  user(id: $id) { name }\n}"

    /// A form with this body and Content-Type, as a saved rule opens.
    func opened(_ text: String, type: String? = "application/json") -> RuleForm {
        RuleForm(rule: Rule(id: "r", match: .pattern("api.example.com/graphql", stripPath: false), target: .passthrough,
                            headers: type.map { [HeaderSetting(name: "Content-Type", value: $0)] } ?? [], replaceRequestBody: RequestBodySetting(text: text)))
    }

    /// The add form with this text typed, and GraphQL chosen for it.
    func chosen(_ text: String) -> RuleForm {
        var form = RuleForm.rewriting()
        form.setReplacesBody(true, .request)
        form.request.body.text = text
        form.chooseBodyFormat(.graphQL, .request)
        return form
    }

    func fields(_ form: RuleForm) -> [String]? { form.editsBodyAsGraphQL(.request) ? [form.request.body.typedQuery, form.request.body.typedVariables] : nil }

    // MARK: Opened

    @Test(arguments: [
        (#"{"query":"{ user { id } }"}"#, ["{ user { id } }", ""]),
        (#"{"query":"query A { a }","variables":{"id": 1}}"#, ["query A { a }", #"{"id": 1}"#]),
        (#"{"query":"fragment F on User { id }","variables":null}"#, ["fragment F on User { id }", "null"]),
        (#"{"query":"mutation { a } query B { b }"}"#, ["mutation { a } query B { b }", ""]),
        // An escaped key and a byte order mark, as a server reads them.
        ("\u{FEFF} {\"qu\\u0065ry\" : \"{\\u0061}\"}", ["{a}", ""]),
        ("{\"query\":\"# c\\r\\n{a(s:\\\"🫠\\ud83d\\ude00\\\")}\"}", ["# c\r\n{a(s:\"🫠😀\")}", ""]),
        // Half a character in a key further in is nobody's top-level key.
        (#"{"query":"{a}","variables":{"\ud800":1},"\ud83d\ude00":2}"#, ["{a}", #"{"\ud800":1}"#]),
    ])
    func aRequestOpensAsItsFields(_ text: String, _ expected: [String]) throws {
        for type in ["application/json", "application/graphql+json; charset=utf-8", nil] {
            let form = opened(text, type: type)
            let shown = try #require(fields(form), "\(type ?? "automatic")")
            #expect(zip(shown, expected).allSatisfy { $0.sameBytes(as: $1) }, "\(shown)")
            #expect(form.request.body.text.sameBytes(as: text))
            #expect(form.bodyType(.request) == (type == nil ? .automatic : .format(.graphQL)))
        }
    }

    @Test(arguments: [
        #"{"query":"신발"}"#, #"{"query":"shoes"}"#, #"{"query":""}"#, #"{"query":"{}"}"#, #"{"query":"{\"match\": {\"a\": 1}}"}"#, #"{"query":"type A { a: Int }"}"#,
        #"{"query":"{ a "}"#, #"{"query":{"match":{}}}"#, #"{"query":null}"#, #"{"a":"{ a }"}"#, #"[{"query":"{ a }"}]"#, #""{ a }""#, "",
        #"{"query":"{ a }","query":"{ b }"}"#, #"{"query":"{ a }","x":1,"\u0078":2}"#, #"{"query":"{ a }","variables":{"a":}}"#, #"{"query":"{ a }",}"#,
        #"{"query":"{ a(s: \"\ud83d\") }"}"#, "{ a }",
        #"{"query":"{ a }","\ud800":1}"#, #"{"query":"{ a }","\ud800":1,"\uD800":2}"#,
    ])
    func otherTextOpensAsText(_ text: String) {
        for type in ["application/json", nil] { #expect(fields(opened(text, type: type)) == nil) }
    }

    @Test func onlyAJSONRequestOpensAsFields() {
        let text = #"{"query":"{ a }"}"#
        for type in ["text/plain", "application/graphql", ""] { #expect(fields(opened(text, type: type)) == nil) }
        var form = RuleForm.rewriting()
        form.rewriteTab = .response
        form.response.body = RewriteBody(replaces: true, text: text)
        form.settleBodyEditor()
        form.chooseBodyFormat(.json, .response)
        #expect(!form.editsBodyAsGraphQL(.response) && form.response.body.graphQL == nil)
    }

    // MARK: Bytes

    /// Around every value: spaces, other keys, their order, numbers and escapes as written.
    static let odd = "\u{FEFF}\r\n{ \"extensions\" : {\"n\":1.0e+2,\"h\":\"\\ud83d\"},\t\"operationName\":\"G\\u0065tUser\" ,\r\n"
        + " \"variables\":  {\r\n \"id\" :\"\\u00e9\\/🫠\",\"id\":1.50 } , \"query\" :\"query GetUser {\\u0061\\/\\t}\" , \"x\":[ ]}\n "

    @Test func anEditChangesItsOwnValueAlone() throws {
        var form = opened(Self.odd)
        let variables = "{\r\n \"id\" :\"\\u00e9\\/🫠\",\"id\":1.50 }"
        #expect(try #require(fields(form)) == ["query GetUser {a/\t}", variables])

        form.request.body.typedVariables = "{ \"id\": 2"
        #expect(form.request.body.text.sameBytes(as: Self.odd.replacing(variables, with: "{ \"id\": 2")))
        form.request.body.typedVariables = variables
        #expect(form.request.body.text.sameBytes(as: Self.odd))

        form.request.body.typedQuery = "query GetUser {b\r\n\"\\\u{1}\u{7F}\u{2028}한}"
        #expect(form.request.body.text.sameBytes(as: Self.odd.replacing(#"query GetUser {\u0061\/\t}"#, with: "query GetUser {b\\r\\n\\\"\\\\\\u0001\u{7F}\u{2028}한}")))
        form.request.body.typedQuery = "query GetUser {a/\t}"
        #expect(form.request.body.text.sameBytes(as: Self.odd))
    }

    /// The same letters in other bytes are another text.
    @Test func bytesAreCompared() {
        var form = opened("{\"query\":\"{a(s:\\\"\u{AC00}\\\")}\"}")
        form.request.body.typedQuery = "{a(s:\"\u{1100}\u{1161}\")}"
        #expect(form.request.body.text.sameBytes(as: "{\"query\":\"{a(s:\\\"\u{1100}\u{1161}\\\")}\"}"))
    }

    /// Emptied, the key goes with one comma; typed again, it is back in its place.
    @Test(arguments: [
        (#"{"query":"{a}","variables":{}}"#, #"{"query":"{a}"}"#), (#"{"variables":null,"query":"{a}"}"#, #"{"query":"{a}"}"#),
        (#"{ "variables" : {} , "query":"{a}" , "x":1 }"#, #"{ "query":"{a}" , "x":1 }"#), (#"{"query":"{a}" , "variables" : {} , "x":1}"#, #"{"query":"{a}"  , "x":1}"#),
        (#"{"x":[{"variables":1}],"variables":{},"query":"{a}"}"#, #"{"x":[{"variables":1}],"query":"{a}"}"#),
    ])
    func emptiedVariablesAreLeftOut(_ text: String, _ without: String) {
        var form = opened(text)
        let shown = form.request.body.typedVariables
        for blank in ["", " \r\n\t"] {
            form.request.body.typedVariables = blank
            #expect(form.request.body.text == without && form.request.body.typedVariables == blank)
            form.request.body.typedVariables = shown
            #expect(form.request.body.text == text)
        }
    }

    /// A body that had none gets them after the query, spaced as the query is.
    @Test(arguments: [
        (#"{"query":"{a}"}"#, #"{"query":"{a}","variables":{"b":1}}"#), (#"{"x":1, "query": "{a}", "y":2}"#, #"{"x":1, "query": "{a}", "variables": {"b":1}, "y":2}"#),
        ("{\n  \"query\" : \"{a}\"\n}", "{\n  \"query\" : \"{a}\",\n  \"variables\" : {\"b\":1}\n}"),
    ])
    func newVariablesFollowTheQuery(_ text: String, _ with: String) {
        var form = opened(text)
        form.request.body.typedVariables = #"{"b":1}"#
        #expect(form.request.body.text == with)
        form.request.body.typedQuery = "{b}"
        #expect(form.request.body.text == with.replacing("{a}", with: "{b}"))
        form.request.body.typedVariables = ""
        form.request.body.typedQuery = "{a}"
        #expect(form.request.body.text == text)
    }

    /// Broken, or closing the body early, what is typed stays in its own field, and saves.
    @Test(arguments: ["{", "}", "{\"a\":", "1}, \"query\": \"{b}\"", "{}, \"variables\": {}", "\"", "\u{FEFF}{}", "nul"])
    func brokenVariablesStayInTheirField(_ typed: String) throws {
        var form = opened(#"{"query":"{a}","variables":{},"x":1}"#)
        form.request.body.typedVariables = typed
        let text = #"{"query":"{a}","variables":"# + typed + #","x":1}"#
        #expect(form.request.body.text.sameBytes(as: text))
        form.settleBodyEditor()
        form.rewriteTab = .response
        form.rewriteTab = .request
        #expect(try #require(fields(form)) == ["{a}", typed])
        form.request.body.typedQuery = "{b}"
        #expect(form.request.body.text.sameBytes(as: text.replacing("\"{a}\"", with: "\"{b}\"")) && form.request.body.typedVariables == typed)
        let rule = try RuleFormCheck.check(form, id: "r", source: .app, others: []).get()
        #expect(rule.replaceRequestBody?.text?.sameBytes(as: form.request.body.text) == true)
        #expect(fields(RuleForm(rule: rule)) == nil)
    }

    // MARK: operationName

    @Test func aNameThatWasTheOperationsFollowsIt() {
        var form = opened(#"{"operationName":"Get\u0055ser","query":"query GetUser { a }"}"#)
        func name(after query: String) -> String? {
            form.request.body.typedQuery = query
            return form.request.body.graphQL?.operationName
        }
        #expect(name(after: "query GetUse { a }") == "GetUse")
        #expect(form.request.body.text == #"{"operationName":"GetUse","query":"query GetUse { a }"}"#)
        // For the moment there is none, more than one, or no document: the last stays.
        for query in ["query { a }", "query A { a } query B { b }", "query Get", ""] { #expect(name(after: query) == "GetUse", "\(query)") }
        #expect(name(after: "mutation SaveUser { a }") == "SaveUser")
        #expect(name(after: "query GetUser { a }") == "GetUser")
        #expect(form.request.body.text == #"{"operationName":"Get\u0055ser","query":"query GetUser { a }"}"#)
    }

    @Test(arguments: [
        (#""operationName":"B","query":"query A { a }""#, "A", "B"), (#""operationName":"A","query":"query A { a } query B { b }""#, nil, "A"),
        (#""operationName":null,"query":"query A { a }""#, nil, nil), (#""operationName":"","query":"query A { a }""#, nil, ""),
        (#""operationName":1,"query":"query A { a }""#, nil, nil), (#""query":"query A { a }""#, nil, nil),
    ] as [(String, String?, String?)])
    func anyOtherNameStays(_ members: String, _ operation: String?, _ name: String?) throws {
        var form = opened("{" + members + "}")
        func stray() throws -> String? {
            GraphQLReading(try #require(form.request.body.graphQL), text: form.request.body.text, declared: nil).strayName
        }
        #expect(form.request.body.graphQL?.operationName == name)
        #expect(try stray() == (operation == nil ? nil : name))
        form.request.body.typedQuery = "query C { c }"
        #expect(form.request.body.graphQL?.operationName == name)
        #expect(form.request.body.text.contains(members.prefix(while: { $0 != "," })) || operation == nil)
        #expect(try stray() == (name?.isEmpty == false ? name : nil))
        // Half typed, it cannot be told.
        form.request.body.typedQuery = "query C {"
        #expect(try stray() == nil)
    }

    // MARK: Choosing the format

    @Test func anEmptyBodyIsWrittenOnlyOnceTyped() throws {
        for blank in ["", " \n"] {
            var form = chosen(blank)
            #expect(try #require(fields(form)) == ["", ""] && form.request.body.text == blank)
            #expect(form.request.headers.map(\.value) == ["application/json"] && form.bodyType(.request) == .format(.graphQL))
            form.request.body.typedVariables = "{"
            #expect(form.request.body.text == #"{"query":"","variables":{}"#)
            form.request.body.typedVariables = "{}"
            form.request.body.typedQuery = "{\n  a\n}"
            #expect(form.request.body.text == #"{"query":"{\n  a\n}","variables":{}}"#)
            form.request.body.typedQuery = ""
            form.request.body.typedVariables = ""
            #expect(form.request.body.text == blank)
        }
    }

    /// A document alone becomes the query; under a type that is not JSON it is itself again until something is typed.
    @Test(arguments: [document, "{ a }", "# note\r\nfragment F on U { a(s: \"\\\"\") }"])
    func aDocumentIsPutIntoABody(_ text: String) throws {
        let form = chosen(text)
        #expect(try #require(fields(form)) == [text, ""])
        #expect(GraphQLOperation.operations(inQuery: form.request.body.typedQuery) != nil)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(form.request.body.text.utf8)) as? [String: String])
        #expect(object == ["query": text])
        for format in [BodyFormat.text, .html, .form] {
            var other = form
            other.chooseBodyFormat(format, .request)
            #expect(other.request.body.text.sameBytes(as: text) && fields(other) == nil)
            other = form
            other.request.body.typedQuery += " "
            let written = other.request.body.text
            other.chooseBodyFormat(format, .request)
            #expect(other.request.body.text.sameBytes(as: written) && written.contains("query"))
        }
        var json = form
        json.chooseBodyFormat(.json, .request)
        #expect(json.request.body.text.sameBytes(as: form.request.body.text) && fields(json) == nil)
    }

    @Test(arguments: [
        ("hello", GraphQLRefusal.unreadable), ("{\"a\":", .unreadable), ("{\"query\":\"{a}\",\"variables\":{", .unreadable), ("{ \"a\" }", .unreadable),
        ("{}", .noQuery), ("[1]", .noQuery), ("{\"query\":{}}", .noQuery), ("{\"query\":\"{a}\",\"query\":\"{a}\"}", .repeatedKey),
        ("{\"query\":\"{a}\",\"\\ud800\":1,\"\\uD800\":2}", .repeatedKey), ("{\"\\udc00\":1,\"query\":\"{a}\"}", .repeatedKey),
        ("{\"query\":\"\\udc00\"}", .halfCharacter), (String(repeating: "a", count: BodyReading.limit + 1), .tooLong),
    ])
    func aTextOfAnotherKindIsLeftAlone(_ text: String, _ refusal: GraphQLRefusal) {
        var form = RuleForm.rewriting()
        form.setReplacesBody(true, .request)
        form.request.body.text = text
        form.request.headers = [RewriteRow(name: "Content-Type", value: "text/plain")]
        let before = form.request.headers
        form.chooseBodyFormat(.graphQL, .request)
        #expect(form.request.body.graphQLRefusal == refusal && fields(form) == nil)
        #expect(form.request.body.text.sameBytes(as: text) && form.request.headers == before)
        var typed = form
        typed.request.body.text += " "
        #expect(typed.request.body.graphQLRefusal == nil)
        form.chooseBodyFormat(.json, .request)
        #expect(form.request.body.graphQLRefusal == nil && form.request.body.text.sameBytes(as: text))
    }

    /// A query half typed opens as JSON, and can be asked for as GraphQL again.
    @Test func aQueryOfAnyTextCanBeChosen() throws {
        let text = #"{"query":"query GetUser {","variables":{}}"#
        #expect(fields(opened(text)) == nil)
        #expect(try #require(fields(chosen(text))) == ["query GetUser {", "{}"])
        // A type of the person's own that is JSON's stays.
        var form = opened(text, type: "application/graphql+json")
        form.chooseBodyFormat(.graphQL, .request)
        #expect(form.request.headers.map(\.value) == ["application/graphql+json"] && fields(form) != nil)
    }

    /// JSON chosen is the whole text for as long as the form is open.
    @Test func chosenJSONStaysWhole() {
        let text = #"{"query":"{ a }","variables":{}}"#
        var form = opened(text)
        form.chooseBodyFormat(.json, .request)
        #expect(fields(form) == nil && form.bodyType(.request) == .format(.json) && form.request.body.text == text)
        form.settleBodyEditor()
        #expect(fields(form) == nil)
        form.chooseBodyFormat(.graphQL, .request)
        #expect(fields(form) != nil && form.request.body.text == text)
        form.chooseBodyFormat(nil, .request)
        #expect(fields(form) != nil && form.bodyType(.request) == .automatic && form.request.headers.isEmpty)
    }

    @Test func automaticKeepsNoFieldsWithoutADocument() {
        var form = chosen("")
        form.chooseBodyFormat(nil, .request)
        #expect(fields(form) == nil && form.request.body.text.isEmpty)
    }

    /// Typed as JSON, a request becomes fields when the editor comes on screen again, not while it is typed.
    @Test func typingDoesNotChangeTheEditor() {
        var form = opened("{", type: nil)
        form.request.body.text = #"{"query":"{ a }"}"#
        #expect(fields(form) == nil)
        form.settleBodyEditor()
        #expect(fields(form) != nil)
        // Nor does typing the document away.
        form.request.body.typedQuery = "신발"
        form.settleBodyEditor()
        #expect(fields(form) == ["신발", ""])
    }

    // MARK: What is said

    func reading(_ variables: String, declared: String? = "application/json", around text: String = #"{"query":"{a}","variables":{}}"#) throws -> GraphQLReading {
        var form = opened(text)
        form.request.body.typedVariables = variables
        return GraphQLReading(try #require(form.request.body.graphQL), text: form.request.body.text, declared: declared)
    }

    @Test func linesAreCountedInTheVariables() throws {
        let around = "{\n\n\"query\":\"{a}\",\n\"variables\":{}\n}"
        for (typed, problem) in [("{\r\n\"a\": 1\r\n\"b\": 2}", JSONProblem.line(3)), ("{\n\"a\": 1,\n}", .trailingComma(line: 2)), ("{\n", .endsEarly), ("{}\n}", .line(2)), ("\u{FEFF}{}", .line(1))] {
            let read = try reading(typed, around: around)
            #expect(read.problem == problem && !read.canIndent && !read.variablesAreNoObject, "\(typed)")
        }
        #expect(try reading("{\n", declared: nil).sentType == BodyFormat.text.contentType)
        #expect(try reading("{ \"a\": 1 }").canIndent)
    }

    @Test func variablesOfAnotherKindAreSaid() throws {
        for typed in ["[]", "1", "\"a\"", "true"] { #expect(try reading(typed).variablesAreNoObject && reading(typed).problem == nil) }
        for typed in ["", " ", "null", " null ", "{}", "{\"a\":[]}"] {
            let read = try reading(typed)
            #expect(!read.variablesAreNoObject && read.problem == nil && read.canIndent == typed.contains { !$0.isWhitespace })
        }
    }

    /// Variables that end before their text does, in a body that is JSON all the
    /// same: no line of theirs is wrong, and the rest goes in as other keys.
    @Test(arguments: [#"{},"operationName":"B""#, "{}, \"x\": 1", "1,\n\"a\":{}", #"{}, "variables": {}"#])
    func variablesThatBecomeKeysAreSaid(_ typed: String) throws {
        for text in [#"{"query":"{a}","variables":{}}"#, #"{"variables":{},"query":"{a}"}"#] {
            let read = try reading(typed, around: text)
            #expect(read.variablesBecomeKeys && read.problem == nil && !read.variablesAreNoObject && !read.canIndent, "\(read)")
        }
        // The engine's parser refuses it besides.
        let refused = try reading(typed + #","y":1e400"#, declared: nil)
        #expect(refused.variablesBecomeKeys && refused.problem == .sentAsText)
        // With the body broken too, it is the line that is said.
        #expect(try !reading(typed + ",").variablesBecomeKeys && reading(typed + ",").problem != nil)
        for whole in ["{}", "", "{", "{}}", "[]", "\u{FEFF}{}"] { #expect(try !reading(whole).variablesBecomeKeys, "\(whole)") }
    }

    /// A name is said on one line and short, whatever is in it.
    @Test func aStrayNameIsSaidOnOneLine() {
        func named(_ name: String) -> String { Copy.strayOperationName("|" + name + "|").components(separatedBy: "|").dropFirst().dropLast().joined(separator: "|") }
        for name in ["GetUser", "", "이름 \"a\"", "👩🏽"] { #expect(named(name) == name) }
        #expect(named("B\r\nZ\t\u{0}\u{85}\u{2028}\u{202E}") == #"B\r\nZ\t\u0000\u0085\u2028\u202e"#)
        for name in [String(repeating: "\n", count: 38), String(repeating: "\u{2029}", count: 5_000), String(repeating: "a", count: 60_000), "e" + String(repeating: "\u{301}", count: 5_000)] {
            let said = Copy.strayOperationName(name)
            #expect(said.unicodeScalars.count < 150 && !said.unicodeScalars.contains { TextLines.isBreak(UInt16(truncatingIfNeeded: $0.value)) }, "\(said)")
        }
    }

    /// A number the engine's parser refuses, in the variables or beside them.
    @Test func aBodySentAsTextIsSaid() throws {
        #expect(try reading("{\"a\":1e400}", declared: nil).problem == .sentAsText)
        #expect(try reading("", declared: nil, around: #"{"query":"{a}","x":1e400}"#).problem == .sentAsText)
        #expect(try reading("{\"a\":1e400}").problem == nil)
    }

    @Test func theHintIsThereWhileNoNameNarrowsTheRule() {
        var form = opened(#"{"query":"{ a }"}"#)
        #expect(form.graphQLBodyHint == Copy.graphQLBodyTakesEveryRequest)
        form.graphQLNames = "GetUser"
        #expect(form.graphQLBodyHint == nil)
        form.graphQLNames = " "
        #expect(form.graphQLBodyHint != nil)
        form.chooseBodyFormat(.json, .request)
        #expect(form.graphQLBodyHint == nil)
    }

    // MARK: Colours and typing help

    static func kinds(_ text: String) -> [String] {
        let units = Array(text.utf16)
        return SyntaxSpans.find(units, .graphQL).filter { $0.kind != .punctuation }.map { "\($0.kind) " + String(decoding: units[$0.range], as: UTF16.self) }
    }

    @Test func theColoursOfADocument() {
        #expect(Self.kinds("query Q($a: Int = -1.5e+2) @live { on: query(b: $a, c: true) ...F ... on User @skip(if: false) { true } } # {") == [
            "keyword query", "name Q", "variable $a", "name Int", "number -1.5e+2", "directive @live", "name on", "name query", "name b", "variable $a", "name c",
            "keyword true", "name F", "keyword on", "name User", "directive @skip", "name if", "keyword false", "name true", "comment # {",
        ])
        #expect(Self.kinds("fragment F on U { a(s: \"\\\"}\", o: {k: null}) }") == ["keyword fragment", "name F", "keyword on", "name U", "name a", "name s", "string \"\\\"}\"", "name o", "name k", "keyword null"])
        #expect(Self.kinds("{a(s: \"\"\"x \"\n\\\"\"\" y\"\"\", t: \"\")}") == ["name a", "name s", "string \"\"\"x \"\n\\\"\"\" y\"\"\"", "name t", "string \"\""])
        // Left open, a text ends with its line and one in three quotes does not.
        #expect(Self.kinds("\"a\nb") == ["string \"a", "name b"] && Self.kinds("\"\"\"a\nb") == ["string \"\"\"a\nb"] && Self.kinds("$ @ 한") == [])
    }

    typealias Case = TypingHelpTests.Case

    @Test(arguments: [
        Case(.graphQL, "|", "{", "{|}"), Case(.graphQL, "query A|", "(", "query A(|)"), Case(.graphQL, "a(b: |)", "[", "a(b: [|])"), Case(.graphQL, "a(b: |)", "\"", "a(b: \"|\")"),
        Case(.graphQL, "|", "'", nil), Case(.graphQL, "|", "`", nil), Case(.graphQL, "|a", "{", nil), Case(.graphQL, "a|", "\"", nil),
        Case(.graphQL, "# |", "{", nil), Case(.graphQL, "# a\n|", "{", "# a\n{|}"), Case(.graphQL, "\"a |\"", "(", nil), Case(.graphQL, "\"\"\"a\n|", "{", nil), Case(.graphQL, "\"\"|", "\"", nil),
        Case(.graphQL, "|a b|", "{", "{|a b|}"), Case(.graphQL, "a(b: |c|)", "\"", "a(b: \"|c|\")"),
        Case(.graphQL, "{|}", "\n", "{\n  |\n}"), Case(.graphQL, "{\n  a {|\n}", "\n", "{\n  a {\n    |\n  }\n}"), Case(.graphQL, "{|\n# }", "\n", "{\n  |\n}\n# }"),
        Case(.graphQL, "{ # note\n  a(|", "\n", "{ # note\n  a(\n    |\n  )"), Case(.graphQL, "# {|", "\n", "# {\n|"),
        Case(.graphQL, "{\n  a {\n    b\n    |", "}", "{\n  a {\n    b\n  }|"), Case(.graphQL, "a|", "in", "  a|"),
    ])
    func typingHelp(_ item: Case) { #expect(TypingHelpTests.press(item) == item.after) }
}

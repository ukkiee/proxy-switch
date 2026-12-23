import Foundation
import Testing
@testable import ProxySwitchCore

/// What a GraphQL operation name is, and which one a request has.
@Suite struct GraphQLNameTests {
    /// A body as a client sends it; what is asked of it must not hang on the key order.
    func body(_ members: [String: Any]) throws -> [UInt8] {
        Array(try JSONSerialization.data(withJSONObject: members, options: [.sortedKeys]))
    }

    @Test func typedNamesSplitAtCommasAndSpacesAndKeepTheirCase() {
        #expect(GraphQLOperation.parse(["GetUser, saveUser", "_x9"]) == .success(["GetUser", "saveUser", "_x9"]))
        #expect(GraphQLOperation.parse(["GetUser getuser  GetUser"]) == .success(["GetUser", "getuser"]))
        #expect(GraphQLOperation.parse(["GetUser,"]) == .failure(.empty))
        #expect(GraphQLOperation.parse([]) == .failure(.empty))
        #expect(GraphQLOperation.parse([" "]) == .failure(.empty))
        #expect(GraphQLOperation.text(["b", "a", "C"]) == "C, a, b")
    }

    @Test(arguments: ["9lives", "Get-User", "Get.User", "사용자", "\u{212A}elvin", "Get\u{0301}", "Get\u{0}"])
    func aTextOutsideTheGrammarIsNoName(_ text: String) {
        #expect(!GraphQLOperation.isName(text))
        #expect(GraphQLOperation.parse([text]) == .failure(.notAllowed(text)))
    }

    @Test func lengthAndCountStopAtTheirLimits() {
        let longest = String(repeating: "a", count: 128)
        #expect(GraphQLOperation.isName(longest))
        #expect(!GraphQLOperation.isName(longest + "a"))
        #expect(!GraphQLOperation.isName(""))
        let names = (0..<33).map { "Op\($0)" }
        #expect(GraphQLOperation.problem(Set(names.prefix(32))) == nil)
        #expect(GraphQLOperation.problem(Set(names)) == .tooMany)
    }

    /// Every operation in order; nothing for a text that is no request document.
    @Test func aDocumentsOperations() {
        for (query, names) in [
            ("query A { a } mutation { b } fragment F on U { c } subscription C { d }", ["A", nil, "C"]), ("fragment F on U { query }", []), ("{ ...F }", [nil]),
            ("# query X { a }\n{ a(s: \"query Y { b }\") }", [nil]),
        ] as [(String, [String?])] { #expect(GraphQLOperation.operations(inQuery: query) == names, "\(query)") }
        for text in ["", "shoes", "신발", "query shoes", "query A {", "{}", "{ \"match\": {} }", "{ 1 }", "type A { a: Int }", "{ a } }", "# { a }"] {
            #expect(GraphQLOperation.operations(inQuery: text) == nil, "\(text)")
        }
    }

    // MARK: Body

    @Test func operationNameWinsOverTheQuery() throws {
        #expect(GraphQLOperation.name(inBody: try body(["operationName": "GetUser", "query": "query Other { a }", "variables": ["operationName": "No"]])) == "GetUser")
        // Two operations: the server runs the one operationName says.
        #expect(GraphQLOperation.name(inBody: try body(["operationName": "B", "query": "query A { a } mutation B { b }"])) == "B")
        // A name a rule could never hold is not looked for elsewhere.
        #expect(GraphQLOperation.name(inBody: try body(["operationName": "not a name", "query": "query A { a }"])) == nil)
        #expect(GraphQLOperation.name(inBody: try body(["operationName": 3, "query": "query A { a }"])) == nil)
    }

    @Test func aMissingNullOrEmptyOperationNameFallsBackToTheQuery() throws {
        let query = "mutation SaveUser($a: Int) { save(a: $a) { id } }"
        #expect(GraphQLOperation.name(inBody: try body(["query": query])) == "SaveUser")
        #expect(GraphQLOperation.name(inBody: try body(["query": query, "operationName": NSNull()])) == "SaveUser")
        #expect(GraphQLOperation.name(inBody: try body(["query": query, "operationName": ""])) == "SaveUser")
    }

    @Test(arguments: [
        #"[{"operationName":"GetUser","query":"query GetUser { a }"}]"#,
        #"{"operationName":"GetUser""#,
        #"{"operationName":"GetUser"} trailing"#,
        "query GetUser { a }",
        #""GetUser""#,
        "{ user { id } }",
        #"{"variables":{"operationName":"GetUser"}}"#,
        #"{"extensions":{"persistedQuery":{"version":1,"sha256Hash":"ab"}}}"#,
        "", "   ",
    ])
    func abodyWithoutOneNamedOperationHasNoName(_ text: String) {
        #expect(GraphQLOperation.name(inBody: Array(text.utf8)) == nil)
    }

    /// What JSONSerialization reads otherwise than a server's parser: each
    /// would hide a mutation a rule is there to stop.
    @Test func aNameAServerWouldReadIsFoundInUnusualJSON() {
        let nested = String(repeating: "[", count: 5_000) + String(repeating: "]", count: 5_000)
        for (text, name) in [
            // JSON.parse keeps the last of a repeated key.
            (#"{"operationName":"GetUser","operationName":"SaveUser"}"#, "SaveUser"),
            (#"{"variables":{"text":"\ud83d"},"operationName":"SaveUser"}"#, "SaveUser"),
            (#"{"variables":\#(nested),"operationName":"SaveUser"}"#, "SaveUser"),
            (#"{"operation\u004eame":"Save\u0055ser"}"#, "SaveUser"),
            ("\u{FEFF} \r\n\t" + #"{ "variables" : null , "n" : -1.5e3, "operationName" : "SaveUser" } "# + "\n", "SaveUser"),
            (#"{"variables":{"a":"}\"]"},"query":"mutation SaveUser{ a }"}"#, "SaveUser"),
        ] {
            #expect(GraphQLOperation.name(inBody: Array(text.utf8)) == name, "\(text.prefix(80))")
        }
    }

    /// A server refuses the whole body for one of these, so no operation runs
    /// under the name beside it, however deep the mistake is.
    @Test(arguments: [
        #"{"a" 1}"#, #"{"a":}"#, #"{"a":1,}"#, "{1:2}", "{a:1}", #"{"a":1 "b":2}"#, #"{,"a":1}"#, #"{"a"}"#,
        "[1 2]", "[1,]", "[,1]", "[1,,2]", "[}", "{]", #"[{"a":[1}]"#, "[1", "]",
        "tru", "True", "nulll", "NaN", "undefined", "falsefalse",
        "01", "-", "+1", ".5", "1.", "1e", "1e+", "0x1", "1.2.3", "--1",
        #""\x""#, #""\u12G4""#, #""\u+123""#, #"["a" "b"]"#, "'a'", "// a",
    ])
    func aBodyWithAMistakeInAValueNobodyAskedForHasNoName(_ value: String) {
        for text in [#"{"variables":\#(value),"operationName":"GetUser"}"#, #"{"variables":{"a":[\#(value)]},"operationName":"GetUser"}"#,
                     #"{"operationName":"GetUser","variables":\#(value)}"#] {
            #expect(GraphQLOperation.name(inBody: Array(text.utf8)) == nil, "\(text)")
        }
    }

    @Test func everyKindOfValueIsSteppedOver() {
        let depth = 200_000
        for value in [
            "0", "-0", "-0.0e-0", "10.25E+3", "1e400", "true", "false", "null", "[]", "{}", "[ ]", "{ }", " [ 1 , [ ] , { } ] ",
            #"{"a":{"b":[null,true,{"c":"d"}],"a":1},"a":2}"#, #"["\ud83d","\"]}",""]"#, "[\"a\tb\u{1}\"]",
            String(repeating: "[", count: depth) + String(repeating: "]", count: depth),
            String(repeating: #"{"a":"#, count: depth) + "0" + String(repeating: "}", count: depth),
        ] {
            let text = #"{"variables":\#(value),"operationName":"GetUser"}"#
            #expect(GraphQLOperation.name(inBody: Array(text.utf8)) == "GetUser", "\(text.prefix(80))")
        }
    }

    /// A server cannot read such a body as JSON, wherever the bytes are; an
    /// escape for half a character is only odd, and U+FFFD itself is text.
    @Test func aBodyThatIsNotUTF8HasNoName() {
        func name(_ value: [UInt8]) -> String? {
            GraphQLOperation.name(inBody: Array(#"{"operationName":"GetUser","variables":{""#.utf8) + value + Array(#"":""#.utf8) + value + Array(#""}}"#.utf8))
        }
        for wrong: [UInt8] in [[0xFF], [0x80], [0xC3], [0xC0, 0xAF], [0xED, 0xA0, 0x80], [0xF4, 0x90, 0x80, 0x80]] {
            #expect(name(wrong) == nil, "\(wrong)")
        }
        for right in ["\u{FFFD}", "사용자 😀", #"\ud83d"#, #"\udc00\ud83d"#, "\u{1}", ""] {
            #expect(name(Array(right.utf8)) == "GetUser", "\(right)")
        }
    }

    // MARK: Query

    @Test(arguments: [
        ("query GetUser { user { id } }", "GetUser"),
        ("query GetUser($id: ID = \"}{\", $in: Input = {query: {a: 1}}) @live(if: true) { user(id: $id) { id } }", "GetUser"),
        ("subscription OnChange{a}", "OnChange"),
        ("# query Commented { a }\nquery GetUser { a # } mutation B { b }\n }", "GetUser"),
        ("query GetUser { say(text: \"mutation B { b }\", more: \"a \\\" } query C {\") }", "GetUser"),
        ("query GetUser { say(text: \"\"\"mutation \"B\" { \\\"\"\" } query C {\"\"\") }", "GetUser"),
        ("fragment query on User { mutation } query GetUser { ...query }", "GetUser"),
        ("query GetUser { ...F } fragment F on User @d(a: {b: 1}) { id }", "GetUser"),
        ("query GetUser { query mutation { subscription } alias: mutation(query: {mutation: 1}) }", "GetUser"),
        ("query query { a }", "query"),
        ("\u{FEFF},,query,GetUser,{a}", "GetUser"),
    ])
    func theOneNamedOperationIsRead(_ query: String, _ name: String) {
        #expect(GraphQLOperation.name(inQuery: query) == name)
    }

    @Test(arguments: [
        "{ user { id } }", "query { a }", "query ($id: ID) { a }", "mutation @d { a }",
        "query A { a } query B { b }", "query A { a } { b }", "query A { a } mutation { b }",
        "fragment F on User { id }", "", "query A", "query A { a", "query A { a } }", "GetUser { a }",
        "query \(String(repeating: "a", count: 129)) { a }",
    ])
    func aQueryWithoutExactlyOneNamedOperationHasNoName(_ query: String) {
        #expect(GraphQLOperation.name(inQuery: query) == nil)
    }

    // MARK: Address

    @Test func aGETIsReadFromItsAddress() throws {
        func name(_ query: String) throws -> String? { GraphQLOperation.name(inAddress: try request("https://api.example.com/graphql" + query)) }
        #expect(try name("?operationName=GetUser&query=query+Other+%7Ba%7D") == "GetUser")
        #expect(try name("?query=query+GetUser+%7B+a+%7D") == "GetUser")
        #expect(try name("?operationName=&query=query%20GetUser%7Ba%7D") == "GetUser")
        #expect(try name("?query=%7Ba%7D") == nil)
        #expect(try name("?operationname=GetUser") == nil)
        #expect(try name("?extensions=%7B%22persistedQuery%22%3A1%7D") == nil)
        #expect(try name("") == nil)
    }

    // MARK: Arriving in parts

    @Test func aBodyThatIsNoObjectIsSettledByItsFirstCharacter() {
        for text in ["[", "--boundary", "a=b", "\u{FEFF}[", " \n["] {
            var reader = GraphQLBodyReader()
            #expect(reader.take(Array(text.utf8)) == .absent, "\(text)")
        }
        var spaces = GraphQLBodyReader()
        #expect(spaces.take(Array("  ".utf8)) == nil)
        #expect(spaces.end() == .absent)
    }

    @Test func anObjectIsReadOnceWholeHoweverItIsCut() {
        let bytes = Array("\u{FEFF} {\"operationName\":\"GetUser\"}".utf8)
        for size in 1...bytes.count {
            var reader = GraphQLBodyReader()
            for start in stride(from: 0, to: bytes.count, by: size) {
                #expect(reader.take(bytes[start..<min(start + size, bytes.count)]) == nil)
            }
            #expect(reader.end() == .named("GetUser"), "in parts of \(size)")
        }
    }

    /// The network cuts a body where it likes, so the same bytes must be
    /// judged the same in one part and in many.
    @Test func aBodyOverTheLimitIsJudgedTheSameHoweverItIsCut() {
        let limit = GraphQLOperation.bodyLimit, mark: [UInt8] = [0xEF, 0xBB, 0xBF]
        func spaces(_ count: Int) -> [UInt8] { [UInt8](repeating: 0x20, count: count) }
        let cases: [(body: [UInt8], answer: GraphQLRequestName)] = [
            (spaces(limit) + Array("[1]".utf8), .unreadable(.tooLarge)),
            (spaces(limit) + Array("{}".utf8), .unreadable(.tooLarge)),
            (mark + spaces(limit - 3) + Array("[".utf8), .unreadable(.tooLarge)),
            (spaces(limit - 1) + Array("[1]".utf8), .absent),
            (spaces(limit - 1) + Array("{}".utf8), .unreadable(.tooLarge)),
            (spaces(limit + 1), .unreadable(.tooLarge)),
        ]
        for (index, item) in cases.enumerated() {
            for cut in [item.body.count, limit + 1, limit, limit - 1, 64 * 1024, 2] {
                var reader = GraphQLBodyReader()
                var answer: GraphQLRequestName?
                var at = 0
                while answer == nil, at < item.body.count {
                    // The first part alone is that small: the rest in parts of two would only take time.
                    let end = min(at + (at > 0 ? max(cut, 64 * 1024) : cut), item.body.count)
                    answer = reader.take(item.body[at..<end])
                    at = end
                }
                #expect(answer ?? reader.end() == item.answer, "case \(index) in parts of \(cut)")
            }
        }
    }

    @Test func aBodyIsReadUpToTheLimitAndNotPastIt() {
        let head = Array(#"{"operationName":"GetUser","query":""#.utf8), tail = Array(#""}"#.utf8)
        let filler = [UInt8](repeating: UInt8(ascii: "a"), count: 1024 * 1024 - head.count - tail.count)
        var fits = GraphQLBodyReader()
        #expect(fits.take(head + filler + tail) == nil)
        #expect(fits.end() == .named("GetUser"))
        var over = GraphQLBodyReader()
        #expect(over.take(head + filler + tail + [0x20]) == .unreadable(.tooLarge))
    }
}

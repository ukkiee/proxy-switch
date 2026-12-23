import AppKit
import ProxySwitchApplication
import ProxySwitchCore
@testable import ProxySwitchPresentation
import ProxySwitchUI
import Testing

/// A GraphQL body's two areas as AppKit has them: each holds its own text,
/// steps to undo and keys, and together they are always the form's body.
@MainActor @Suite(.serialized) struct GraphQLEditorTests {
    typealias Place = TypingHelpWindowTests.Place

    func editing(_ text: String, _ format: BodyFormat? = .graphQL, in place: Place = .form) async throws -> EditorWindow {
        let window = EditorWindow()
        window.store.openAddRewrite()
        window.store.form.pattern = "api.example.com/graphql"
        window.store.setReplacesBody(true, .request)
        window.store.form.request.body.text = text
        window.store.chooseBodyFormat(format, .request)
        if place == .enlarged { window.store.openBodyEditor() }
        await window.settle()
        return window
    }

    func rule(_ text: String) -> Rule {
        Rule(id: "r", match: .pattern("api.example.com/graphql", stripPath: false), target: .passthrough, replaceRequestBody: RequestBodySetting(text: text))
    }

    func areas(_ window: EditorWindow, at place: SourceLocation = #_sourceLocation) throws -> (query: NSTextView, variables: NSTextView) {
        #expect(window.bodies.count == 2, sourceLocation: place)
        return (try #require(window.query, sourceLocation: place), try #require(window.variables, sourceLocation: place))
    }

    /// The areas show `query` and `variables`, the form holds the same, and its body is the two put together.
    func expect(_ window: EditorWindow, _ query: String, _ variables: String, body: String? = nil, _ when: String = "",
                at place: SourceLocation = #_sourceLocation) throws {
        let shown = try areas(window, at: place)
        let held = window.store.form.request.body
        #expect(shown.query.string.sameBytes(as: query) && held.typedQuery.sameBytes(as: query), "\(when): \(shown.query.string)", sourceLocation: place)
        #expect(shown.variables.string.sameBytes(as: variables) && held.typedVariables.sameBytes(as: variables), "\(when): \(shown.variables.string)", sourceLocation: place)
        if let body { #expect(held.text.sameBytes(as: body), "\(when): \(held.text)", sourceLocation: place) }
        // Broken variables cannot be told from the rest by the text alone.
        if let read = try? GraphQLBody.read(held.text).get() {
            #expect(read.query.sameBytes(as: query) && read.variables == variables.trimmingCharacters(in: .whitespacesAndNewlines), "\(when)", sourceLocation: place)
        }
    }

    func focus(_ area: NSTextView, in window: EditorWindow) async {
        #expect(window.focus(area))
        await window.settle()
    }

    // MARK: Typing

    @Test(arguments: Place.allCases)
    func aRequestTypedFromNothing(_ place: Place) async throws {
        let window = try await editing("", in: place)
        try expect(window, "", "", body: "")
        let (query, variables) = try areas(window)
        await focus(query, in: window)
        query.press("query GetUser($id: ID!) {⏎user(id: $id) { name")
        #expect(query.marked == "query GetUser($id: ID!) {\n  user(id: $id) { name| }\n}" || query.marked == "query GetUser($id: ID!) {\n  user(id: $id) { name|}\n}")
        await window.settle()
        await focus(variables, in: window)
        variables.press("{⏎\"id\": \"1")
        #expect(variables.marked == "{\n  \"id\": \"1|\"\n}")
        await window.settle()
        try expect(window, query.string, "{\n  \"id\": \"1\"\n}",
                   body: "{\"query\":\"query GetUser($id: ID!) {\\n  user(id: $id) { name}\\n}\",\"variables\":{\n  \"id\": \"1\"\n}}")
        #expect(window.store.form.request.headers.map(\.value) == ["application/json"] && window.values.contains("GraphQL"))
        // Emptied by hand it is the empty body it was.
        for area in [query, variables] {
            await focus(area, in: window)
            area.selectAll(nil)
            area.press("⌫")
            await window.settle()
        }
        try expect(window, "", "", body: "")
    }

    /// Each area undoes its own steps, whatever was typed in the other since.
    @Test(arguments: Place.allCases)
    func eachAreaUndoesItsOwn(_ place: Place) async throws {
        let text = #"{"operationName":"A","query":"query A { a }","variables":{"b": 1}}"#
        let window = try await editing(text, in: place)
        let (query, variables) = try areas(window)
        await focus(query, in: window)
        query.setSelectedRange(NSRange(location: 7, length: 0))
        query.press("B")
        await window.settle()
        await focus(variables, in: window)
        variables.setSelectedRange(NSRange(location: 7, length: 0))
        variables.press(",")
        await window.settle()
        let both = #"{"operationName":"AB","query":"query AB { a }","variables":{"b": 1,}}"#
        try expect(window, "query AB { a }", "{\"b\": 1,}", body: both, "typed")
        for turn in 1...2 {
            query.undoManager?.undo()
            await window.settle()
            try expect(window, "query A { a }", "{\"b\": 1,}", body: #"{"operationName":"A","query":"query A { a }","variables":{"b": 1,}}"#, "query undone \(turn)")
            variables.undoManager?.undo()
            await window.settle()
            try expect(window, "query A { a }", "{\"b\": 1}", body: text, "both undone \(turn)")
            #expect(query.undoManager?.canUndo == false && variables.undoManager?.canUndo == false)
            query.undoManager?.redo()
            variables.undoManager?.redo()
            await window.settle()
            try expect(window, "query AB { a }", "{\"b\": 1,}", body: both, "redone \(turn)")
        }
    }

    /// The query's steps take operationName along, to the value it had at each:
    /// through a query of two operations, of none, and of no name, which leave
    /// the name as it was. What was typed in the variables since stays.
    @Test(arguments: Place.allCases)
    func undoingTheQueryPutsItsNameBack(_ place: Place) async throws {
        func text(_ query: String, _ name: String, _ variables: String) -> String { "{\"operationName\":\"\(name)\", \"query\":\"\(query)\",\"variables\":\(variables),\"x\":1.0}" }
        let window = try await editing(text("query A {a}", #"\u0041"#, "{}"), in: place)
        let (query, variables) = try areas(window)
        func select(_ from: Int, _ length: Int) { query.setSelectedRange(NSRange(location: from, length: length)) }
        var states = [(query: "query A {a}", name: #"\u0041"#)]
        func expectState(_ step: Int, _ typed: String, _ when: String, at here: SourceLocation = #_sourceLocation) throws {
            let state = states[step]
            try expect(window, state.query, typed, body: text(state.query, state.name, typed), "\(when) \(step)", at: here)
        }
        let steps: [(edit: () -> Void, query: String, name: String)] = [
            ({ select(11, 0); query.insertText(" mutation B {b}", replacementRange: NSRange(location: NSNotFound, length: 0)) }, "query A {a} mutation B {b}", #"\u0041"#),
            ({ select(0, 12); query.press("⌫") }, "mutation B {b}", "B"),
            ({ select(10, 0); query.compose("C") }, "mutation BC {b}", "BC"),
            ({ select(0, 11); query.press("⌫") }, " {b}", "BC"),
            ({ select(0, 4); query.press("⌫") }, "", "BC"),
            ({ query.insertText("query D {d}", replacementRange: NSRange(location: NSNotFound, length: 0)) }, "query D {d}", "D"),
        ]
        for (index, step) in steps.enumerated() {
            await focus(query, in: window)
            query.breakUndoCoalescing()
            step.edit()
            await window.settle()
            if query.hasMarkedText() { query.unmarkText() }
            query.breakUndoCoalescing()
            states.append((step.query, step.name))
            try expectState(index + 1, "{}", "typed")
        }
        await focus(variables, in: window)
        variables.insertText(#"{"id":[3]}"#, replacementRange: NSRange(location: 0, length: 2))
        await window.settle()
        var typed = #"{"id":[3]}"#
        let last = states.count - 1
        for turn in 1...2 {
            for step in (0..<last).reversed() {
                query.undoManager?.undo()
                await window.settle()
                try expectState(step, typed, "undone, turn \(turn), to")
                let saved = try window.store.checkForm(newID: { "new" }).get().rule.replaceRequestBody?.text
                #expect(saved == text(states[step].query, states[step].name, typed))
                if step == 2, turn == 1 {
                    // Laid out in between, which is the variables' own step.
                    #expect(window.press(Copy.bodyIndent))
                    await window.settle()
                    typed = "{\n  \"id\": [\n    3\n  ]\n}"
                    try expectState(step, typed, "laid out at")
                }
            }
            #expect(query.undoManager?.canUndo == false)
            for step in 1...last {
                query.undoManager?.redo()
                await window.settle()
                try expectState(step, typed, "redone, turn \(turn), to")
            }
            #expect(query.undoManager?.canRedo == false)
        }
    }

    /// A name typed key by key is one step, as the query is, and one typed after an undo is followed as before.
    @Test func aNameTypedInOneGoIsOneStep() async throws {
        let window = try await editing(#"{"operationName":"A","query":"query A {a} "}"#)
        let query = try areas(window).query
        await focus(query, in: window)
        query.moveToEnd()
        for key in "query B" {
            query.press(String(key))
            await window.settle()
        }
        query.setSelectedRange(NSRange(location: 0, length: 12))
        query.press("⌫")
        await window.settle()
        query.moveToEnd()
        query.insertText(" {b}", replacementRange: NSRange(location: NSNotFound, length: 0))
        await window.settle()
        try expect(window, "query B {b}", "", body: #"{"operationName":"B","query":"query B {b}"}"#)
        window.store.openBodyEditor()
        await window.settle()
        let enlarged = try areas(window).query
        await focus(enlarged, in: window)
        enlarged.setSelectedRange(NSRange(location: 6, length: 0))
        for key in "ab" {
            enlarged.press(String(key))
            await window.settle()
        }
        try expect(window, "query abB {b}", "", body: #"{"operationName":"abB","query":"query abB {b}"}"#)
        enlarged.undoManager?.undo()
        await window.settle()
        try expect(window, "query B {b}", "", body: #"{"operationName":"B","query":"query B {b}"}"#, "undone on the screen of its own")
        #expect(enlarged.undoManager?.canUndo == false)
        enlarged.setSelectedRange(NSRange(location: 6, length: 0))
        enlarged.press("c")
        await window.settle()
        window.store.back()
        await window.settle()
        try expect(window, "query cB {b}", "", body: #"{"operationName":"cB","query":"query cB {b}"}"#, "back")
    }

    /// A name that did not go with the query stays through its steps.
    @Test func undoingLeavesANameOfItsOwn() async throws {
        let window = try await editing(#"{"operationName":"Z","query":"query A {a}"}"#)
        let query = try areas(window).query
        await focus(query, in: window)
        query.setSelectedRange(NSRange(location: 6, length: 1))
        query.press("Z")
        await window.settle()
        for (turn, shown) in [(true, "query A {a}"), (false, "query Z {a}"), (true, "query A {a}")] {
            if turn { query.undoManager?.undo() } else { query.undoManager?.redo() }
            await window.settle()
            try expect(window, shown, "", body: "{\"operationName\":\"Z\",\"query\":\"\(shown)\"}")
        }
    }

    /// A syllable being composed is the body's at once, and stays whichever way its area goes.
    enum Exit: CaseIterable { case otherArea, tab, enlarge, back, close, keep, json, text, save }

    @Test(arguments: Exit.allCases, [true, false])
    func aComposedSyllableStays(_ exit: Exit, _ inQuery: Bool) async throws {
        let window = try await editing(#"{"query":"{ a }","variables":{}}"#, in: exit == .back ? .enlarged : .form)
        let (query, variables) = try areas(window)
        let area = inQuery ? query : variables
        await focus(area, in: window)
        area.moveToEnd()
        area.compose("하")
        await window.settle()
        #expect(area.hasMarkedText() && window.firstResponder === area)
        area.compose("한")
        let (typedQuery, typedVariables) = inQuery ? ("{ a }한", "{}") : ("{ a }", "{}한")
        let text = "{\"query\":\"\(typedQuery)\",\"variables\":\(typedVariables)}"
        try expect(window, typedQuery, typedVariables, body: text, "composing")
        switch exit {
        case .otherArea: window.focus(inQuery ? variables : query)
        case .tab: window.store.form.rewriteTab = .response
        case .enlarge: window.store.openBodyEditor()
        case .back: window.store.back()
        case .close: window.store.panelClosed()
        case .keep: window.store.setReplacesBody(false, .request)
        case .json: window.store.chooseBodyFormat(.json, .request)
        case .text: window.store.chooseBodyFormat(.text, .request)
        case .save: #expect(try window.store.checkForm(newID: { "new" }).get().rule.replaceRequestBody?.text == text)
        }
        await window.settle()
        #expect(window.store.form.request.body.text == text)
        switch exit {
        case .json, .text: #expect(window.bodies.map(\.string) == [text])
        case .tab, .keep:
            #expect(window.bodies.isEmpty)
            if exit == .tab { window.store.form.rewriteTab = .request } else { window.store.setReplacesBody(true, .request) }
            await window.settle()
            try expect(window, typedQuery, typedVariables, body: text, "back")
        default: try expect(window, typedQuery, typedVariables, body: text, "after")
        }
    }

    // MARK: Away and back

    /// Broken variables, a "}" too many among them, stay in their area for as long as the form is open.
    @Test(arguments: ["{\"a\": ", "{}}, \"x\": {", ""])
    func theAreasStayApartWhereverTheFormGoes(_ typed: String) async throws {
        let window = EditorWindow(rules: [rule(#"{"query":"{ a }","variables":{"a": 1},"x":2}"#)])
        window.store.openEdit("r")
        await window.settle()
        let (_, variables) = try areas(window)
        await focus(variables, in: window)
        variables.insertText(typed, replacementRange: NSRange(location: 0, length: variables.string.utf16.count))
        await window.settle()
        let text = typed.isEmpty ? #"{"query":"{ a }","x":2}"# : "{\"query\":\"{ a }\",\"variables\":\(typed),\"x\":2}"
        try expect(window, "{ a }", typed, body: text, "typed")
        window.store.openBodyEditor()
        await window.settle()
        try expect(window, "{ a }", typed, body: text, "enlarged")
        let query = try areas(window).query
        await focus(query, in: window)
        query.setSelectedRange(NSRange(location: 2, length: 1))
        query.press("b")
        await window.settle()
        let changed = text.replacing("{ a }", with: "{ b }")
        window.store.panelClosed()
        await window.settle()
        try expect(window, "{ b }", typed, body: changed, "closed over the enlarged screen")
        window.store.back()
        await window.settle()
        try expect(window, "{ b }", typed, body: changed, "back")
        window.store.form.rewriteTab = .response
        await window.settle()
        window.store.form.rewriteTab = .request
        await window.settle()
        try expect(window, "{ b }", typed, body: changed, "the other tab and back")
        window.store.jump(to: .settings)
        window.store.panelClosed()
        await window.settle()
        try expect(window, "{ b }", typed, body: changed, "closed over settings")

        guard case .replace(_, let saved, _, _) = try window.store.checkForm(newID: { "new" }).get() else { return }
        #expect(saved.replaceRequestBody?.text == changed)
        let again = EditorWindow(rules: [saved])
        again.store.openEdit("r")
        await again.settle()
        if typed.isEmpty { try expect(again, "{ b }", "", body: changed) } else { #expect(again.bodies.map(\.string) == [changed]) }
    }

    /// Looked at everywhere, a body is not touched.
    @Test func lookingChangesNothing() async throws {
        let text = "{ \"variables\" : null,\r\n\t\"operationName\":\"\\u0041\", \"query\":\"query A {\\r\\n a(s:\\\"\\u00e9🫠\\\") }\" }\n"
        let window = EditorWindow(rules: [rule(text)])
        window.store.openEdit("r")
        await window.settle()
        try expect(window, "query A {\r\n a(s:\"é🫠\") }", "null", body: text)
        for area in window.bodies {
            await focus(area, in: window)
            area.moveToEnd()
        }
        window.draw()
        window.store.openBodyEditor()
        await window.settle()
        for area in window.bodies { await focus(area, in: window) }
        window.store.back()
        await window.settle()
        try expect(window, "query A {\r\n a(s:\"é🫠\") }", "null", body: text)
        guard case .replace(_, let saved, _, _) = try window.store.checkForm(newID: { "new" }).get() else { return }
        #expect(saved == rule(text) && saved.replaceRequestBody?.text?.sameBytes(as: text) == true)
    }

    // MARK: Keys

    @Test(arguments: Place.allCases)
    func theKeysGoBetweenTheAreas(_ place: Place) async throws {
        let window = try await editing(#"{"query":"{ a }","variables":{}}"#, in: place)
        let (query, variables) = try areas(window)
        await focus(query, in: window)
        #expect(window.store.editingBody)
        query.doCommand(by: #selector(NSResponder.insertTab(_:)))
        await window.settle()
        #expect(window.firstResponder === variables && window.store.editingBody)
        window.pressReturn()
        #expect(window.actions.saves == 0)
        variables.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
        await window.settle()
        #expect(window.firstResponder === query && window.store.editingBody)
        window.pressReturn()
        #expect(window.actions.saves == 0)
        try expect(window, "{ a }", "{}")
        window.focus(nil)
        await window.settle()
        #expect(!window.store.editingBody)
        guard place == .form else { return }
        window.pressReturn()
        #expect(window.actions.saves == 1)
    }

    // MARK: Laying out

    @Test func layingOutIsForTheVariablesAlone() async throws {
        let window = try await editing(#"{"query":"{a}","variables":{"b":[1.0]}}"#)
        let (query, variables) = try areas(window)
        await focus(query, in: window)
        #expect(window.press(Copy.bodyIndent))
        await window.settle()
        let laidOut = "{\n  \"b\": [\n    1.0\n  ]\n}"
        try expect(window, "{a}", laidOut, body: "{\"query\":\"{a}\",\"variables\":\(laidOut)}")
        #expect(window.firstResponder === variables)
        variables.undoManager?.undo()
        await window.settle()
        try expect(window, "{a}", #"{"b":[1.0]}"#, body: #"{"query":"{a}","variables":{"b":[1.0]}}"#)
    }

    /// The limit is the whole body's, the query counted.
    @Test func layingOutPastTheLimitIsNotMade() async throws {
        let query = "{a}#" + String(repeating: "x", count: RuleBook.forcedBodyLimit - 40)
        let window = try await editing("{\"query\":\"\(query)\",\"variables\":{\"b\":[1]}}")
        let bytes = window.store.form.request.body.bytes
        #expect(bytes <= RuleBook.forcedBodyLimit)
        #expect(window.press(Copy.bodyIndent))
        await window.settle()
        try expect(window, query, #"{"b":[1]}"#)
        let laidOut = "{\n  \"b\": [\n    1\n  ]\n}"
        let said = Copy.bodyIndentOverLimit(bytes: bytes - 9 + laidOut.utf8.count)
        #expect(window.texts.contains(said), "\(bytes)")
        // It was about this body: with a shorter query the variables fit.
        let area = try areas(window).query
        area.insertText("{a}", replacementRange: NSRange(location: 0, length: area.string.utf16.count))
        await window.settle()
        #expect(!window.texts.contains(said))
        #expect(window.press(Copy.bodyIndent))
        await window.settle()
        try expect(window, "{a}", laidOut)
    }

    // MARK: What is said

    @Test func theVariablesFaultIsSaidAfterThePause() async throws {
        let window = try await editing(#"{"query":"{a}","variables":{}}"#, nil)
        #expect(window.values.contains(Copy.bodyAutomatic(.graphQL)))
        let (_, variables) = try areas(window)
        let said = Copy.variablesProblem(.line(2), sentType: BodyFormat.text.contentType)
        variables.insertText("{\n]", replacementRange: NSRange(location: 0, length: 2))
        try await Task.sleep(for: .milliseconds(150))
        window.layout()
        #expect(!window.texts.contains(said) && window.values.contains(Copy.bodyAutomatic(.graphQL)))
        try await Task.sleep(for: .seconds(1))
        await window.settle()
        #expect(window.texts.contains(said) && window.values.contains(Copy.bodyAutomatic(.text)))
        variables.insertText("[]", replacementRange: NSRange(location: 0, length: 3))
        try await Task.sleep(for: .seconds(1))
        await window.settle()
        #expect(!window.texts.contains(said) && window.texts.contains(Copy.variablesNoObject))
        variables.insertText("", replacementRange: NSRange(location: 0, length: 2))
        await window.settle()
        #expect(!window.texts.contains(Copy.variablesNoObject))
    }

    @Test func theHintAndAStrayNameAreSaid() async throws {
        let window = try await editing(#"{"operationName":"Old","query":"query New { a }"}"#)
        #expect(window.texts.contains(Copy.strayOperationName("Old")) && window.texts.contains(Copy.graphQLBodyTakesEveryRequest))
        window.store.form.graphQLNames = "New"
        await window.settle()
        #expect(!window.texts.contains(Copy.graphQLBodyTakesEveryRequest))
    }

    /// What goes past the variables is said in place of a line, and is saved all the same.
    @Test func variablesThatBecomeKeysAreSaid() async throws {
        let window = try await editing(#"{"query":"query A {a} mutation B {b}","variables":{}}"#)
        let (_, variables) = try areas(window)
        let typed = #"{},"operationName":"B""#
        variables.insertText(typed, replacementRange: NSRange(location: 0, length: 2))
        try await Task.sleep(for: .seconds(1))
        await window.settle()
        #expect(window.texts.contains(Copy.variablesBecomeKeys))
        #expect(!window.texts.contains(Copy.variablesProblem(.line(1), sentType: BodyFormat.json.contentType)))
        let saved = try window.store.checkForm(newID: { "new" }).get().rule.replaceRequestBody?.text
        #expect(saved == "{\"query\":\"query A {a} mutation B {b}\",\"variables\":\(typed)}")
    }

    /// Lines under them leave both areas of the screen of its own a few lines tall.
    @Test(arguments: [String(repeating: #"\n"#, count: 38), String(repeating: "가", count: 3_000)])
    func warningsLeaveTheAreasTheirRoom(_ name: String) async throws {
        let window = try await editing("{\"query\":\"query A {a}\",\"variables\":[],\"operationName\":\"B\(name)Z\"}", in: .enlarged)
        let (query, variables) = try areas(window)
        for area in [query, variables] { #expect(try #require(area.enclosingScrollView).frame.height >= 60, "\(area.enclosingScrollView?.frame.height ?? 0)") }
        #expect(window.texts.contains(Copy.variablesNoObject))
    }

    /// A text GraphQL cannot be read from stays, in the editor it was in, and the reason goes with the next key.
    @Test func aRefusedChoiceLeavesTheEditor() async throws {
        let window = try await editing("hello", .text)
        let body = try #require(window.body)
        window.store.chooseBodyFormat(.graphQL, .request)
        await window.settle()
        #expect(window.bodies == [body] && body.string == "hello" && window.values.contains("Text"))
        #expect(window.texts.contains(Copy.graphQLRefused(.unreadable)))
        body.moveToEnd()
        body.press("!")
        await window.settle()
        #expect(!window.texts.contains(Copy.graphQLRefused(.unreadable)))
    }
}

extension EditorWindow {
    var query: NSTextView? { bodies.first { $0.accessibilityLabel() == Copy.graphQLQueryLabel } }
    var variables: NSTextView? { bodies.first { $0.accessibilityLabel() == Copy.graphQLVariablesLabel } }
}

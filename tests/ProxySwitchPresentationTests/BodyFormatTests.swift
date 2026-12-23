import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

/// The body's format menu against the header rows, which alone hold the
/// format: what opens is what saves, the menu and the rows follow each
/// other, and a body put back to the original takes the menu's type with it.
@Suite struct BodyFormatTests {
    static let written: [(BodyFormat, String)] = [
        (.json, "application/json"), (.graphQL, "application/json"), (.text, "text/plain; charset=utf-8"), (.html, "text/html; charset=utf-8"),
        (.xml, "application/xml"), (.javaScript, "text/javascript; charset=utf-8"), (.form, "application/x-www-form-urlencoded"),
    ]

    func saved(_ form: RuleForm) throws -> Rule {
        try RuleFormCheck.check(form, id: "w", source: .cli, others: []).get()
    }

    func rule(request: String? = nil, requestType: String? = nil, response: String? = nil, responseType: String? = nil) -> Rule {
        Rule(id: "w", source: .cli, match: .pattern("app.example.com/api", stripPath: false), target: .local(port: 3000),
             headers: [HeaderSetting(name: "X-A", value: "1")] + (requestType.map { [HeaderSetting(name: "content-type", value: $0)] } ?? [])
                 + [HeaderSetting(name: "X-B", value: "2")],
             responseHeaders: [ResponseHeader(name: "X-A", value: "1")] + (responseType.map { [ResponseHeader(name: "Content-Type", value: $0)] } ?? [])
                 + [ResponseHeader(name: "X-B", value: "2")],
             dropHeaders: ["Referer"],
             replaceRequestBody: request.map { RequestBodySetting(text: $0) }, replaceResponseBody: response)
    }

    // MARK: Opened and saved untouched

    /// Every type a rule may carry, on both sides, with a body it does not
    /// even fit; also a type alone with the body kept.
    @Test(arguments: written.map(\.1) + ["application/vnd.api+json", "Application/JSON; charset=EUC-KR", "image/svg+xml", "application/x-yaml", "odd", ""])
    func anOpenedRuleSavesBackUnchanged(_ type: String) throws {
        for text in [nil, " a=1&b=%zz&&c \n", "{\"a\": 1.0}\r\n"] {
            let rule = rule(request: text, requestType: type, response: text, responseType: type)
            #expect(try saved(RuleForm(rule: rule)) == rule, "\(type) \(text ?? "kept")")
        }
    }

    /// Values an export left out stay left out, the type's and the body's.
    @Test func leftOutValuesStayLeftOut() throws {
        var rule = rule(request: "a=1", requestType: "application/x-www-form-urlencoded").withoutRequestValues()
        rule.enabled = false
        let form = RuleForm(rule: rule)
        #expect(form.bodyType(.request) == .other(""))
        #expect(try saved(form) == rule)
    }

    // MARK: The menu and the rows

    @Test(arguments: MessageSide.allCases)
    func aChosenFormatIsAHeaderRow(_ side: MessageSide) {
        var form = RuleForm.rewriting()
        form.setReplacesBody(true, side)
        #expect(form.bodyType(side) == .automatic)
        #expect(BodyFormat.choices(side) == Self.written.map(\.0).filter { side == .request || ($0 != .form && $0 != .graphQL) })
        for (format, type) in Self.written where BodyFormat.choices(side).contains(format) {
            form.chooseBodyFormat(format, side)
            #expect(form.rewrite(side).headers.map(\.name) == ["Content-Type"])
            #expect(form.rewrite(side).headers.map(\.value) == [type])
            #expect(form.bodyType(side) == .format(format))
        }
        #expect(form.rewrite(side == .request ? .response : .request).headers.isEmpty)
        form.chooseBodyFormat(nil, side)
        #expect(form.rewrite(side).headers.isEmpty && form.bodyType(side) == .automatic)
    }

    /// The row there is takes the value, a "remove" row too, in its place.
    @Test func anExistingRowIsUsed() {
        var form = RuleForm(rule: rule(request: "{}", requestType: "application/x-yaml"))
        form.chooseBodyFormat(.xml, .request)
        #expect(form.request.headers.map(\.value) == ["1", "application/xml", "2", ""])

        form.request.headers = [RewriteRow(name: "CONTENT-TYPE", action: .drop), RewriteRow(name: "X-A", value: "1")]
        #expect(form.bodyType(.request) == .automatic)
        form.chooseBodyFormat(.json, .request)
        #expect(form.request.headers.map(\.name) == ["CONTENT-TYPE", "X-A"])
        #expect(form.request.headers[0].action == .set && form.request.headers[0].value == "application/json")
    }

    /// Typing in the rows moves the menu, and a value that already reads as the choice stays as typed.
    @Test(arguments: [("application/vnd.api+json", BodyFormat.json), ("text/html; charset=euc-kr", .html), (" TEXT/XML ", .xml),
                      ("application/atom+xml", .xml), ("application/javascript", .javaScript), ("text/plain", .text)])
    func theMenuFollowsTheRowsAndKeepsAFittingValue(_ value: String, _ format: BodyFormat) {
        var form = RuleForm.rewriting()
        form.setReplacesBody(true, .response)
        form.response.headers = [RewriteRow(name: " content-type ", value: value)]
        #expect(form.bodyType(.response) == .format(format))
        form.chooseBodyFormat(format, .response)
        #expect(form.response.headers.map(\.value) == [value])
        form.response.headers[0].action = .drop
        #expect(form.bodyType(.response) == .automatic)
    }

    /// A type of another kind is shown as it is and edited as text; a form's type is one of those in a response.
    @Test func unknownTypesAreKeptAsWritten() {
        var form = RuleForm.rewriting()
        form.response.body = RewriteBody(replaces: true, text: "[1]")
        for value in ["application/x-yaml", "json", "+json", "application/x-www-form-urlencoded"] {
            form.response.headers = [RewriteRow(name: "Content-Type", value: value)]
            #expect(form.bodyType(.response) == .other(value))
            #expect(form.bodySyntax(.response) == .text)
            #expect(!form.editsBodyAsFields(.response))
        }
    }

    // MARK: Back to the original body

    /// The type the menu writes goes with the replaced body and comes back
    /// in its place, so a look at "keep" changes nothing.
    @Test func theMenusTypeLeavesWithTheBodyAndComesBack() throws {
        for (format, type) in Self.written {
            for side in MessageSide.allCases where BodyFormat.choices(side).contains(format) {
                let rule = side == .request ? rule(request: "x", requestType: type) : rule(response: "x", responseType: type)
                var form = RuleForm(rule: rule)
                form.setReplacesBody(false, side)
                let kept = try saved(form)
                #expect(side == .request ? kept.headers.map(\.name) == ["X-A", "X-B"] : kept.responseHeaders.map(\.name) == ["X-A", "X-B"])
                #expect(kept.replaceRequestBody == nil && kept.replaceResponseBody == nil)
                form.setReplacesBody(true, side)
                #expect(try saved(form) == rule)
            }
        }
    }

    @Test func aTypeOfThePersonsOwnStays() throws {
        for type in ["application/json; charset=utf-8", "application/x-yaml", "text/html"] {
            var form = RuleForm(rule: rule(response: "x", responseType: type))
            form.setReplacesBody(false, .response)
            #expect(try saved(form).responseHeaders.map(\.value) == ["1", type, "2"])
        }
    }

    /// A row for the type made while the body was kept is the one that counts.
    @Test func aNewerRowIsNotJoinedByTheOldOne() {
        var form = RuleForm(rule: rule(response: "x", responseType: "application/json"))
        form.setReplacesBody(false, .response)
        form.response.headers.append(RewriteRow(name: "Content-Type", action: .drop))
        form.setReplacesBody(true, .response)
        #expect(form.response.headers.map(\.name) == ["X-A", "X-B", "Content-Type"])
    }

    /// Choosing a format never touches the text.
    @Test func theTextSurvivesEveryFormat() {
        let text = " {\"a\":+1%20 &b=c\r\n"
        var form = RuleForm.rewriting()
        form.request.body = RewriteBody(replaces: true, text: text)
        for format in BodyFormat.allCases {
            form.chooseBodyFormat(format, .request)
            _ = form.request.body.fields
            #expect(form.request.body.text.sameBytes(as: text))
        }
    }

    // MARK: What is said about it

    /// Automatic by the first character, so half-typed JSON does not flicker between formats.
    @Test func automaticHoldsWhileJSONIsTyped() {
        var form = RuleForm.rewriting()
        form.response.body.replaces = true
        for typed in ["{", "\n [", "{\"a", "{\"a\": tru", "{\"a\": true}"] {
            form.response.body.text = typed
            #expect(form.bodySyntax(.response) == .json, "\(typed)")
        }
        for typed in ["", "hello", "<a>", "42", "\"a\""] {
            form.response.body.text = typed
            #expect(form.bodySyntax(.response) == .text, "\(typed)")
        }
    }

    /// What goes out is what the engine picks: broken JSON as text when automatic, as chosen when chosen.
    @Test func theReadingSaysHowTheBodyGoesOut() {
        let broken = "{\n  \"a\": 1\n  \"b\": 2\n}"
        let automatic = BodyReading(text: broken, declared: nil, syntax: .json)
        #expect(automatic.sentType == "text/plain; charset=utf-8" && automatic.problem == .line(3) && !automatic.canIndent)
        let chosen = BodyReading(text: broken, declared: "application/json", syntax: .json)
        #expect(chosen.sentType == "application/json" && chosen.problem == .line(3))
        // A type of the person's own is said as they wrote it.
        #expect(BodyReading(text: broken, declared: "application/vnd.api+json", syntax: .json).sentType == "application/vnd.api+json")
        for (language, words) in [(Language.korean, ["3번째 줄", "text/plain"]), (.english, ["line 3", "text/plain"])] {
            let said = Language.$bound.withValue(language) { Copy.jsonProblem(.line(3), sentType: automatic.sentType) }
            #expect(words.allSatisfy(said.contains), "\(said)")
        }
        #expect(BodyReading(text: "{\"a\":1}", declared: nil, syntax: .json).sentType == "application/json")
        // A bare value is sound JSON, and no body yet is not wrong yet; white space alone is a body, and not JSON.
        #expect(BodyReading(text: "42", declared: "application/json", syntax: .json).problem == nil)
        #expect(BodyReading(text: "", declared: "application/json", syntax: .json).problem == nil)
        #expect(BodyReading(text: " \n", declared: "application/json", syntax: .json).problem == .endsEarly)
        #expect(BodyReading(text: broken, declared: "text/html", syntax: .html).problem == nil)
    }

    /// Too long to read as it is typed, it is not laid out either: the button does nothing it does not show.
    @Test func aBodyPastTheReadingLimitIsNotLaidOut() {
        let long = "[" + String(repeating: " ", count: BodyReading.limit) + "1]"
        #expect(!BodyReading(text: long, declared: nil, syntax: .json).canIndent)
        #expect(BodyReading(text: "[ 1]", declared: nil, syntax: .json).canIndent)
    }

    /// Broken JSON is a warning: the rule saves with it.
    @Test func brokenJSONSaves() throws {
        var form = RuleForm.rewriting()
        form.pattern = "app.example.com/api"
        form.response.body = RewriteBody(replaces: true, text: "{\"a\":")
        form.chooseBodyFormat(.json, .response)
        #expect(try saved(form).replaceResponseBody == "{\"a\":")
    }
}

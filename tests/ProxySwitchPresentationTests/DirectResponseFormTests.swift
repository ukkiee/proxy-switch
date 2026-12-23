import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchPresentation

/// The response tab's direct answer and delay: what a save writes, where a
/// wrong value is said and when each note shows.
@Suite struct DirectResponseFormTests {
    static let targets: [RuleTarget] = [.local(port: 3000), .passthrough]

    static func opened(_ target: RuleTarget, _ change: (inout Rule) -> Void = { _ in }) -> Rule {
        var one = rule("r", "api.example.com", target)
        change(&one)
        return one
    }

    func checked(_ form: RuleForm) throws -> Rule {
        try RuleFormCheck.check(form, id: "r", source: .app, others: []).get()
    }

    func errors(_ form: RuleForm) -> FormErrors {
        if case .failure(let found) = RuleFormCheck.check(form, id: "r", source: .app, others: []) { return found }
        return FormErrors()
    }

    static let kinds: [@Sendable (inout Rule) -> Void] = [
        { $0.forcedStatus = 503 },
        { $0.forcedStatus = 200; $0.forcedBody = "  {\"a\": 1}\r\n" },
        { $0.forcedStatus = 418; $0.forcedBody = "teapot"; $0.cors = true; $0.delayMilliseconds = 60_000 },
        { $0.delayMilliseconds = 1 },
        { $0.replaceResponseBody = "replaced\n" },
        { $0.replaceResponseBody = "x"; $0.delayMilliseconds = 250 },
        { $0.forcedStatus = 500; $0.forcedBody = "{}"; $0.responseHeaders = [ResponseHeader(name: "Content-Type", value: "application/json")] },
    ]

    @Test(arguments: targets, kinds.indices)
    func openingAndSavingGivesTheSameRule(_ target: RuleTarget, _ kind: Int) throws {
        let rule = Self.opened(target, Self.kinds[kind])
        let saved = try checked(RuleForm(rule: rule))
        #expect(saved == rule)
        #expect(saved.forcedBody.map { Array($0.utf8) } == rule.forcedBody.map { Array($0.utf8) })
    }

    @Test(arguments: targets)
    func theTypedBodyGoesToTheFieldTheChoiceNames(_ target: RuleTarget) throws {
        var form = RuleForm(rule: Self.opened(target))
        #expect(!form.answersDirectly && form.statusText == "200")
        form.setReplacesBody(true, .response)
        form.response.body.text = "typed"
        var saved = try checked(form)
        #expect(saved.replaceResponseBody == "typed" && saved.forcedBody == nil && saved.forcedStatus == nil)

        form.answersDirectly = true
        saved = try checked(form)
        #expect(saved.forcedBody == "typed" && saved.forcedStatus == 200 && saved.replaceResponseBody == nil)

        // "없음": no body either way, and the text stays for later.
        form.setReplacesBody(false, .response)
        saved = try checked(form)
        #expect(saved.forcedBody == nil && saved.forcedStatus == 200 && saved.replaceResponseBody == nil)
        form.setReplacesBody(true, .response)
        #expect(try checked(form).forcedBody == "typed")

        form.answersDirectly = false
        #expect(try checked(form).replaceResponseBody == "typed")
    }

    @Test func statusBodyAndDelayStayAcrossAChangeOfTarget() throws {
        var form = RuleForm(rule: Self.opened(.local(port: 3000)) { $0.forcedStatus = 503; $0.forcedBody = "down"; $0.delayMilliseconds = 20 })
        for mode in [TargetMode.passthrough, .server, .passthrough] {
            form.targetMode = mode
            let saved = try checked(form)
            #expect(saved.forcedStatus == 503 && saved.forcedBody == "down" && saved.delayMilliseconds == 20)
            #expect(TargetMode(saved.target) == mode)
        }
        // Another server's rule asks for its target however it answers.
        form.targetMode = .server
        form.target = ""
        #expect(!errors(form).of(.target).isEmpty)
    }

    @Test func corsOnThePassthroughIsSavedOnlyWithADirectAnswer() throws {
        var form = RuleForm.rewriting()
        form.pattern = "api.example.com"
        #expect(!form.uses(.cors))
        form.cors = true
        #expect(!(try checked(form).cors))
        form.answersDirectly = true
        #expect(form.uses(.cors))
        #expect(try checked(form).cors)
        #expect(Self.switches.filter(form.uses) == [.cors])
        form.answersDirectly = false
        #expect(!(try checked(form).cors))
        form.answersDirectly = true
        #expect(try checked(form).cors)
    }

    /// Advanced's switches, top to bottom.
    static let switches: [RuleOption] = [.keepHost, .rewriteOrigin, .cors, .cacheOff]

    static let written: [RuleTarget] = [.local(port: 3000), .remote("https://staging.example.com")]

    /// "passthrough" in the target field is the real-server choice: the same
    /// rule is saved and Advanced offers the same.
    @Test(arguments: written, [(true, "passthrough"), (false, "passthrough"), (true, " passthrough ")])
    func passthroughTypedInTheFieldIsTheRealServerChoice(_ target: RuleTarget, _ given: (direct: Bool, text: String)) throws {
        let (direct, text) = given
        let rule = Self.opened(target) {
            $0.cors = true
            $0.cacheOff = true
            $0.keepHost = true
            $0.rewriteOrigin = true
            $0.keepResponseAddresses = true
            $0.delayMilliseconds = 2000
        }
        var chosen = RuleForm(rule: rule)
        chosen.answersDirectly = direct
        chosen.setReplacesBody(true, .response)
        chosen.response.body.text = "hello"
        var typed = chosen
        chosen.targetMode = .passthrough
        typed.target = text
        let saved = try checked(typed)
        #expect(saved == (try checked(chosen)))
        #expect(saved.target == .passthrough && saved.cors == direct && !saved.cacheOff)
        #expect(Self.switches.filter(typed.uses) == (direct ? [.cors] : []))
        #expect(typed.setWithPxsNote == nil)
        // Another target again, before a save: every choice is back.
        typed.target = "localhost:3000"
        #expect(Self.switches.allSatisfy(typed.uses) && typed.setWithPxsNote != nil)
        let back = try checked(typed)
        #expect(back.cors && back.cacheOff && back.keepHost && back.rewriteOrigin && back.keepResponseAddresses)
    }

    /// The same on a rule that was the real server's, through the server's answer and back.
    @Test(arguments: [false, true])
    func corsComesBackWithTheDirectAnswerHoweverTheTargetWasGiven(_ typed: Bool) throws {
        var form = RuleForm(rule: Self.opened(.passthrough) { $0.forcedStatus = 503; $0.forcedBody = "hello"; $0.cors = true; $0.delayMilliseconds = 2000 })
        if typed {
            form.targetMode = .server
            form.target = "passthrough"
        }
        #expect(try checked(form).cors)
        form.answersDirectly = false
        let saved = try checked(form)
        #expect(!saved.cors && saved.replaceResponseBody == "hello" && saved.forcedStatus == nil && saved.delayMilliseconds == 2000)
        form.answersDirectly = true
        #expect(try checked(form).cors)
    }

    /// A GraphQL body of a direct answer goes nowhere, so nothing is said of the requests it would go out in.
    @Test func aDirectAnswerSaysNothingOfWhereTheRequestBodyGoes() {
        var form = RuleForm.rewriting()
        form.setReplacesBody(true, .request)
        form.request.body.text = #"{"query":"query User { name }"}"#
        form.chooseBodyFormat(.graphQL, .request)
        #expect(form.graphQLBodyHint == Copy.graphQLBodyTakesEveryRequest)
        form.answersDirectly = true
        #expect(form.graphQLBodyHint == nil && form.unusedRequestNote != nil)
        #expect(form.request.body.replaces && form.request.body.text.contains("query User"))
        form.answersDirectly = false
        #expect(form.graphQLBodyHint != nil)
    }

    /// The words that name the two sources of an answer, where the choice is
    /// made and where the rule, its target and its requests are shown.
    @Test(arguments: [
        (Language.korean, ["응답 방식", "서버에서 받기", "여기서 만들기", "서버에 요청을 보내지 않아요. 이 규칙에서 상태 코드와 내용을 정해요",
                           "503 응답 생성", "503 규칙 응답", "규칙 응답", "규칙 응답·본문", "실서버 대신 Proxy Switch가 답해요"]),
        (.english, ["Source", "Server", "This rule", "No request goes to the server. You set the status and content",
                    "503 (rule)", "rule response 503", "Rule response", "Rule response + body", "Proxy Switch replies in place of the original server"]),
    ])
    func theWordsForWhereTheAnswerComesFrom(_ language: Language, _ words: [String]) throws {
        try Language.$bound.withValue(language) {
            let row = try #require(RuleRows.rows([Self.opened(.passthrough) { $0.forcedStatus = 503 }], answers: [:]).first)
            let shown = try [Copy.answerModeLabel, Copy.answerModeServer, Copy.answerModeDirect, Copy.answerModeDirectExplained,
                             #require(row.responseShown), #require(row.response), Copy.logForcedTarget, Copy.logForcedBodyTarget, Copy.directExplained]
            #expect(shown == words)
        }
    }

    /// Both lines about CORS name the origins it opens to: sites of rules in the PAC file, and loopback.
    @Test(arguments: [(Language.korean, "프록시를 거치는 규칙의 사이트와 localhost"), (.english, "localhost and sites whose rules go through the proxy")])
    func theCORSLinesNameWhoMayRead(_ language: Language, _ who: String) {
        Language.$bound.withValue(language) {
            #expect(Copy.corsHint.contains(who), "\(Copy.corsHint)")
            #expect(Copy.directNeedsCORS.contains(who), "\(Copy.directNeedsCORS)")
        }
    }

    @Test(arguments: ["", "abc", "20 0", "-200", "99999999999999999999", "302", "99"])
    func aWrongStatusIsSaidUnderItsField(_ typed: String) {
        var form = RuleForm(rule: Self.opened(.passthrough) { $0.forcedStatus = 503 })
        form.statusText = typed
        let found = errors(form)
        #expect(found.of(.status).count == 1)
        #expect(found.messages.keys.filter { found.of($0).count > 0 } == [.status])
        #expect(found.any(on: .response))
        // The server's answer asks for no status.
        form.answersDirectly = false
        #expect(errors(form).isEmpty)
    }

    @Test(arguments: ["abc", "1.5", "2s", "-1", "0", "60001", "99999999999999999999"])
    func aWrongDelayIsSaidUnderItsFieldAndNeverDropped(_ typed: String) {
        for direct in [false, true] {
            var form = RuleForm(rule: Self.opened(.local(port: 3000)))
            form.answersDirectly = direct
            form.delayText = typed
            let found = errors(form)
            #expect(found.of(.delay).count == 1)
            #expect(found.messages.keys.filter { found.of($0).count > 0 } == [.delay])
        }
    }

    @Test func aBlankDelayIsNoneAndAnEditedFieldDropsItsError() throws {
        var form = RuleForm(rule: Self.opened(.passthrough) { $0.delayMilliseconds = 5 })
        form.delayText = "  "
        #expect(try checked(form).delayMilliseconds == nil)
        var old = form
        old.delayText = "x"
        old.answersDirectly = true
        old.statusText = "x"
        var new = old
        new.delayText = "10"
        new.statusText = "201"
        let kept = RuleFormCheck.edited(errors(old), from: old, to: new, id: "r", source: .app, others: [])
        #expect(kept.isEmpty)
    }

    @Test func theNotesShowOnlyForADirectAnswerThatLeavesSomethingUnused() {
        var form = RuleForm.rewriting()
        form.request.headers = [RewriteRow(name: "X-A", value: "1")]
        form.request.body = RewriteBody(replaces: true, text: "{}")
        form.response.headers = [RewriteRow(name: "X-B", action: .drop)]
        // The server answers: nothing is unused, and the request body is warned of.
        #expect(form.unusedDropsNote == nil && form.unusedRequestNote == nil && form.directNeedsCORSNote == nil)
        #expect(form.passthroughRequestBodyWarning == Copy.passthroughSendsRequestBody)
        #expect(form.passthroughNote == Copy.passthroughExplained)

        form.answersDirectly = true
        #expect(form.unusedDropsNote == Copy.directDropsUnused)
        #expect(form.unusedRequestNote == Copy.directRequestUnused)
        #expect(form.directNeedsCORSNote == Copy.directNeedsCORS)
        #expect(form.passthroughRequestBodyWarning == nil)
        #expect(form.passthroughNote == Copy.directExplained)
        form.rewriteLayout = .separate
        #expect(form.passthroughNote == Copy.directExplainedWithRow)

        form.cors = true
        #expect(form.directNeedsCORSNote == nil)
        // Set lines go on the direct answer; a blank drop line is none.
        form.response.headers = [RewriteRow(name: "X-B", value: "1"), RewriteRow(name: "", action: .drop)]
        #expect(form.unusedDropsNote == nil)
        form.response.cookies = [RewriteRow(name: "old", action: .drop)]
        #expect(form.unusedDropsNote == Copy.directDropsUnused)
        form.request = MessageRewrite()
        #expect(form.unusedRequestNote == nil)
    }

    @Test func theCountsAndTheSummaryTakeTheDirectAnswerAndTheDelay() {
        var form = RuleForm.rewriting()
        #expect(form.count(.response).total == 0)
        form.answersDirectly = true
        form.delayText = "100"
        #expect(form.count(.response).total == 2 && form.count(.request).total == 0)
        Language.$bound.withValue(.korean) { #expect(form.rewriteSummary == "규칙 응답 · 지연") }
        Language.$bound.withValue(.english) { #expect(form.rewriteSummary == "Rule response · delay") }
    }

    @Test(arguments: [(nil, 503), (500, nil)] as [(Int?, Int?)])
    func aPassthroughRuleWithOnlyADelayOrAStatusOpensAsARewrite(_ delay: Int?, _ status: Int?) {
        let form = RuleForm(rule: Self.opened(.passthrough) { $0.delayMilliseconds = delay; $0.forcedStatus = status })
        #expect(form.rewriteLayout == .inline)
        #expect(form.rewriteTab == .response)
        #expect(form.delayText == (delay.map(String.init) ?? ""))
        #expect(form.answersDirectly == (status != nil))
    }

    @Test func coreProblemsAboutTheAnswerGoToTheirFields() {
        #expect(RuleFormCheck.describe(.forcedStatusNotAllowed).0 == .status)
        #expect(RuleFormCheck.describe(.delayOutOfRange).0 == .delay)
        #expect(RuleFormCheck.describe(.forcedBody(.statusHasNoBody)).0 == .responseBody)
        #expect(RuleFormCheck.describe(.forcedStatusNeedsHeader("Allow")).0 == .responseHeaders)
        for field in [FormField.status, .delay] { #expect(field.side == .response) }
    }
}

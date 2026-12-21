import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

extension PanelGuardTests {
    // MARK: The real-server warning, by the target a save reads

    /// The warning follows the target the save writes: "passthrough" typed
    /// in the field, spaces and all, is the real server as much as the
    /// choice is. Another server, a rule without a body and a body an export
    /// left without its text send nothing to warn about.
    @Test func theRealServerWarningFollowsTheTargetTheSaveReads() throws {
        var typed = RuleForm(rule: sendingBody(.local(port: 3000)))
        #expect(typed.targetMode == .server)
        for text in ["passthrough", " passthrough "] {
            typed.target = text
            #expect(typed.passthroughRequestBodyWarning != nil, "\(text)")
            #expect(try RuleFormCheck.check(typed, id: "b", source: .app, others: []).get().target == .passthrough)
        }
        typed.target = "3000"
        #expect(typed.passthroughRequestBodyWarning == nil)
        typed.targetMode = .passthrough
        #expect(typed.passthroughRequestBodyWarning != nil)
        typed.targetMode = .server
        #expect(typed.passthroughRequestBodyWarning == nil)

        var copied = RuleForm(duplicating: sendingBody(.local(port: 3000)))
        copied.target = "passthrough"
        #expect(copied.passthroughRequestBodyWarning != nil)

        var leftOut = sendingBody(.passthrough)
        leftOut.replaceRequestBody = RequestBodySetting(text: nil)
        #expect(RuleForm(rule: leftOut).passthroughRequestBodyWarning == nil)
        leftOut.target = .local(port: 3000)
        var leftOutTyped = RuleForm(rule: leftOut)
        leftOutTyped.target = "passthrough"
        #expect(leftOutTyped.passthroughRequestBodyWarning == nil)

        var none = RuleForm(rule: onAPI("n", [.POST]))
        none.target = "passthrough"
        #expect(none.passthroughRequestBodyWarning == nil)
    }

    // MARK: Changing methods judges the clash as the save does

    /// Adding, the form judges under a placeholder id. A rule that holds that
    /// id is still another rule: the re-judgment after a change of methods
    /// says what the save's own check says.
    @Test func aPlaceholderIDAnotherRuleHoldsDoesNotHideItsClash() throws {
        let original = onAPI("r", [.GET])
        let others = [original, onAPI("form", [.POST])]
        var copy = RuleForm(duplicating: original)
        let errors = try #require(refused(copy, id: "c", others: others))
        copy.methods = [.POST]
        let rejudged = RuleFormCheck.methodsChanged(errors, form: copy, id: "form", source: .app, others: others)
        let saved = try #require(refused(copy, id: "c", others: others))
        #expect(!saved.of(.match).isEmpty)
        #expect(rejudged.of(.match) == saved.of(.match))
    }

    // MARK: Where missing request values are filled

    func missing(_ kinds: [MissingRequestValue]) -> Rule {
        var rule = onAPI("m", [.POST])
        if kinds.contains(.headerValue) { rule.headers = [HeaderSetting(name: "Authorization", value: nil)] }
        if kinds.contains(.cookieValue) { rule.cookies = [CookieSetting(name: "session", value: nil)] }
        if kinds.contains(.requestBody) { rule.replaceRequestBody = RequestBodySetting(text: nil) }
        return rule
    }

    /// Each kind that is missing is named where it is filled, and a kind
    /// that is not missing is not named at all.
    @Test(arguments: [[MissingRequestValue.headerValue, .cookieValue], [.headerValue, .requestBody], [.headerValue, .cookieValue, .requestBody]])
    func theFillLineNamesOnlyTheMissingKinds(_ kinds: [MissingRequestValue]) {
        let rule = missing(kinds)
        #expect(rule.missingRequestValues == kinds)
        let korean = Language.$bound.withValue(.korean) { Copy.importNeedsValues(rule.missingRequestValues) }
        let english = Language.$bound.withValue(.english) { Copy.importNeedsValues(rule.missingRequestValues) }
        #expect(korean.contains("헤더 값은 규칙을 열어"))
        #expect(english.contains("header values in the rule"))
        #expect(korean.contains("쿠키") == kinds.contains(.cookieValue))
        #expect(korean.contains("본문") == kinds.contains(.requestBody))
        #expect(english.contains("cookie") == kinds.contains(.cookieValue))
        #expect(english.contains("body") == kinds.contains(.requestBody))
        if kinds.count == 3 {
            #expect(korean.contains("요청 쿠키 값과 요청 본문은 pxs rules set"))
            #expect(english.contains("request cookie values and the request body with pxs rules set"))
        }
    }

    /// A group whose rules miss different kinds is told about each kind once,
    /// and only those.
    @Test func aGroupFailureAcrossRulesNamesWhatTheyMissTogether() {
        var header = missing([.headerValue])
        header.id = "h"
        var body = missing([.requestBody])
        body.id = "b"
        let error = ControlError(.invalidRule, "x", detail: .array([.string("h"), .string("b")]))
        let korean = Language.$bound.withValue(.korean) { Copy.groupFailure(error, rules: [header, body]) }
        let english = Language.$bound.withValue(.english) { Copy.groupFailure(error, rules: [header, body]) }
        #expect(korean.contains("헤더 값은 규칙을 열어") && korean.contains("요청 본문은 pxs") && !korean.contains("쿠키"))
        #expect(english.contains("header values in the rule") && english.contains("the request body with pxs") && !english.contains("cookie"))
    }

    /// The import preview tells a cookie whose value the file left out from
    /// one whose value is there and hidden.
    @Test func theImportPreviewTellsALeftOutCookieValueFromAHiddenOne() throws {
        func cookieLine(_ value: String?) throws -> [String] {
            var rule = onAPI("k", [.POST])
            rule.cookies = [CookieSetting(name: "sid", value: value)]
            let data = ConfigFile(rules: [rule]).encoded()
            return try Language.$bound.withValue(.english) { try ImportPreview.make(data: data, current: []).get() }.additions.first?.options ?? []
        }
        let leftOut = try cookieLine(nil).first { $0.contains("sid") }
        let hidden = try cookieLine("v").first { $0.contains("sid") }
        #expect(leftOut?.contains("left out") == true && leftOut?.contains("hidden") == false)
        #expect(hidden?.contains("hidden") == true && hidden?.contains("left out") == false)
    }
}

extension AddressTestSentTests {
    /// A forced answer has no target head: the names the rule takes out of
    /// one do nothing and are not shown. Sent on, the same rule shows them.
    @Test func aForcedAnswerShowsNoTargetHeadRemovals() throws {
        func dropping(_ id: String, _ host: String, forced: Bool) -> Rule {
            var rule = Rule(id: id, name: nil, enabled: true, match: .pattern(host, stripPath: false), target: .local(port: 3000))
            rule.dropResponseHeaders = ["Content-Type", "Cache-Control"]
            rule.dropResponseCookies = ["old"]
            rule.responseCookies = ["beta=1; Path=/"]
            if forced { rule.forcedStatus = 503 }
            return rule
        }
        let status = ControllerStatus(power: .off, rules: [dropping("f", "forced.example.com", forced: true), dropping("n", "plain.example.com", forced: false)])
        func adds(_ address: String) -> String? {
            Language.$bound.withValue(.english) {
                guard case .lines(let lines) = AddressTestShown.run(address, method: .GET, status: status) else { return nil }
                return lines.adds
            }
        }
        #expect(adds("https://forced.example.com/x") == "1 response cookie")
        let sent = try #require(adds("https://plain.example.com/x"))
        #expect(sent.contains("2 response headers removed"))
        #expect(sent.contains("1 response cookie removed"))
    }
}

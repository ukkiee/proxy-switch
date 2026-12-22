import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

/// The panel's request and response editor against the rules pxs makes:
/// what opens is what saves, a duplicate carries everything, and nothing
/// typed is dropped without a word.
@Suite struct RewriteEditorTests {
    static let api = RuleMatch.pattern("app.example.com/api", stripPath: false)

    /// Every rewrite list filled, with more than one entry where a list takes
    /// several, odd spacing a Set-Cookie line may carry, and bodies that begin
    /// and end in spaces and line breaks. Each passes Core's save checks, as
    /// a rule pxs saved has.
    static func rewriting(_ target: RuleTarget) -> Rule {
        Rule(id: "w", note: "rewrites", match: api, target: target,
             headers: [HeaderSetting(name: "X-Debug", value: " 1 "), HeaderSetting(name: "X-Tenant", value: "")],
             responseHeaders: [ResponseHeader(name: "X-Frame-Options", value: "DENY"), ResponseHeader(name: "X-Served-By", value: "dev")],
             methods: [.POST, .QUERY],
             dropHeaders: ["X-Request-Id", "Referer"], dropResponseHeaders: ["Content-Security-Policy", "Server"],
             cookies: [CookieSetting(name: "beta", value: "1"), CookieSetting(name: "region", value: "\"kr\"")], dropCookies: ["tracking", "ab"],
             responseCookies: ["plan = pro ;Path=/; Max-Age=3600", "flag=on", "z=1;  Secure;HttpOnly"], dropResponseCookies: ["old", "older"],
             replaceRequestBody: RequestBodySetting(text: "\n  {\"q\": 1}\t\n"), replaceResponseBody: "  {\"plan\":\"pro\"}\n\n")
    }

    func saved(_ form: RuleForm, id: String = "w") throws -> Rule {
        try RuleFormCheck.check(form, id: id, source: .cli, others: []).get()
    }

    func refused(_ form: RuleForm) -> FormErrors? {
        guard case .failure(let errors) = RuleFormCheck.check(form, id: "w", source: .cli, others: []) else { return nil }
        return errors
    }

    // MARK: A. Opened and saved untouched, a rule comes back the same

    @Test(arguments: [RuleTarget.local(port: 3000), .remote("https://staging.example.com"), .passthrough])
    func anOpenedRuleSavesBackUnchanged(_ target: RuleTarget) throws {
        var rule = Self.rewriting(target)
        rule.source = .cli
        #expect(RuleBook.saveProblems(in: ConfigFile(rules: [rule])).isEmpty)
        #expect(try saved(RuleForm(rule: rule)) == rule)
        // Each list alone too, so one list cannot lean on another's order.
        let alone: [(inout Rule) -> Void] = [
            { $0.headers = []; $0.dropHeaders = [] }, { $0.cookies = []; $0.dropCookies = [] },
            { $0.responseHeaders = []; $0.dropResponseHeaders = [] }, { $0.responseCookies = []; $0.dropResponseCookies = [] },
            { $0.replaceRequestBody = nil }, { $0.replaceResponseBody = nil },
        ]
        for strip in alone {
            var one = rule
            strip(&one)
            #expect(try saved(RuleForm(rule: one)) == one)
        }
    }

    /// The Set-Cookie lines come back byte for byte, spaces around "=" and ";" included.
    @Test func responseCookieLinesComeBackByteForByte() throws {
        let rule = Self.rewriting(.passthrough)
        let lines = try saved(RuleForm(rule: rule)).responseCookies
        #expect(lines.map { Array($0.utf8) } == rule.responseCookies.map { Array($0.utf8) })
    }

    /// An export left the request values out: untouched, they stay left out
    /// (never an empty value that would let the rule be turned on), and the
    /// editor says they are missing.
    @Test func leftOutRequestValuesStayLeftOutAndAreSaid() throws {
        var rule = Self.rewriting(.local(port: 3000)).withoutRequestValues()
        rule.enabled = false
        rule.source = .cli
        let form = RuleForm(rule: rule)
        #expect(form.request.lacksValues && form.request.lacksBody)
        let back = try saved(form)
        #expect(back == rule)
        #expect(back.headers.allSatisfy { $0.value == nil } && back.cookies.allSatisfy { $0.value == nil })
        #expect(back.replaceRequestBody == RequestBodySetting(text: nil))

        // Typed in, a value is saved as typed and the rest stay left out.
        var typed = form
        typed.request.cookies[0].value = "2"
        typed.request.body.text = "{}"
        let filled = try saved(typed)
        #expect(filled.cookies.map(\.value) == ["2", nil])
        #expect(filled.replaceRequestBody == RequestBodySetting(text: "{}"))
        #expect(!typed.request.lacksBody)
    }

    // MARK: B. A duplicate and a target switch keep every value

    @Test func aDuplicateCarriesEveryRewrite() throws {
        let rule = Self.rewriting(.local(port: 3000))
        var copy = RuleForm(duplicating: rule)
        #expect(copy.request.headers.map(\.name) == RuleForm(rule: rule).request.headers.map(\.name))
        // A duplicate is saved only on a pattern of its own.
        copy.pattern = "app.example.com/other"
        var expected = rule
        expected.id = "copy"
        expected.source = .app
        expected.name = nil
        expected.match = .pattern("app.example.com/other", stripPath: false)
        #expect(try RuleFormCheck.check(copy, id: "copy", source: .app, others: []).get() == expected)
        #expect(copy.rewriteLayout == RuleForm(rule: rule).rewriteLayout)
    }

    @Test func switchingTargetsAndActionsKeepsWhatWasTyped() throws {
        var rule = Self.rewriting(.local(port: 3000))
        rule.source = .cli
        var form = RuleForm(rule: rule)
        form.targetMode = .passthrough
        form.targetMode = .server
        #expect(try saved(form) == rule)

        // A value stays while "remove" is chosen and comes back with "set";
        // a body's text stays while "keep" is chosen.
        form.response.cookies[0].action = .drop
        form.request.body.replaces = false
        #expect(try saved(form).replaceRequestBody == nil)
        form.response.cookies[0].action = .set
        form.request.body.replaces = true
        #expect(try saved(form) == rule)
    }

    // MARK: C. Blank rows are left out; half-filled ones are said

    @Test func blankRowsAreLeftOutAndNamelessOnesRefused() throws {
        var form = RuleForm.rewriting()
        form.pattern = "app.example.com/api"
        form.request.headers = [RewriteRow(), RewriteRow(name: "  ", action: .drop), RewriteRow(name: "X-A", value: "1")]
        form.response.cookies = [RewriteRow(name: " ")]
        let rule = try saved(form)
        #expect(rule.headers == [HeaderSetting(name: "X-A", value: "1")] && rule.dropHeaders.isEmpty)
        #expect(rule.responseCookies.isEmpty)

        for side in MessageSide.allCases {
            for section in [RewriteSection.headers, .cookies] {
                var half = form
                let row = RewriteRow(name: "", value: "on")
                switch (section, side) {
                case (.headers, .request): half.request.headers.append(row)
                case (.cookies, .request): half.request.cookies.append(row)
                case (.headers, .response): half.response.headers.append(row)
                case (.cookies, .response): half.response.cookies.append(row)
                case (.body, _): break
                }
                let errors = try #require(refused(half), "\(section) \(side)")
                #expect(errors.of(.rewrite(section, side)) == [Copy.rewriteNameMissing])
                #expect(errors.any(on: side) && !errors.onForm)
            }
        }
    }

    /// Core's own checks judge the rows, and their words land under the
    /// section on the side that holds the row.
    @Test func coresRefusalsLandUnderTheirSection() throws {
        var form = RuleForm.rewriting()
        form.pattern = "app.example.com/api"
        form.request.headers = [RewriteRow(name: "Host", action: .drop)]
        form.request.cookies = [RewriteRow(name: "a b", value: "1")]
        form.response.headers = [RewriteRow(name: "Set-Cookie", value: "a=1")]
        form.response.cookies = [RewriteRow(name: "plan", value: "pro\u{01}"), RewriteRow(name: "x", value: "1"), RewriteRow(name: "x", value: "2")]
        form.response.body = RewriteBody(replaces: true)
        let errors = try #require(refused(form))
        #expect(errors.of(.headers) == [Copy.ruleProblem(.droppedHeader("Host", .forbidden))])
        #expect(errors.of(.cookies) == [Copy.ruleProblem(.cookie("a b", .nameInvalid))])
        #expect(errors.of(.responseHeaders) == [Copy.ruleProblem(.responseHeader("Set-Cookie", .forbidden))])
        // Rows of one name are both saved, so Core says it appears twice.
        #expect(errors.of(.responseCookies) == [Copy.ruleProblem(.responseCookie("plan", .valueInvalid)),
                                                Copy.ruleProblem(.responseCookie("x", .duplicate))])
        #expect(errors.of(.responseBody) == [Copy.ruleProblem(.responseBody(.empty))])
        #expect(!errors.onForm)
    }

    /// The real-server warning reads the body as typed, not as the rule opened.
    @Test func theRequestBodyWarningFollowsTheTypedBody() {
        var form = RuleForm.rewriting()
        #expect(form.passthroughRequestBodyWarning == nil)
        form.request.body.replaces = true
        #expect(form.passthroughRequestBodyWarning == nil)
        form.request.body.text = "{}"
        #expect(form.passthroughRequestBodyWarning != nil)
        form.request.body.replaces = false
        #expect(form.passthroughRequestBodyWarning == nil)
    }

    /// The editor sits under the target for a real-server rule that rewrites,
    /// and behind a row for every other rule.
    @Test func theLayoutIsSetWhenTheFormOpens() {
        let plain = Rule(id: "p", match: Self.api, target: .passthrough)
        #expect(RuleForm(rule: Self.rewriting(.passthrough)).rewriteLayout == .inline)
        #expect(RuleForm(rule: Self.rewriting(.local(port: 3000))).rewriteLayout == .separate)
        #expect(RuleForm(rule: plain).rewriteLayout == .separate)
        #expect(RuleForm.rewriting().rewriteLayout == .inline && RuleForm.rewriting().targetMode == .passthrough)
        #expect(RuleForm().rewriteLayout == .separate)
    }
}

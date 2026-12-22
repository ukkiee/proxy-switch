import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing
@testable import ProxySwitchEngine

/// How the panel shows the request and response rewrites only pxs sets:
/// names and sizes, never a request cookie's value or a body's text.
@Suite struct RewriteWordsTests {
    func rewriting(_ id: String, target: RuleTarget) -> Rule {
        Rule(id: id, match: .pattern("app.example.com/api", stripPath: false), target: target, methods: [.POST, .QUERY],
             dropHeaders: ["X-Request-Id"], dropResponseHeaders: ["Content-Security-Policy"],
             cookies: [CookieSetting(name: "beta", value: "secret-value")], dropCookies: ["tracking"],
             responseCookies: ["plan=pro; Path=/"], dropResponseCookies: ["ab"],
             replaceRequestBody: RequestBodySetting(text: "{\"q\":1}"), replaceResponseBody: "{\"plan\":\"pro\"}")
    }

    /// The editor holds every rewrite, so the Advanced line names none of
    /// them on either target kind; the form's row sums them up, request side
    /// first. The cookie warning comes with response cookies alone.
    @Test(arguments: [RuleTarget.local(port: 3000), .passthrough])
    func theEditorRowSumsUpTheRewritesOnEitherTarget(_ target: RuleTarget) {
        let form = RuleForm(rule: rewriting("w", target: target))
        #expect(form.setWithPxsNote == nil)
        #expect(Language.$bound.withValue(.english) { form.rewriteSummary } == "1 request header · 2 request cookies · request body · "
            + "1 response header · 2 response cookies · response body")
        #expect(Language.$bound.withValue(.english) { form.responseCookieWarning } == Language.$bound.withValue(.english) { Copy.responseCookiesStay })
        #expect(!form.showsAdvanced)

        var quiet = rewriting("q", target: target)
        quiet.responseCookies = []
        #expect(RuleForm(rule: quiet).responseCookieWarning == nil)
    }

    /// Over the limit the size says by how many bytes, which a size rounded
    /// to a tenth of a KB hides; at the limit and under it, it does not.
    @Test func aBodyOverTheLimitSaysByHowMuch() {
        let limit = RuleBook.forcedBodyLimit
        for (language, at, one, many) in [(Language.korean, "64KB / 64KB", "64KB / 64KB, 1바이트 넘음", "70KB / 64KB, 6,144바이트 넘음"),
                                          (.english, "64KB / 64KB", "64KB / 64KB, 1 byte over", "70KB / 64KB, 6,144 bytes over")] {
            Language.$bound.withValue(language) {
                #expect(Copy.bodySizeOfLimit(limit - 1) == at)
                #expect(Copy.bodySizeOfLimit(limit) == at)
                #expect(Copy.bodySizeOfLimit(limit + 1) == one)
                #expect(Copy.bodySizeOfLimit(70 * 1024) == many)
            }
        }
    }

    @Test func theRowSaysWhenNothingIsChanged() {
        let rule = Rule(id: "b", match: .pattern("app.example.com", stripPath: false), target: .passthrough)
        #expect(Language.$bound.withValue(.korean) { RuleForm(rule: rule).rewriteSummary } == "바꾸는 것 없음")
        var body = rule
        body.replaceResponseBody = "{}"
        #expect(Language.$bound.withValue(.korean) { RuleForm(rule: body).rewriteSummary } == "응답 본문")
    }

    /// Saving the form, on either target kind and after switching between
    /// them, keeps the rewrites as they were.
    @Test func savingTheFormKeepsTheRewrites() throws {
        let rule = rewriting("w", target: .local(port: 3000))
        var form = RuleForm(rule: rule)
        form.note = "edited"
        form.targetMode = .passthrough
        let saved = try RuleFormCheck.check(form, id: "w", source: .app, others: []).get()
        #expect(saved.target == .passthrough)
        var expected = rule
        expected.target = .passthrough
        expected.note = "edited"
        #expect(saved == expected)
    }

    /// Names and sizes only: a request cookie's value stays out of every option.
    @Test func theImportPreviewNamesTheRewritesAndHidesRequestCookieValues() throws {
        let data = RuleExport.export([rewriting("w", target: .passthrough)], headerValues: .include)
        let preview = try ImportPreview.make(data: data, current: []).get()
        let options = Language.$bound.withValue(.english) { try? ImportPreview.make(data: data, current: []).get().additions.first?.options } ?? []
        #expect(options.contains("Sets request cookies: beta (values hidden)"))
        #expect(options.contains("Replaces the request body (7 bytes)"))
        #expect(options.contains("Sets response cookies: plan (they stay after the rule is off)"))
        #expect(options.contains("Replaces the response body (14 bytes)"))
        #expect(!preview.additions[0].options.joined().contains("secret-value"))

        let omitted = RuleExport.export([rewriting("w", target: .passthrough)], headerValues: .omit)
        let line = try #require(Language.$bound.withValue(.english) { try? ImportPreview.make(data: omitted, current: []).get().additions.first })
        #expect(line.options.contains("Replaces the request body (text left out)"))
        // The rule has request cookies and a body but no request header: the
        // note names those two and where to fill them in.
        let note = try #require(line.note)
        #expect(note.contains("cookie values") && note.contains("request body") && note.contains("Modify request and response"))
        #expect(!note.contains("header"))
    }

    /// The address test adds what the rule changes for this method: QUERY
    /// sends the set body, GET keeps the browser's.
    @Test func theAddressTestAddsTheRewritesForTheMethod() throws {
        let status = ControllerStatus(power: .off, rules: [rewriting("w", target: .passthrough)])
        func adds(_ method: RuleMethod) -> String? {
            Language.$bound.withValue(.english) {
                guard case .lines(let lines) = AddressTestShown.run("https://app.example.com/api", method: method, status: status) else { return nil }
                return lines.adds
            }
        }
        let headline = Language.$bound.withValue(.english) { () -> String? in
            guard case .lines(let lines) = AddressTestShown.run("https://app.example.com/api", method: .QUERY, status: status) else { return nil }
            return lines.headline
        }
        #expect(headline?.hasSuffix("takes it and sends it to the real server, changing what’s below on the way") == true)
        #expect(adds(.QUERY) == "1 request header removed · 1 request cookie · 1 request cookie removed · request body replaced (7 bytes) · "
            + "1 response header removed · 1 response cookie · 1 response cookie removed · response body replaced (14 bytes)")
        var get = rewriting("g", target: .passthrough)
        get.methods = [.GET, .POST]
        let getStatus = ControllerStatus(power: .off, rules: [get])
        let getAdds = Language.$bound.withValue(.english) { () -> String? in
            guard case .lines(let lines) = AddressTestShown.run("https://app.example.com/api", method: .GET, status: getStatus) else { return nil }
            return lines.adds
        }
        #expect(getAdds?.contains("request body") == false)
    }

    /// The engine's own record, encoded as `/requests` serves it: the log
    /// row says what was done to the bodies, and nothing when the rule did nothing.
    @Test func theLogRowReadsTheEnginesBodyFields() throws {
        func bodies(_ change: (inout RequestRecord) -> Void) throws -> String? {
            var record = RequestRecord(time: Date(timeIntervalSince1970: 0), method: "POST", url: "https://app.example.com/api", kind: .passthrough,
                                       rule: nil, target: "https://app.example.com", status: 204, durationMilliseconds: 1, failure: nil)
            change(&record)
            let rows = RequestLog.rows(.array([JSONValue(encoding: record)]), rules: [], timeZone: TimeZone(identifier: "UTC")!)
            return try #require(rows.first).bodies
        }
        #expect(try bodies { _ in } == nil)
        #expect(try Language.$bound.withValue(.english) {
            try bodies {
                $0.requestBodyReplaced = true
                $0.note(responseBody: .notReplaced(status: 204))
            }
        } == "Request body replaced · Response body kept: a 204 carries none")
        #expect(try Language.$bound.withValue(.english) { try bodies { $0.note(responseBody: .replaced("ok")) } } == "Response body replaced")
    }
}

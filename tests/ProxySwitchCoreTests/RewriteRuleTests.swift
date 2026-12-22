import Foundation
import Testing
@testable import ProxySwitchCore

/// The request and response rewrites as checked, stored, compared, summed and
/// routed. Grammar follows RFC 6265 4.1.1 (request cookies) and RFC 6265bis
/// 5.6 (Set-Cookie lines); the rest follows the design's 「요청·응답 변조」.
@Suite struct RewriteRuleTests {
    let fine = patternRule("a", "app.example.com", .local(port: 3000))

    func with(_ change: (inout Rule) -> Void) -> Rule {
        var rule = fine
        change(&rule)
        return rule
    }

    func passthrough(_ change: (inout Rule) -> Void) -> Rule {
        var rule = patternRule("p", "app.example.com", .passthrough)
        change(&rule)
        return rule
    }

    @Test func droppedRequestHeadersAreRefusedWhereASetOneWouldBe() {
        #expect(reasons([with { $0.dropHeaders = ["X-Old", "Cookie", "If-None-Match", "Origin"] }]) == [])
        #expect(reasons([with { $0.dropHeaders = ["X Bad"] }]) == [.droppedHeader("X Bad", .nameInvalid)])
        for name in ["Host", "content-length", "Transfer-Encoding", "Connection", "X-Forwarded-For"] {
            #expect(reasons([with { $0.dropHeaders = [name] }]) == [.droppedHeader(name, .forbidden)])
        }
        #expect(reasons([with { $0.dropHeaders = ["X-A", "x-a"] }]) == [.droppedHeader("x-a", .duplicate)])
        #expect(reasons([with { $0.headers = [HeaderSetting(name: "X-A", value: "1")]; $0.dropHeaders = ["x-a"] }])
            == [.droppedHeader("x-a", .setAndDropped)])
    }

    @Test func droppedResponseHeadersAreRefusedWhereASetOneWouldBe() {
        #expect(reasons([with { $0.dropResponseHeaders = ["Server", "ETag", "Content-Type", "Cache-Control"] }]) == [])
        for name in ["Set-Cookie", "Location", "Content-Encoding", "Content-Length", "Proxy-Authenticate", "Access-Control-Allow-Origin"] {
            #expect(reasons([with { $0.dropResponseHeaders = [name] }]) == [.droppedResponseHeader(name, .forbidden)])
        }
        #expect(reasons([with { $0.dropResponseHeaders = ["Server", "SERVER"] }]) == [.droppedResponseHeader("SERVER", .duplicate)])
        #expect(reasons([with { $0.responseHeaders = [ResponseHeader(name: "X-A", value: "1")]; $0.dropResponseHeaders = ["x-a"] }])
            == [.droppedResponseHeader("x-a", .setAndDropped)])
    }

    /// Cache off writes these itself, as it does when a rule sets them.
    @Test(arguments: ["Cache-Control", "ETag", "last-modified", "Expires"])
    func cacheOffRefusesTakingOutAHeaderItWrites(name: String) {
        #expect(reasons([with { $0.cacheOff = true; $0.dropResponseHeaders = [name] }]) == [.droppedResponseHeader(name, .overridesCacheOff)])
    }

    func filled(_ list: RewriteList, _ count: Int) -> Rule {
        with { rule in
            let names = (1...count).map { "x\($0)" }
            switch list {
            case .dropHeaders: rule.dropHeaders = names
            case .dropResponseHeaders: rule.dropResponseHeaders = names
            case .cookies: rule.cookies = names.map { CookieSetting(name: $0, value: "1") }
            case .dropCookies: rule.dropCookies = names
            case .responseCookies: rule.responseCookies = names.map { $0 + "=1" }
            case .dropResponseCookies: rule.dropResponseCookies = names
            }
        }
    }

    @Test(arguments: RewriteList.allCases)
    func everyListStopsAtTheResponseHeaderLimit(list: RewriteList) {
        #expect(reasons([filled(list, RuleBook.responseHeaderLimit)]) == [])
        #expect(reasons([filled(list, RuleBook.responseHeaderLimit + 1)]) == [.tooMany(list)])
    }

    @Test func requestCookiesNeedATokenNameAndACookieValue() {
        let cookie = { (name: String, value: String?) in self.with { $0.cookies = [CookieSetting(name: name, value: value)] } }
        #expect(reasons([cookie("flag", "on"), cookie("q", #""quoted""#), cookie("blank", "")].enumerated().map { index, rule in
            var rule = rule
            rule.id = "r\(index)"
            return rule
        }).isEmpty)
        #expect(reasons([cookie("my flag", "on")]) == [.cookie("my flag", .nameInvalid)])
        // RFC 6265 4.1.1: no space, comma, semicolon, backslash or stray quote.
        for value in ["a b", "a,b", "a;b", #"a\b"#, #""open"#, "a\u{7F}", "가"] {
            #expect(reasons([cookie("flag", value)]) == [.cookie("flag", .valueInvalid)])
        }
        #expect(reasons([cookie("flag", String(repeating: "a", count: RuleBook.responseHeaderValueLimit))]) == [])
        #expect(reasons([cookie("flag", String(repeating: "a", count: RuleBook.responseHeaderValueLimit + 1))]) == [.cookie("flag", .valueTooLong)])
        #expect(reasons([with { $0.cookies = [CookieSetting(name: "flag", value: "1"), CookieSetting(name: "flag", value: "2")] }])
            == [.cookie("flag", .duplicate)])
        // Cookie names compare exactly: "Flag" is another cookie.
        #expect(reasons([with { $0.cookies = [CookieSetting(name: "flag", value: "1"), CookieSetting(name: "Flag", value: "2")] }]) == [])
        #expect(reasons([with { $0.cookies = [CookieSetting(name: "flag", value: "1")]; $0.dropCookies = ["flag"] }])
            == [.cookie("flag", .setAndDropped)])
        #expect(reasons([with { $0.dropCookies = ["bad name", "a", "a"] }]) == [.cookie("bad name", .nameInvalid), .cookie("a", .duplicate)])
    }

    /// Both would change one Cookie header.
    @Test func cookieEditsAreRefusedBesideACookieHeaderSetOrTakenOut() {
        let setsHeader = { (rule: inout Rule) in rule.headers = [HeaderSetting(name: "Cookie", value: "a=1")] }
        let dropsHeader = { (rule: inout Rule) in rule.dropHeaders = ["cookie"] }
        let setsCookie = { (rule: inout Rule) in rule.cookies = [CookieSetting(name: "flag", value: "on")] }
        let dropsCookie = { (rule: inout Rule) in rule.dropCookies = ["flag"] }
        for header in [setsHeader, dropsHeader] {
            for cookie in [setsCookie, dropsCookie] {
                #expect(reasons([with { header(&$0); cookie(&$0) }]) == [.cookieHeaderWithCookies])
            }
            #expect(reasons([with { header(&$0) }]) == [])
        }
    }

    @Test func responseCookiesMustReadAsSetCookieLines() {
        let lines = { (lines: [String]) in self.with { $0.responseCookies = lines } }
        #expect(reasons([lines(["flag=on; Path=/; Max-Age=3600", "exp=1; Expires=Wed, 21 Oct 2026 07:28:00 GMT", "tab=1;\tSecure"])]) == [])
        #expect(reasons([lines(["=on"])]) == [.responseCookie("", .nameInvalid)])
        #expect(reasons([lines(["on"])]) == [.responseCookie("", .nameInvalid)])
        #expect(reasons([lines(["bad name=1"])]) == [.responseCookie("bad name", .nameInvalid)])
        // 5.6 step 1: a control character other than HTAB has the line ignored.
        for line in ["a=1\r\nSet-Cookie: b=2", "a=1; Path=/\u{0}", "a=1\u{7F}"] {
            #expect(reasons([lines([line])]) == [.responseCookie("a", .valueInvalid)])
        }
        let limit = RuleBook.responseHeaderValueLimit
        #expect(reasons([lines(["a=" + String(repeating: "v", count: limit - 2)])]) == [])
        #expect(reasons([lines(["a=" + String(repeating: "v", count: limit - 1)])]) == [.responseCookie("a", .valueTooLong)])
        #expect(reasons([lines(["a=1", "a=2; Path=/x"])]) == [.responseCookie("a", .duplicate)])
        #expect(reasons([with { $0.responseCookies = ["a=1"]; $0.dropResponseCookies = ["a"] }]) == [.responseCookie("a", .setAndDropped)])
        #expect(reasons([with { $0.dropResponseCookies = ["a;b", "c", "c"] }]) == [.responseCookie("a;b", .nameInvalid), .responseCookie("c", .duplicate)])
    }

    @Test func aReplacedBodyIsNeitherEmptyNorOverTheLimit() {
        let limit = RuleBook.forcedBodyLimit
        let request = { (text: String) in self.with { $0.replaceRequestBody = RequestBodySetting(text: text) } }
        let response = { (text: String) in self.with { $0.replaceResponseBody = text } }
        #expect(reasons([request("")]) == [.requestBody(.empty)])
        #expect(reasons([response("")]) == [.responseBody(.empty)])
        #expect(reasons([request(String(repeating: "a", count: limit))]) == [])
        #expect(reasons([response(String(repeating: "a", count: limit))]) == [])
        // UTF-8 bytes, not characters: each syllable is 3.
        let wide = String(repeating: "가", count: limit / 3 + 1)
        #expect(reasons([request(wide)]) == [.requestBody(.tooLarge)])
        #expect(reasons([response(wide)]) == [.responseBody(.tooLarge)])
    }

    @Test(arguments: [
        (nil, true),
        ([RuleMethod.POST], true), ([RuleMethod.PUT], true), ([RuleMethod.PATCH], true), ([RuleMethod.QUERY], true),
        ([RuleMethod.GET, .QUERY], true),
        ([RuleMethod.GET], false), ([RuleMethod.HEAD, .DELETE, .OPTIONS], false),
    ] as [(Set<RuleMethod>?, Bool)])
    func aRequestBodyNeedsAMethodThatSendsOne(methods: Set<RuleMethod>?, kept: Bool) {
        let rule = with {
            $0.methods = methods
            $0.replaceRequestBody = RequestBodySetting(text: "x")
        }
        #expect(reasons([rule]) == (kept ? [] : [.requestBody(.noMethodSendsBody)]))
    }

    /// Whether the target is asked must not turn on whether a status is set.
    @Test func aReplacedResponseBodyIsRefusedBesideAForcedStatus() {
        #expect(reasons([with { $0.forcedStatus = 200; $0.replaceResponseBody = "x" }]) == [.responseBody(.withForcedStatus)])
        #expect(reasons([with { $0.forcedStatus = 200; $0.forcedBody = "y"; $0.replaceResponseBody = "x" }]) == [.responseBody(.withForcedStatus)])
    }

    static let everyRewrite: [@Sendable (inout Rule) -> Void] = [
        { $0.headers = [HeaderSetting(name: "X-Debug", value: "1")] },
        { $0.dropHeaders = ["X-Old"] },
        { $0.cookies = [CookieSetting(name: "flag", value: "on")] },
        { $0.dropCookies = ["tracking"] },
        { $0.replaceRequestBody = RequestBodySetting(text: "x") },
        { $0.responseHeaders = [ResponseHeader(name: "X-A", value: "1")] },
        { $0.dropResponseHeaders = ["Server"] },
        { $0.responseCookies = ["seen=1"] },
        { $0.dropResponseCookies = ["ads"] },
        { $0.replaceResponseBody = "x" },
    ]

    @Test func aPassthroughRuleTakesEveryRewriteAndStillRefusesTheRest() throws {
        let all = passthrough { rule in Self.everyRewrite.forEach { $0(&rule) } }
        #expect(reasons([all]) == [])
        for refused in [{ (rule: inout Rule) in rule.cors = true }, { $0.cacheOff = true }, { $0.keepResponseAddresses = true },
                        { $0.delayMilliseconds = 10 }, { $0.forcedStatus = 503 }] {
            var rule = all
            refused(&rule)
            #expect(reasons([rule]).contains(.responseOptionsOnPassthrough))
        }
    }

    /// The browser must send the host through the engine for the rewrite to happen at all.
    @Test func aPassthroughRuleIsRoutedOnlyWhileItRewritesSomething() throws {
        #expect(!(try book([passthrough { _ in }]).routes(host: "app.example.com")))
        for rewrite in Self.everyRewrite {
            #expect(try book([passthrough(rewrite)]).routes(host: "app.example.com"))
            #expect(!(try book([passthrough { rewrite(&$0); $0.enabled = false }]).routes(host: "app.example.com")))
        }
    }

    @Test func aRuleMissingARequestValueCannotBeOn() throws {
        let cookie = with { $0.cookies = [CookieSetting(name: "sid", value: nil)] }
        let body = with { $0.replaceRequestBody = RequestBodySetting(text: nil) }
        #expect(reasons([cookie]) == [.cookie("sid", .valueMissing)])
        #expect(reasons([body]) == [.requestBody(.valueMissing)])
        for (rule, missing) in [(cookie, MissingRequestValue.cookieValue), (body, .requestBody)] {
            var off = rule
            off.enabled = false
            #expect(reasons([off]) == [])
            #expect(rule.lacksRequestValues)
            #expect(rule.missingRequestValues == [missing])
            // A group holding it is not switched on, and the error says what is missing.
            off.group = "g"
            #expect(throws: RuleGroups.SwitchError.needsRequestValues([RuleMissingValues(id: "a", values: [missing])])) {
                try RuleGroups.use("g", in: [off])
            }
        }
        #expect(!with { $0.replaceRequestBody = RequestBodySetting(text: "x") }.lacksRequestValues)
    }

    /// The total counts forced, request and response bodies alike.
    @Test func everyKindOfBodyCountsTowardTheTotal() {
        let each = RuleBook.forcedBodyLimit
        let text = String(repeating: "x", count: each)
        var forced = patternRule("f", "f.example.com", .local(port: 3000))
        forced.forcedStatus = 503
        forced.forcedBody = text
        var request = patternRule("q", "q.example.com", .local(port: 3000))
        request.replaceRequestBody = RequestBodySetting(text: text)
        var response = patternRule("s", "s.example.com", .local(port: 3000))
        response.replaceResponseBody = text
        var both = patternRule("b", "b.example.com", .local(port: 3000))
        both.replaceRequestBody = RequestBodySetting(text: String(repeating: "x", count: each / 2))
        both.replaceResponseBody = String(repeating: "x", count: each / 2)
        let fits = [forced, request, response, both]
        #expect(RuleBook.forcedBodyTotalLimit == fits.count * each)
        #expect(RuleBook.saveProblems(in: ConfigFile(rules: fits)).isEmpty)
        var over = patternRule("o", "o.example.com", .local(port: 3000))
        over.replaceRequestBody = RequestBodySetting(text: "x")
        #expect(RuleBook.saveProblems(in: ConfigFile(rules: fits + [over])) == [RuleProblem(index: 4, id: "o", reason: .forcedBodiesTooLarge)])
    }

    /// The keys a rule wrote before these fields existed. With keys sorted, a
    /// file that uses none of the rewrites and no GraphQL names is written byte for byte as before.
    static let olderKeys: Set<String> = [
        "id", "name", "note", "enabled", "source", "match", "target", "keepHost", "rewriteOrigin", "headers", "cors", "cacheOff",
        "responseHeaders", "keepResponseAddresses", "delayMilliseconds", "forcedStatus", "forcedBody", "group", "methods",
    ]

    @Test func aRuleWithoutRewritesWritesNoNewKey() throws {
        var older = fullRule
        older.graphQLOperations = nil
        older.dropHeaders = []
        older.dropResponseHeaders = []
        older.cookies = []
        older.dropCookies = []
        older.responseCookies = []
        older.dropResponseCookies = []
        older.replaceRequestBody = nil
        older.replaceResponseBody = nil
        let object = try #require(try JSONSerialization.jsonObject(with: ConfigFile(rules: [older]).encoded()) as? [String: Any])
        let rule = try #require((object["rules"] as? [[String: Any]])?.first)
        #expect(Set(rule.keys) == Self.olderKeys)
    }

    @Test func everyRewriteIsWrittenUnderItsOwnKeyAndReadsBack() throws {
        let data = ConfigFile(rules: [fullRule]).encoded()
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rule = try #require((object["rules"] as? [[String: Any]])?.first)
        #expect(Set(rule.keys).subtracting(Self.olderKeys) == [
            "dropHeaders", "dropResponseHeaders", "cookies", "dropCookies", "responseCookies", "dropResponseCookies",
            "replaceRequestBody", "replaceResponseBody", "graphqlOperations",
        ])
        #expect(rule["cookies"] as? [[String: String]] == [["name": "flag", "value": "on"]])
        #expect(rule["replaceRequestBody"] as? [String: String] == ["text": #"{"amount":1}"#])
        #expect(try ConfigFile.parse(data).rules == [fullRule])
    }

    func ruleFile(_ fields: String) -> Data {
        Data(#"{"version":1,"rules":[{"id":"a","enabled":false,"match":{"kind":"pattern","pattern":"app.example.com"},"target":{"kind":"local","port":3000},\#(fields)}]}"#.utf8)
    }

    /// null says an export left the value out; a missing key is a broken file.
    @Test func aLeftOutValueIsNullAndAMissingOneIsAnError() throws {
        let read = try ConfigFile.parse(ruleFile(#""cookies":[{"name":"sid","value":null}],"replaceRequestBody":{"text":null}"#)).rules.first
        #expect(read?.cookies == [CookieSetting(name: "sid", value: nil)])
        #expect(read?.replaceRequestBody == RequestBodySetting(text: nil))
        #expect(throws: ConfigFileError.missingField(at: "rules[0].cookies[0].value")) { try ConfigFile.parse(ruleFile(#""cookies":[{"name":"sid"}]"#)) }
        #expect(throws: ConfigFileError.missingField(at: "rules[0].replaceRequestBody.text")) { try ConfigFile.parse(ruleFile(#""replaceRequestBody":{}"#)) }
        #expect(throws: ConfigFileError.wrongType(at: "rules[0].dropCookies")) { try ConfigFile.parse(ruleFile(#""dropCookies":"sid""#)) }
    }

    @Test func anExportWithoutHeaderValuesLeavesOutEveryRequestValueAndNothingElse() throws {
        let back = try #require(try ConfigFile.parse(RuleExport.export([fullRule], headerValues: .omit)).rules.first)
        #expect(back.headers == [HeaderSetting(name: "X-Debug", value: nil)])
        #expect(back.cookies == [CookieSetting(name: "flag", value: nil)])
        #expect(back.replaceRequestBody == RequestBodySetting(text: nil))
        #expect(!back.carriesRequestValues)
        #expect(back.lacksRequestValues)
        var restored = back
        restored.headers = fullRule.headers
        restored.cookies = fullRule.cookies
        restored.replaceRequestBody = fullRule.replaceRequestBody
        #expect(restored == fullRule)
    }

    @Test func eachRequestValueIsReasonToWarnBeforeAnExport() {
        #expect(!RuleExport.carriesHeaderValues([fine]))
        #expect(RuleExport.carriesHeaderValues([with { $0.cookies = [CookieSetting(name: "sid", value: "s3cret")] }]))
        #expect(RuleExport.carriesHeaderValues([with { $0.replaceRequestBody = RequestBodySetting(text: "x") }]))
        // Response values reach the browser anyway.
        #expect(!RuleExport.carriesHeaderValues([with { $0.responseCookies = ["a=1"]; $0.replaceResponseBody = "x" }]))
    }

    func importing(_ incoming: Rule, into current: [Rule], values: HeaderValues = .include) throws -> ImportPlan {
        try ImportPlan.make(importing: RuleExport.export([incoming], headerValues: values), into: current, mode: .append) { "new" }
    }

    @Test func aRuleThatDiffersOnlyInARewriteIsAConflict() throws {
        for rewrite in Self.everyRewrite {
            let incoming = with(rewrite)
            #expect(try importing(incoming, into: [fine]).conflicts.map(\.reason) == [.sameMatchDifferentRule])
            #expect(try importing(incoming, into: [incoming]).duplicates.count == 1)
        }
        let other = with { $0.cookies = [CookieSetting(name: "flag", value: "off")] }
        #expect(try importing(other, into: [with { $0.cookies = [CookieSetting(name: "flag", value: "on")] }]).conflicts.count == 1)
    }

    /// Every value a rule sends, set to `text`. A request cookie's value is
    /// ASCII (`isCookieValue`), so it has no second spelling.
    static let valuesSent: [(String, @Sendable (inout Rule, String) -> Void)] = [
        ("request body", { $0.replaceRequestBody = RequestBodySetting(text: $1) }),
        ("response body", { $0.replaceResponseBody = $1 }),
        ("forced body", { $0.forcedStatus = 503; $0.forcedBody = $1 }),
        ("request header", { $0.headers = [HeaderSetting(name: "X-A", value: $1)] }),
        ("response header", { $0.responseHeaders = [ResponseHeader(name: "X-A", value: $1)] }),
        ("response cookie", { $0.responseCookies = ["a=" + $1] }),
    ]

    /// Two texts Swift reads as equal can differ in the bytes that are sent:
    /// such a rule is not the one already there. A left-out request value
    /// still matches any.
    @Test func valuesCompareByTheBytesTheySend() throws {
        // U+AC00 is three bytes; U+1100 U+1161 is six and compares equal to it.
        let one = "\u{AC00}", other = "\u{1100}\u{1161}"
        #expect(one == other && Array(one.utf8) != Array(other.utf8))
        for (name, set) in Self.valuesSent {
            let current = with { set(&$0, one) }, incoming = with { set(&$0, other) }
            let plan = try importing(incoming, into: [current])
            #expect(plan.conflicts.map(\.reason) == [.sameMatchDifferentRule], "\(name)")
            #expect(plan.duplicates.isEmpty, "\(name)")
            #expect(try importing(current, into: [current]).duplicates.count == 1, "\(name)")
            if incoming.carriesRequestValues {
                #expect(try importing(incoming, into: [current], values: .omit).duplicates.count == 1, "\(name)")
            }
        }
    }

    @Test func listsCompareWithoutOrderAndHeaderNamesWithoutCase() throws {
        let current = with {
            $0.dropHeaders = ["X-A", "X-B"]
            $0.responseCookies = ["a=1", "b=2"]
        }
        let incoming = with {
            $0.dropHeaders = ["x-b", "x-a"]
            $0.responseCookies = ["b=2", "a=1"]
        }
        #expect(try importing(incoming, into: [current]).duplicates.count == 1)
    }

    /// Left-out values match any, so an export imported back is a duplicate;
    /// imported anew it comes in off.
    @Test func anImportWithoutRequestValuesComesInOff() throws {
        var on = fullRule
        on.enabled = true
        on.forcedStatus = nil
        on.forcedBody = nil
        #expect(try importing(on, into: [on], values: .omit).duplicates.count == 1)
        let fresh = try importing(on, into: [], values: .omit)
        #expect(fresh.additions.map(\.enabled) == [false])
        #expect(fresh.needHeaderValues == [on.id])
    }

    @Test func theScopeNamesTheRewritesAndHidesRequestValues() {
        let scope = RuleScope(fullRule)
        #expect(scope.dropHeaderNames == ["X-Old"])
        #expect(scope.dropResponseHeaderNames == ["Server"])
        #expect(scope.cookieNames == ["flag"])
        #expect(scope.dropCookieNames == ["tracking"])
        #expect(scope.responseCookieNames == ["seen"])
        #expect(scope.dropResponseCookieNames == ["ads"])
        #expect(scope.requestBody == .bytes(12))
        #expect(scope.responseBodyBytes == 11)
        #expect(RuleScope(fullRule.withoutRequestValues()).requestBody == .leftOut)
        #expect(RuleScope(fine).requestBody == nil)
        #expect(RuleScope(fine).responseBodyBytes == nil)
    }
}

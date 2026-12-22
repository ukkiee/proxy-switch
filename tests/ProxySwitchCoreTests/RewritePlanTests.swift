import Foundation
import Testing
@testable import ProxySwitchCore

func field(_ name: String, _ value: String) -> HTTPHeaderField {
    HTTPHeaderField(name: name, value: value)
}

func values(_ name: String, _ fields: [HTTPHeaderField]) -> [String] {
    fields.filter { $0.name.lowercased() == name.lowercased() }.map(\.value)
}

/// The plans `decide` makes for a forward or a passthrough rule.
func plans(_ rules: RuleBook, _ url: String, method: String = "GET", headers: [HTTPHeaderField] = []) throws -> (HeaderPlan, ResponsePlan) {
    switch rules.decide(try request(url), method: method, headers: headers) {
    case .forward(let forwarding): return (forwarding.headers, forwarding.response)
    case .passthrough(_, let request, let response): return (request, response)
    case let other:
        Issue.record("expected a rule to take it, got \(other)")
        throw ExpectedForward()
    }
}

/// What the request plan does to the forwarded request: headers and cookies
/// taken out and set, the headers a replaced response body cannot answer,
/// and a replaced request body.
@Suite struct RequestRewriteTests {
    let url = "https://app.example.com/api"

    func rule(_ target: RuleTarget = .local(port: 3000), _ change: (inout Rule) -> Void) -> Rule {
        var rule = patternRule("r", "app.example.com", target)
        change(&rule)
        return rule
    }

    func sent(_ rule: Rule, method: String = "POST", _ fields: [HTTPHeaderField]) throws -> [HTTPHeaderField] {
        try plans(try book([rule]), url, method: method).0.apply(to: fields)
    }

    @Test(arguments: [RuleTarget.local(port: 3000), .passthrough])
    func droppedHeadersGoWithoutCase(target: RuleTarget) throws {
        let out = try sent(rule(target) { $0.dropHeaders = ["x-debug", "Accept-Language"] },
                           [field("Host", "app.example.com"), field("X-Debug", "1"), field("accept-language", "ko"), field("Accept", "*/*")])
        #expect(values("X-Debug", out).isEmpty)
        #expect(values("Accept-Language", out).isEmpty)
        #expect(values("Accept", out) == ["*/*"])
    }

    func cookie(_ rule: Rule, _ lines: [String]) throws -> [String] {
        values("Cookie", try sent(rule, [field("Host", "app.example.com")] + lines.map { field("Cookie", $0) }))
    }

    @Test func aSetCookieTakesItsPairsPlaceAndAMissingOneGoesLast() throws {
        let setting = rule { $0.cookies = [CookieSetting(name: "flag", value: "on"), CookieSetting(name: "new", value: "1")] }
        #expect(try cookie(setting, ["a=1; flag=off; b=2"]) == ["a=1; flag=on; b=2; new=1"])
    }

    /// Paths can give a request two cookies of one name; the server then reads one value whichever it picks.
    @Test func severalPairsOfOneNameBecomeOne() throws {
        let setting = rule { $0.cookies = [CookieSetting(name: "flag", value: "on")] }
        #expect(try cookie(setting, ["flag=x; a=1; flag=y"]) == ["flag=on; a=1"])
    }

    @Test func droppedCookiesGoAndNoCookieHeaderIsLeftEmpty() throws {
        let dropping = rule { $0.dropCookies = ["tracking"] }
        #expect(try cookie(dropping, ["a=1; tracking=2; tracking=3"]) == ["a=1"])
        #expect(try cookie(dropping, ["tracking=1"]) == [])
        // Names compare exactly.
        #expect(try cookie(dropping, ["Tracking=1"]) == ["Tracking=1"])
    }

    @Test func aRequestWithoutCookiesGetsALineOnlyForASetCookie() throws {
        #expect(try cookie(rule { $0.cookies = [CookieSetting(name: "flag", value: "on")] }, []) == ["flag=on"])
        #expect(try cookie(rule { $0.dropCookies = ["flag"] }, []) == [])
    }

    @Test func aCookieLineTheRuleDoesNotChangeGoesAsSent() throws {
        #expect(try cookie(rule { $0.dropCookies = ["other"] }, ["a=1;b=2"]) == ["a=1;b=2"])
    }

    /// RFC 9113 8.2.3 joins split cookie lines with "; " for HTTP/1.1.
    @Test func twoCookieLinesBecomeOneWhenEdited() throws {
        #expect(try cookie(rule { $0.cookies = [CookieSetting(name: "b", value: "3")] }, ["a=1", "b=2"]) == ["a=1; b=3"])
    }

    let bodyHeaders = [
        field("Host", "app.example.com"), field("Content-Type", "text/plain"), field("Content-Length", "5"),
        field("Content-Encoding", "gzip"), field("Transfer-Encoding", "chunked"), field("Expect", "100-continue"), field("Accept", "*/*"),
    ]

    @Test(arguments: ["POST", "PUT", "PATCH", "QUERY"])
    func aReplacedRequestBodyWritesItsOwnHead(method: String) throws {
        let replacing = rule { $0.replaceRequestBody = RequestBodySetting(text: #"{"amount":1}"#) }
        let (plan, _) = try plans(try book([replacing]), url, method: method)
        #expect(plan.body?.text == #"{"amount":1}"#)
        let out = plan.apply(to: bodyHeaders)
        #expect(values("Content-Type", out) == ["application/json"])
        #expect(values("Content-Length", out) == ["12"])
        #expect(values("Content-Encoding", out).isEmpty)
        #expect(values("Transfer-Encoding", out).isEmpty)
        #expect(values("Expect", out).isEmpty)
        #expect(values("Accept", out) == ["*/*"])
    }

    @Test func theRulesOwnContentTypeIsTheBodys() throws {
        let replacing = rule {
            $0.headers = [HeaderSetting(name: "content-type", value: "application/x-www-form-urlencoded")]
            $0.replaceRequestBody = RequestBodySetting(text: "a=1")
        }
        let out = try sent(replacing, bodyHeaders)
        #expect(values("Content-Type", out) == ["application/x-www-form-urlencoded"])
        #expect(values("Content-Length", out) == ["3"])
    }

    /// A body on these has no defined meaning (RFC 9110 9.3); methods are case-sensitive, so "post" is one of them.
    @Test(arguments: ["GET", "HEAD", "DELETE", "OPTIONS", "post"])
    func anotherMethodKeepsItsBodyAndGetsTheOtherChanges(method: String) throws {
        let replacing = rule {
            $0.replaceRequestBody = RequestBodySetting(text: "x")
            $0.dropHeaders = ["X-Debug"]
        }
        let (plan, _) = try plans(try book([replacing]), url, method: method)
        #expect(plan.body == nil)
        let out = plan.apply(to: bodyHeaders + [field("X-Debug", "1")])
        #expect(values("Content-Type", out) == ["text/plain"])
        #expect(values("Expect", out) == ["100-continue"])
        #expect(values("X-Debug", out).isEmpty)
    }

    /// The preflight goes to the POST rule but is itself an OPTIONS.
    @Test func aPreflightAskingForPostGetsNoBody() throws {
        let replacing = rule {
            $0.methods = [.POST]
            $0.replaceRequestBody = RequestBodySetting(text: "x")
        }
        let (plan, _) = try plans(try book([replacing]), url, method: "OPTIONS",
                                  headers: [field("Origin", "https://web.example.com"), field("Access-Control-Request-Method", "POST")])
        #expect(plan.body == nil)
    }

    /// A 304 has no body to replace and a 206's range would not match it; If-Match is not about the body sent back.
    @Test(arguments: [RuleTarget.local(port: 3000), .passthrough])
    func aReplacedResponseBodyAsksForTheWholeResponse(target: RuleTarget) throws {
        let conditional = [field("If-None-Match", #""a""#), field("If-Modified-Since", "Wed, 21 Oct 2026 07:28:00 GMT"),
                           field("Range", "bytes=0-9"), field("If-Range", #""a""#), field("If-Match", #""a""#)]
        let out = try sent(rule(target) { $0.replaceResponseBody = "x" }, method: "GET", conditional)
        #expect(out.map(\.name).filter { $0 != "Host" } == ["If-Match"])
        #expect(try sent(rule(target) { _ in }, method: "GET", conditional).filter { $0.name != "Host" } == conditional)
    }
}

/// What the response plan does to the head a target or the real server sent.
@Suite struct ResponseRewriteTests {
    let url = "https://app.example.com/page"

    func rule(_ target: RuleTarget = .local(port: 3000), _ change: (inout Rule) -> Void) -> Rule {
        var rule = patternRule("r", "app.example.com", target)
        change(&rule)
        return rule
    }

    func head(_ rule: Rule, status: Int = 200, _ fields: [HTTPHeaderField]) throws -> ResponseHead {
        let rules = try book([rule])
        return rules.responseHead(fields, status: status, plan: try plans(rules, url).1, requestHeaders: [])
    }

    @Test(arguments: [RuleTarget.local(port: 3000), .passthrough])
    func droppedResponseHeadersGoWithoutCase(target: RuleTarget) throws {
        let out = try head(rule(target) { $0.dropResponseHeaders = ["server", "X-Powered-By"] },
                           [field("Server", "nginx"), field("x-powered-by", "Express"), field("Content-Type", "text/html")]).headers
        #expect(values("Server", out).isEmpty)
        #expect(values("X-Powered-By", out).isEmpty)
        #expect(values("Content-Type", out) == ["text/html"])
    }

    @Test func aDroppedCookieTakesEveryLineOfItsNameAndNoOther() throws {
        let out = try head(rule { $0.dropResponseCookies = ["ads"] }, [
            field("Set-Cookie", "ads=1; Path=/"), field("Set-Cookie", "a=1"), field("set-cookie", "ads=2; Path=/x"), field("Set-Cookie", "Ads=3"),
        ]).headers
        #expect(values("Set-Cookie", out) == ["a=1", "Ads=3"])
    }

    @Test func dropppingEveryCookieLeavesNoSetCookie() throws {
        let out = try head(rule { $0.dropResponseCookies = ["a", "b"] }, [field("Set-Cookie", "a=1"), field("Set-Cookie", "b=2")]).headers
        #expect(values("Set-Cookie", out).isEmpty)
    }

    @Test func aRuleLineTakesThePlaceOfTheTargetsLinesOfItsName() throws {
        let out = try head(rule { $0.responseCookies = ["flag=on; Path=/; Max-Age=3600"] }, [
            field("Set-Cookie", "flag=off; Path=/"), field("Set-Cookie", "other=1"), field("Set-Cookie", "flag=off; Path=/x"),
        ]).headers
        #expect(values("Set-Cookie", out) == ["other=1", "flag=on; Path=/; Max-Age=3600"])
    }

    /// Lines are never joined or split: an Expires date holds a comma.
    @Test func aLineWithACommaStaysOneLine() throws {
        let dated = "exp=1; Expires=Wed, 21 Oct 2026 07:28:00 GMT"
        let out = try head(rule {
            $0.dropResponseCookies = ["ads"]
            $0.responseCookies = ["until=1; Expires=Thu, 22 Oct 2026 07:28:00 GMT"]
        }, [field("Set-Cookie", dated), field("Set-Cookie", "ads=1")]).headers
        #expect(values("Set-Cookie", out) == [dated, "until=1; Expires=Thu, 22 Oct 2026 07:28:00 GMT"])
    }

    /// A person wrote them for the site the browser is on, so they pass as written.
    @Test func theRulesOwnLinesAreNotAddressFixed() throws {
        let fixable = "a=1; Domain=localhost; SameSite=None"
        let out = try head(rule { $0.responseCookies = ["b=1; Domain=localhost; SameSite=None"] }, [field("Set-Cookie", fixable)]).headers
        #expect(values("Set-Cookie", out) == ["a=1; SameSite=None; Secure", "b=1; Domain=localhost; SameSite=None"])
    }

    let targetHead = [
        field("Content-Type", "text/html"), field("Content-Encoding", "gzip"), field("Content-Length", "999"),
        field("Transfer-Encoding", "chunked"), field("Content-Range", "bytes 0-998/2000"), field("Accept-Ranges", "bytes"),
        field("ETag", #""v1""#), field("Last-Modified", "Wed, 21 Oct 2026 07:28:00 GMT"), field("Content-Digest", "sha-256=:a=:"),
        field("Repr-Digest", "sha-256=:b=:"), field("Cache-Control", "max-age=3600"), field("X-Kept", "1"),
    ]

    @Test(arguments: [RuleTarget.local(port: 3000), .passthrough])
    func aReplacedBodyWritesItsOwnHead(target: RuleTarget) throws {
        let replaced = try head(rule(target) { $0.replaceResponseBody = #"{"ok":true}"# }, status: 206, targetHead)
        #expect(replaced.body == .replaced(#"{"ok":true}"#))
        #expect(Set(replaced.headers.map { $0.name.lowercased() }) == ["x-kept", "content-type", "content-length", "cache-control"])
        #expect(values("Content-Type", replaced.headers) == ["application/json"])
        #expect(values("Content-Length", replaced.headers) == ["11"])
        #expect(values("Cache-Control", replaced.headers) == ["no-store"])
    }

    @Test func theRulesOwnContentTypeAndCacheControlWin() throws {
        let replaced = try head(rule {
            $0.replaceResponseBody = "<p>hi</p>"
            $0.responseHeaders = [ResponseHeader(name: "Content-Type", value: "text/html; charset=utf-8"),
                                  ResponseHeader(name: "Cache-Control", value: "max-age=5")]
        }, targetHead)
        #expect(values("Content-Type", replaced.headers) == ["text/html; charset=utf-8"])
        #expect(values("Cache-Control", replaced.headers) == ["max-age=5"])
        #expect(values("Content-Length", replaced.headers) == ["9"])
    }

    /// 1xx, 204, 205 and 304 carry no body (RFC 9110 15.2, 15.3.5, 15.3.6, 15.4.5).
    @Test(arguments: [100, 101, 103, 204, 205, 304])
    func aStatusWithoutABodyKeepsItButTakesTheOtherChanges(status: Int) throws {
        let out = try head(rule {
            $0.replaceResponseBody = "x"
            $0.dropResponseCookies = ["ads"]
            $0.responseHeaders = [ResponseHeader(name: "X-A", value: "1")]
        }, status: status, [field("ETag", #""v1""#), field("Set-Cookie", "ads=1"), field("Cache-Control", "max-age=60")])
        #expect(out.body == .notReplaced(status: status))
        #expect(values("ETag", out.headers) == [#""v1""#])
        #expect(values("Set-Cookie", out.headers).isEmpty)
        #expect(values("X-A", out.headers) == ["1"])
        #expect(values("Cache-Control", out.headers) == ["max-age=60"])
    }

    @Test func withoutABodyRuleTheBodyIsTheTargets() throws {
        #expect(try head(rule { $0.dropResponseHeaders = ["Server"] }, targetHead).body == .target)
    }

    /// Once the rule is off, the real server's answer as the rule changed it must not come back from the cache.
    @Test func aPassthroughResponseTheRuleChangedIsNotStored() throws {
        let dropping = rule(.passthrough) { $0.dropResponseCookies = ["ads"] }
        let changed = try head(dropping, [field("Set-Cookie", "ads=1"), field("Cache-Control", "max-age=60"), field("ETag", #""v1""#)])
        #expect(changed.headers == [field("ETag", #""v1""#), field("Cache-Control", "no-store")])
        let untouched = [field("Set-Cookie", "a=1"), field("Cache-Control", "max-age=60")]
        #expect(try head(dropping, untouched).headers == untouched)
        let own = rule(.passthrough) { $0.responseHeaders = [ResponseHeader(name: "Cache-Control", value: "private")] }
        #expect(values("Cache-Control", try head(own, untouched).headers) == ["private"])
    }

    /// "Changed" is about the bytes the browser gets: two texts Swift reads as
    /// equal can differ in them. Name case and line order are not a change.
    @Test func aRealServerValueThatOnlyReadsTheSameIsAChange() throws {
        // U+AC00 is three bytes; U+1100 U+1161 is six and compares equal to it.
        let sent = "\u{AC00}", other = "\u{1100}\u{1161}"
        #expect(sent == other && Array(sent.utf8) != Array(other.utf8))
        func cache(_ change: (inout Rule) -> Void) throws -> [String] {
            values("Cache-Control", try head(rule(.passthrough, change), [
                field("x-value", sent), field("Set-Cookie", "a=" + sent), field("Cache-Control", "max-age=60"),
            ]).headers)
        }
        #expect(try cache { $0.responseHeaders = [ResponseHeader(name: "X-Value", value: other)] } == ["no-store"])
        #expect(try cache { $0.responseCookies = ["a=" + other] } == ["no-store"])
        #expect(try cache { $0.responseHeaders = [ResponseHeader(name: "X-Value", value: sent)] } == ["max-age=60"])
        #expect(try cache { $0.responseCookies = ["a=" + sent] } == ["max-age=60"])
    }

    /// A forward target is not the real server: only a replaced body is marked.
    @Test func aForwardRuleChangingHeadersLeavesCachingAlone() throws {
        let out = try head(rule { $0.responseCookies = ["flag=on"] }, [field("Cache-Control", "max-age=60")]).headers
        #expect(values("Cache-Control", out) == ["max-age=60"])
    }

    /// A forced answer has no target head to take names out of: the
    /// engine's no-store and Content-Length stay (design 4: only a value the
    /// rule sets wins over them).
    @Test func aForcedAnswerCarriesTheRulesCookiesAndKeepsWhatTheEngineWrites() throws {
        let forced = rule {
            $0.forcedStatus = 503
            $0.forcedBody = "{}"
            $0.responseCookies = ["flag=on; Path=/"]
            $0.dropResponseHeaders = ["Cache-Control", "Content-Type"]
        }
        let (_, response) = try plans(try book([forced]), url)
        let out = response.forcedAnswer(status: 503, body: "{}", requestHeaders: [])
        #expect(values("Set-Cookie", out) == ["flag=on; Path=/"])
        #expect(values("Cache-Control", out) == ["no-store"])
        #expect(values("Content-Type", out) == ["application/json"])
        #expect(values("Content-Length", out) == ["2"])
    }

    /// A passthrough rule's cookie changes the real server's answer, so no-store
    /// goes on it, and taking Cache-Control out takes out only the server's.
    @Test func aChangedRealServerAnswerKeepsNoStoreWhenTheRuleDropsCacheControl() throws {
        let kept = rule(.passthrough) {
            $0.responseCookies = ["flag=on; Path=/"]
            $0.dropResponseHeaders = ["Cache-Control"]
        }
        let out = try head(kept, [field("Cache-Control", "max-age=600"), field("Content-Type", "text/html")])
        #expect(values("Cache-Control", out.headers) == ["no-store"])
        #expect(values("Set-Cookie", out.headers) == ["flag=on; Path=/"])
    }

    /// Taking out a header the server never sent changes nothing, so the answer stays cacheable.
    @Test func droppingOnlyAbsentHeadersLeavesARealServerAnswerCacheable() throws {
        let kept = rule(.passthrough) { $0.dropResponseHeaders = ["X-Gone", "Cache-Control"] }
        let target = [field("Content-Type", "text/html"), field("ETag", "\"v1\"")]
        let out = try head(kept, target)
        #expect(out.headers == target)
    }

    /// The replaced body's Content-Type and no-store survive the rule taking
    /// those names out; a value the rule sets still wins.
    @Test func aReplacedBodyKeepsItsTypeAndNoStoreUnlessTheRuleSetsThem() throws {
        let dropping = rule {
            $0.replaceResponseBody = "[]"
            $0.dropResponseHeaders = ["Cache-Control", "Content-Type"]
        }
        let out = try head(dropping, [field("Cache-Control", "max-age=600"), field("Content-Type", "text/html")])
        #expect(values("Cache-Control", out.headers) == ["no-store"])
        #expect(values("Content-Type", out.headers) == ["application/json"])
        #expect(values("Content-Length", out.headers) == ["2"])

        let setting = rule {
            $0.replaceResponseBody = "[]"
            $0.responseHeaders = [ResponseHeader(name: "Content-Type", value: "text/plain"), ResponseHeader(name: "Cache-Control", value: "max-age=5")]
        }
        let set = try head(setting, [field("Content-Type", "text/html")])
        #expect(values("Content-Type", set.headers) == ["text/plain"])
        #expect(values("Cache-Control", set.headers) == ["max-age=5"])
    }

    /// The engine leaves a response alone when its plan changes nothing.
    @Test func everyResponseRewriteIsAChange() throws {
        let rewrites: [(inout Rule) -> Void] = [
            { $0.dropResponseHeaders = ["Server"] }, { $0.responseCookies = ["a=1"] }, { $0.dropResponseCookies = ["a"] },
            { $0.replaceResponseBody = "x" },
        ]
        for rewrite in rewrites {
            var kept = rule(.local(port: 3000), rewrite)
            kept.keepResponseAddresses = true
            #expect(!(try plans(try book([kept]), url).1.changesNothing))
        }
        var plain = rule { _ in }
        plain.keepResponseAddresses = true
        #expect(try plans(try book([plain]), url).1.changesNothing)
    }
}

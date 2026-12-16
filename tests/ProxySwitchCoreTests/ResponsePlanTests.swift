import Testing
@testable import ProxySwitchCore

/// Expected headers come from the Fetch standard's CORS protocol: the names,
/// "true" for credentials, the exact origin echoed, and Vary: Origin.
@Suite struct ResponsePlanTests {
    let page = patternRule("page", "app.example.com", .local(port: 3000))

    func api(cors: Bool = true, cacheOff: Bool = false, responseHeaders: [ResponseHeader] = []) -> Rule {
        var rule = patternRule("api", "api.example.com", .local(port: 8080))
        rule.cors = cors
        rule.cacheOff = cacheOff
        rule.responseHeaders = responseHeaders
        return rule
    }

    func plan(_ rules: [Rule], _ url: String = "https://api.example.com/v1/items") throws -> Forwarding {
        try forwarding(book(rules).decide(try request(url), method: "GET", headers: []))
    }

    func origin(_ value: String) -> [HTTPHeaderField] { [HTTPHeaderField(name: "Origin", value: value)] }

    func values(_ name: String, in headers: [HTTPHeaderField]) -> [String] {
        headers.filter { $0.name.lowercased() == name.lowercased() }.map(\.value)
    }

    @Test(arguments: ["https://app.example.com", "https://api.example.com", "http://localhost:5173", "http://127.0.0.1:9",
                      "http://[::1]:3000", "https://localhost"])
    func ruleHostsAndLoopbackOnAnyPortAreAllowed(page origin: String) throws {
        let response = try plan([page, api()]).response
        let out = response.apply(to: [HTTPHeaderField(name: "Content-Type", value: "application/json")], requestHeaders: self.origin(origin))
        #expect(values("Access-Control-Allow-Origin", in: out) == [origin])
        #expect(values("Access-Control-Allow-Credentials", in: out) == ["true"])
        #expect(values("Vary", in: out) == ["Origin"])
        #expect(values("Access-Control-Expose-Headers", in: out) == ["Content-Type"])
    }

    @Test(arguments: ["https://evil.test", "null", "https://app.example.com.evil.test", "file:///tmp/a.html", "not a url"])
    func anyOtherOriginGetsNothingAdded(page origin: String) throws {
        let response = try plan([page, api()]).response
        let given = [HTTPHeaderField(name: "Content-Type", value: "text/plain")]
        #expect(response.apply(to: given, requestHeaders: self.origin(origin)) == given)
        #expect(response.apply(to: given, requestHeaders: []) == given)
    }

    @Test func aDisabledRulesHostIsNotAnAllowedOrigin() throws {
        var off = page
        off.enabled = false
        let response = try plan([off, api()]).response
        #expect(values("Access-Control-Allow-Origin", in: response.apply(to: [], requestHeaders: origin("https://app.example.com"))).isEmpty)
    }

    @Test func aWildcardRuleHostAllowsItsSubdomains() throws {
        let wide = patternRule("wide", "*.example.org", .local(port: 3001))
        let response = try plan([wide, api()]).response
        #expect(values("Access-Control-Allow-Origin", in: response.apply(to: [], requestHeaders: origin("https://shop.example.org"))) == ["https://shop.example.org"])
        #expect(values("Access-Control-Allow-Origin", in: response.apply(to: [], requestHeaders: origin("https://example.org"))).isEmpty)
    }

    @Test func theTargetsOwnCORSAnswerIsReplacedAndVaryAddedTo() throws {
        let response = try plan([page, api()]).response
        let target = [
            HTTPHeaderField(name: "access-control-allow-origin", value: "*"),
            HTTPHeaderField(name: "Access-Control-Expose-Headers", value: "*"),
            HTTPHeaderField(name: "Vary", value: "Accept-Encoding"),
            HTTPHeaderField(name: "X-Total", value: "3"),
            HTTPHeaderField(name: "Set-Cookie", value: "s=1"),
        ]
        let out = response.apply(to: target, requestHeaders: origin("https://app.example.com"))
        #expect(values("Access-Control-Allow-Origin", in: out) == ["https://app.example.com"])
        #expect(values("Access-Control-Expose-Headers", in: out) == ["Vary, X-Total"])
        #expect(values("Vary", in: out) == ["Accept-Encoding", "Origin"])
        #expect(values("Set-Cookie", in: out) == ["s=1"])
        for already in ["origin", "Accept, Origin", "*"] {
            let kept = response.apply(to: [HTTPHeaderField(name: "Vary", value: already)], requestHeaders: origin("https://app.example.com"))
            #expect(values("Vary", in: kept) == [already])
        }
    }

    @Test func cacheOffWorksOnBothTheRequestAndTheResponse() throws {
        let forward = try plan([api(cors: false, cacheOff: true)])
        let sent = forward.headers.apply(to: [
            HTTPHeaderField(name: "If-None-Match", value: "\"abc\""),
            HTTPHeaderField(name: "if-modified-since", value: "Wed, 21 Oct 2026 07:28:00 GMT"),
            HTTPHeaderField(name: "If-Match", value: "\"abc\""),
            HTTPHeaderField(name: "If-Range", value: "\"abc\""),
        ])
        #expect(sent.map(\.name) == ["Host", "If-Match", "If-Range"])
        let out = forward.response.apply(to: [
            HTTPHeaderField(name: "ETag", value: "\"abc\""),
            HTTPHeaderField(name: "Last-Modified", value: "Wed, 21 Oct 2026 07:28:00 GMT"),
            HTTPHeaderField(name: "Expires", value: "Thu, 01 Dec 2027 16:00:00 GMT"),
            HTTPHeaderField(name: "cache-control", value: "public, max-age=31536000, immutable"),
            HTTPHeaderField(name: "Content-Type", value: "text/javascript"),
        ], requestHeaders: [])
        #expect(out == [HTTPHeaderField(name: "Content-Type", value: "text/javascript"), HTTPHeaderField(name: "Cache-Control", value: "no-store")])
    }

    @Test func withoutCacheOffConditionalRequestsPassAsSent() throws {
        let sent = try plan([api()]).headers.apply(to: [HTTPHeaderField(name: "If-None-Match", value: "\"abc\"")])
        #expect(values("If-None-Match", in: sent) == ["\"abc\""])
    }

    @Test func responseHeadersReplaceTheSameNameInAnyCase() throws {
        let response = try plan([api(cors: false, responseHeaders: [ResponseHeader(name: "X-Served-By", value: "dev")])]).response
        let out = response.apply(to: [HTTPHeaderField(name: "x-served-by", value: "target"), HTTPHeaderField(name: "X-Other", value: "1")], requestHeaders: [])
        #expect(out == [HTTPHeaderField(name: "X-Other", value: "1"), HTTPHeaderField(name: "X-Served-By", value: "dev")])
    }

    @Test func aPreflightFromAnAllowedOriginIsAnsweredWithWhatItAskedFor() throws {
        let response = try plan([page, api()]).response
        let answer = response.preflightAnswer(method: "OPTIONS", requestHeaders: [
            HTTPHeaderField(name: "Origin", value: "https://app.example.com"),
            HTTPHeaderField(name: "Access-Control-Request-Method", value: "PUT"),
            HTTPHeaderField(name: "Access-Control-Request-Headers", value: "content-type,authorization"),
        ])
        #expect(answer == [
            HTTPHeaderField(name: "Access-Control-Allow-Origin", value: "https://app.example.com"),
            HTTPHeaderField(name: "Access-Control-Allow-Credentials", value: "true"),
            HTTPHeaderField(name: "Access-Control-Allow-Methods", value: "PUT"),
            HTTPHeaderField(name: "Access-Control-Allow-Headers", value: "content-type, authorization"),
            HTTPHeaderField(name: "Access-Control-Max-Age", value: "60"),
            HTTPHeaderField(name: "Vary", value: "Origin"),
        ])
    }

    @Test func anythingElseIsLeftToTheTarget() throws {
        let asking = [HTTPHeaderField(name: "Origin", value: "https://app.example.com"), HTTPHeaderField(name: "Access-Control-Request-Method", value: "PUT")]
        let response = try plan([page, api()]).response
        #expect(response.preflightAnswer(method: "OPTIONS", requestHeaders: asking) != nil)
        #expect(response.preflightAnswer(method: "GET", requestHeaders: asking) == nil)
        #expect(response.preflightAnswer(method: "OPTIONS", requestHeaders: Array(asking.prefix(1))) == nil)
        #expect(response.preflightAnswer(method: "OPTIONS", requestHeaders: [HTTPHeaderField(name: "Origin", value: "https://evil.test"), asking[1]]) == nil)
        #expect(response.preflightAnswer(method: "OPTIONS", requestHeaders: [asking[0], HTTPHeaderField(name: "Access-Control-Request-Method", value: "P T")]) == nil)
        #expect(try plan([page, api(cors: false)]).response.preflightAnswer(method: "OPTIONS", requestHeaders: asking) == nil)
    }

    // Address fixes are on unless the rule keeps the target's addresses, so
    // only such a rule with none of the three leaves the head alone.
    @Test func aRuleWithNoneOfThemChangesNothing() throws {
        var kept = api(cors: false)
        kept.keepResponseAddresses = true
        #expect(try plan([page, kept]).response.changesNothing)
        #expect(try !plan([page, api(cors: false)]).response.changesNothing)
        kept.cors = true
        #expect(try !plan([page, kept]).response.changesNothing)
    }
}

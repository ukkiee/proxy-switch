import Foundation
import Testing
@testable import ProxySwitchCore

/// A header a rule sets that its own replaced body takes out is refused at
/// save time. The names are the design's (4, 「요청·응답 변조」): a replaced
/// request body drops Content-Encoding and Expect, a replaced response body
/// drops the range and conditional request headers and the target's
/// validators, ranges and digests. Content-Type may be set beside either.
@Suite struct ClearedHeaderTests {
    func rule(_ change: (inout Rule) -> Void) -> Rule {
        var rule = patternRule("a", "app.example.com", .local(port: 3000))
        change(&rule)
        return rule
    }

    @Test(arguments: ["Content-Encoding", "content-encoding", "Expect", "EXPECT"])
    func aRequestHeaderTheRequestBodyTakesOutIsRefused(name: String) {
        let replacing = rule {
            $0.replaceRequestBody = RequestBodySetting(text: "{}")
            $0.headers = [HeaderSetting(name: name, value: "x")]
        }
        #expect(reasons([replacing]) == [.headerClearedByBody(name, header: .request, body: .request)])
        // Without a replaced body the same header is a plain rewrite.
        #expect(reasons([rule { $0.headers = [HeaderSetting(name: name, value: "x")] }]) == [])
    }

    @Test(arguments: ["Range", "if-range", "If-None-Match", "IF-MODIFIED-SINCE"])
    func aRequestHeaderTheResponseBodyTakesOutIsRefused(name: String) {
        let replacing = rule {
            $0.replaceResponseBody = "[]"
            $0.headers = [HeaderSetting(name: name, value: "x")]
        }
        #expect(reasons([replacing]) == [.headerClearedByBody(name, header: .request, body: .response)])
    }

    @Test(arguments: ["Content-Range", "accept-ranges", "ETag", "Last-Modified", "Content-Digest", "Repr-Digest"])
    func aResponseHeaderTheResponseBodyTakesOutIsRefused(name: String) {
        let replacing = rule {
            $0.replaceResponseBody = "[]"
            $0.responseHeaders = [ResponseHeader(name: name, value: "x")]
        }
        #expect(reasons([replacing]) == [.headerClearedByBody(name, header: .response, body: .response)])
        // A request body changes nothing the response carries.
        let requestOnly = rule {
            $0.replaceRequestBody = RequestBodySetting(text: "{}")
            $0.responseHeaders = [ResponseHeader(name: name, value: "x")]
        }
        #expect(reasons([requestOnly]) == [])
    }

    @Test func contentTypeMayNameEitherReplacedBody() {
        let both = rule {
            $0.replaceRequestBody = RequestBodySetting(text: "{}")
            $0.replaceResponseBody = "[]"
            $0.headers = [HeaderSetting(name: "Content-Type", value: "application/json")]
            $0.responseHeaders = [ResponseHeader(name: "content-type", value: "text/plain")]
        }
        #expect(reasons([both]) == [])
    }

    /// A name the side refuses anyway keeps its own reason, alone.
    @Test func aForbiddenNameKeepsItsOwnReason() {
        let request = rule {
            $0.replaceRequestBody = RequestBodySetting(text: "{}")
            $0.headers = [HeaderSetting(name: "Content-Length", value: "2")]
        }
        #expect(reasons([request]) == [.headerForbidden("Content-Length")])
        let response = rule {
            $0.replaceResponseBody = "[]"
            $0.responseHeaders = [ResponseHeader(name: "Content-Encoding", value: "gzip")]
        }
        #expect(reasons([response]) == [.responseHeader("Content-Encoding", .forbidden)])
    }
}

/// What the address test calls sent: only the request that leaves for a server.
@Suite struct SentRequestTests {
    func rule(_ id: String, _ host: String, _ change: (inout Rule) -> Void) -> Rule {
        var rule = patternRule(id, host, .local(port: 3000))
        rule.cookies = [CookieSetting(name: "sid", value: "v")]
        rule.replaceRequestBody = RequestBodySetting(text: "{}")
        rule.dropHeaders = ["X-Debug"]
        change(&rule)
        return rule
    }

    var rules: RuleBook {
        get throws {
            try book([rule("f", "forced.example.com") { $0.forcedStatus = 503 }, rule("n", "plain.example.com") { _ in }])
        }
    }

    @Test func aForcedAnswerSendsNoRequest() throws {
        let test = try rules.test(try request("https://forced.example.com/"), method: .POST)
        #expect(test.sentTo == nil)
        #expect(test.sentRequest == nil)
        let preflight = try rules.test(try request("https://forced.example.com/"), method: .POST, preflight: true)
        #expect(preflight.sentRequest == nil)
    }

    @Test func aForwardedRequestCarriesTheRewritesForItsMethod() throws {
        let post = try #require(try rules.test(try request("https://plain.example.com/"), method: .POST).sentRequest)
        #expect(post.body?.text == "{}")
        #expect(post.cookies.set.map(\.name) == ["sid"])
        #expect(post.drop == ["X-Debug"])
        let get = try #require(try rules.test(try request("https://plain.example.com/"), method: .GET).sentRequest)
        #expect(get.body == nil)
        #expect(get.cookies.set.map(\.name) == ["sid"])
    }

    /// The preflight that reaches the target is an OPTIONS: it carries the
    /// header and cookie rewrites and never a body.
    @Test func aPreflightSendsAnOptionsWithoutTheBody() throws {
        let test = try rules.test(try request("https://plain.example.com/"), method: .POST, preflight: true)
        #expect(test.sentMethod == "OPTIONS")
        let sent = try #require(test.sentRequest)
        #expect(sent.body == nil)
        #expect(sent.cookies.set.map(\.name) == ["sid"])
    }

    @Test func noRuleNoRoutingNoRequestRewrites() throws {
        #expect(try rules.test(try request("https://other.example.com/"), method: .POST).sentRequest == nil)
    }
}

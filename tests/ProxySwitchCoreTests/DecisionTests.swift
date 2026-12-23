import Testing
@testable import ProxySwitchCore

@Suite struct DecisionTests {
    @Test func theFirstEnabledMatchDecides() throws {
        let rules = try book([
            patternRule("off", "example.com", .local(port: 1111), enabled: false),
            patternRule("first", "example.com/a", .local(port: 2222)),
            patternRule("second", "example.com", .local(port: 3333)),
        ])
        #expect(try forwarding(rules.decide(try request("https://example.com/a/b"), method: "GET", headers: [])).destination.port == 2222)
        #expect(try forwarding(rules.decide(try request("https://example.com/b"), method: "GET", headers: [])).rule == RuleRef(index: 2, id: "second", name: nil))
    }

    @Test func passthroughAndNoMatchAreDifferentAnswers() throws {
        let rules = try book([
            patternRule("keep", "example.com/login", .passthrough, name: "login stays"),
            patternRule("app", "example.com", .local(port: 3000)),
        ])
        let untouched = HeaderPlan(host: .keepOriginal, originRewrite: nil, set: [])
        #expect(rules.decide(try request("https://example.com/login"), method: "GET", headers: [])
            == .passthrough(Forwarding(rule: RuleRef(index: 0, id: "keep", name: "login stays"),
                                       destination: Destination(scheme: .https, host: "example.com", port: 443, path: "/login", query: nil),
                                       headers: untouched, response: ResponsePlan(noStoreWhenChanged: true),
                                       delayMilliseconds: nil, forcedStatus: nil, forcedBody: nil)))
        #expect(rules.decide(try request("https://other.com/login"), method: "GET", headers: []) == .noMatch)
    }

    @Test func aPassthroughCarriesItsHeadersAndLeavesHostAndOriginAlone() throws {
        let rules = try book([
            patternRule("keep", "example.com/login", .passthrough, keepHost: false, rewriteOrigin: true,
                        headers: [HeaderSetting(name: "X-Debug", value: "1")]),
        ])
        guard case .passthrough(let taken) = rules.decide(try request("https://example.com/login"), method: "GET", headers: []) else {
            Issue.record("expected passthrough")
            return
        }
        let plan = taken.headers
        let sent = [HTTPHeaderField(name: "Host", value: "example.com"), HTTPHeaderField(name: "Origin", value: "https://example.com"),
                    HTTPHeaderField(name: "x-debug", value: "0")]
        #expect(plan.apply(to: sent) == [
            HTTPHeaderField(name: "Host", value: "example.com"), HTTPHeaderField(name: "Origin", value: "https://example.com"),
            HTTPHeaderField(name: "X-Debug", value: "1"),
        ])
    }

    @Test func aDisabledPassthroughNoLongerShieldsItsPath() throws {
        let rules = try book([
            patternRule("keep", "example.com/login", .passthrough, enabled: false),
            patternRule("app", "example.com", .local(port: 3000)),
        ])
        #expect(try forwarding(rules.decide(try request("https://example.com/login"), method: "GET", headers: [])).destination.url == "http://localhost:3000/login")
    }

    // Three regex rules from an earlier routing plan, as simple patterns.
    // Studio's exclusions become passthrough rules above it. They are path
    // prefixes, so unlike the regex, "/login-help" and "?next=/login" are not
    // excluded.
    static let threeApps: [Rule] = [
        patternRule("studio-login", "acme.test/sample-app/login", .passthrough),
        patternRule("studio-oauth", "acme.test/sample-app/oauth", .passthrough),
        patternRule("studio-api", "acme.test/sample-app/_/api", .passthrough),
        patternRule("studio", "acme.test/sample-app", .local(port: 5273)),
        patternRule("magnet", "*.acme.test/_/sample-widget", .local(port: 5174)),
        patternRule("gateway", "https://gateway.dev.acme-apis.test/sample-app", .local(port: 3000), stripPath: true),
    ]

    @Test(arguments: [
        ("https://acme.test/sample-app/editor?id=3", "http://localhost:5273/sample-app/editor?id=3"),
        ("https://acme.test/sample-app", "http://localhost:5273/sample-app"),
        ("wss://acme.test/sample-app/", "ws://localhost:5273/sample-app/"),
        ("https://acme.test/sample-app/login-help", "http://localhost:5273/sample-app/login-help"),
        ("https://acme.test/sample-app/x?next=/login", "http://localhost:5273/sample-app/x?next=/login"),
        ("https://shop.acme.test/_/sample-widget/src/main.ts", "http://localhost:5174/_/sample-widget/src/main.ts"),
        ("wss://a.b.acme.test/_/sample-widget?token=x", "ws://localhost:5174/_/sample-widget?token=x"),
        ("https://gateway.dev.acme-apis.test/sample-app/accounts?id=1", "http://localhost:3000/accounts?id=1"),
        ("https://gateway.dev.acme-apis.test/sample-app", "http://localhost:3000/"),
        ("https://gateway.dev.acme-apis.test/sample-app/", "http://localhost:3000/"),
        ("https://gateway.dev.acme-apis.test/sample-app?x=1", "http://localhost:3000/?x=1"),
        ("https://gateway.dev.acme-apis.test/sample-app/sample-app/a", "http://localhost:3000/sample-app/a"),
    ])
    func threeAppsForward(_ url: String, _ expected: String) throws {
        let decision = try book(Self.threeApps).decide(try request(url), method: "GET", headers: [])
        #expect(try forwarding(decision).destination.url == expected)
    }

    @Test(arguments: [
        ("https://acme.test/sample-app/login", "studio-login"),
        ("https://acme.test/sample-app/oauth/callback?code=1", "studio-oauth"),
        ("https://acme.test/sample-app/_/api/v1/items", "studio-api"),
    ])
    func threeAppsExceptionsStayOnTheRealServer(_ url: String, _ rule: String) throws {
        let decision = try book(Self.threeApps).decide(try request(url), method: "GET", headers: [])
        guard case .passthrough(let taken) = decision else {
            Issue.record("expected passthrough, got \(decision)")
            return
        }
        #expect(taken.rule.id == rule)
    }

    @Test(arguments: [
        "https://acme.test/sample-app-other",
        "https://acme.test/_/sample-widget",
        "http://gateway.dev.acme-apis.test/sample-app",
        "https://gateway.dev.acme-apis.test/sample-app-other",
        "https://dev.acme-apis.test/sample-app",
    ])
    func threeAppsLeaveTheRestAlone(_ url: String) throws {
        #expect(try book(Self.threeApps).decide(try request(url), method: "GET", headers: []) == .noMatch)
    }
}

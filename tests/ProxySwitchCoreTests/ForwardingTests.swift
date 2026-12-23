import Testing
@testable import ProxySwitchCore

@Suite struct ForwardingTests {
    let browser = [
        HTTPHeaderField(name: "Host", value: "shop.example.com"),
        HTTPHeaderField(name: "Origin", value: "https://shop.example.com"),
        HTTPHeaderField(name: "Referer", value: "https://shop.example.com/page/a?x=1#top"),
        HTTPHeaderField(name: "x-debug", value: "0"),
        HTTPHeaderField(name: "Cookie", value: "s=1"),
    ]

    func plan(_ rule: Rule, _ url: String = "https://shop.example.com/app") throws -> Forwarding {
        try forwarding(book([rule]).decide(try request(url), method: "GET", headers: []))
    }

    @Test func byDefaultHostIsTheTargetAndOriginAndRefererStay() throws {
        let forward = try plan(patternRule("r", "shop.example.com", .local(port: 3000)))
        #expect(forward.headers.apply(to: browser) == [
            HTTPHeaderField(name: "Host", value: "localhost:3000"),
            HTTPHeaderField(name: "Origin", value: "https://shop.example.com"),
            HTTPHeaderField(name: "Referer", value: "https://shop.example.com/page/a?x=1#top"),
            HTTPHeaderField(name: "x-debug", value: "0"),
            HTTPHeaderField(name: "Cookie", value: "s=1"),
        ])
    }

    @Test func keepHostForwardsTheBrowsersHost() throws {
        let forward = try plan(patternRule("r", "shop.example.com", .local(port: 3000), keepHost: true))
        #expect(forward.headers.host == .keepOriginal)
        #expect(forward.headers.apply(to: browser).first == HTTPHeaderField(name: "Host", value: "shop.example.com"))
    }

    @Test func rewriteOriginSwapsOnlyTheOriginPart() throws {
        let forward = try plan(patternRule("r", "shop.example.com", .local(port: 3000), rewriteOrigin: true))
        let sent = forward.headers.apply(to: browser)
        #expect(sent[1] == HTTPHeaderField(name: "Origin", value: "http://localhost:3000"))
        #expect(sent[2] == HTTPHeaderField(name: "Referer", value: "http://localhost:3000/page/a?x=1"))
    }

    // A page on another site must not get past the dev server's origin check.
    @Test func rewriteOriginLeavesAnotherSitesOriginAndRefererAlone() throws {
        let forward = try plan(patternRule("r", "shop.example.com", .local(port: 3000), rewriteOrigin: true))
        let foreign = [
            HTTPHeaderField(name: "Origin", value: "https://evil.test"),
            HTTPHeaderField(name: "Referer", value: "https://evil.test/page?x=1"),
        ]
        #expect(Array(forward.headers.apply(to: foreign).dropFirst()) == foreign)
        let otherPort = [
            HTTPHeaderField(name: "Origin", value: "https://shop.example.com:8443"),
            HTTPHeaderField(name: "Referer", value: "http://shop.example.com/a"),
        ]
        #expect(Array(forward.headers.apply(to: otherPort).dropFirst()) == otherPort)
    }

    @Test func rewriteOriginMatchesTheSameOriginWrittenDifferently() throws {
        let forward = try plan(patternRule("r", "shop.example.com", .local(port: 3000), rewriteOrigin: true))
        let sent = forward.headers.apply(to: [
            HTTPHeaderField(name: "Origin", value: "HTTPS://Shop.Example.com:443"),
            HTTPHeaderField(name: "Referer", value: "https://shop.example.com:443/p"),
        ])
        #expect(Array(sent.dropFirst()) == [
            HTTPHeaderField(name: "Origin", value: "http://localhost:3000"),
            HTTPHeaderField(name: "Referer", value: "http://localhost:3000/p"),
        ])
    }

    @Test func aWebSocketsOriginIsItsPagesHTTPOrigin() throws {
        let forward = try plan(patternRule("r", "shop.example.com", .local(port: 3000), rewriteOrigin: true), "wss://shop.example.com/_next/webpack-hmr")
        let same = forward.headers.apply(to: [HTTPHeaderField(name: "Origin", value: "https://shop.example.com")])
        #expect(same.last == HTTPHeaderField(name: "Origin", value: "http://localhost:3000"))
        let foreign = forward.headers.apply(to: [HTTPHeaderField(name: "Origin", value: "https://evil.test")])
        #expect(foreign.last == HTTPHeaderField(name: "Origin", value: "https://evil.test"))
    }

    @Test func rewriteOriginAddsNothingTheRequestDidNotCarry() throws {
        let forward = try plan(patternRule("r", "shop.example.com", .local(port: 3000), rewriteOrigin: true))
        let sent = forward.headers.apply(to: [HTTPHeaderField(name: "Host", value: "shop.example.com")])
        #expect(sent == [HTTPHeaderField(name: "Host", value: "localhost:3000")])
        let opaque = forward.headers.apply(to: [HTTPHeaderField(name: "Origin", value: "null")])
        #expect(opaque == [HTTPHeaderField(name: "Host", value: "localhost:3000"), HTTPHeaderField(name: "Origin", value: "null")])
    }

    @Test func noForwardedHeadersAreMade() throws {
        let forward = try plan(patternRule("r", "shop.example.com", .remote("https://staging.example.com"), rewriteOrigin: true))
        let names = forward.headers.apply(to: browser).map { $0.name.lowercased() }
        #expect(!names.contains { $0.hasPrefix("x-forwarded") || $0 == "forwarded" || $0 == "via" })
    }

    @Test func xForwardedHeadersAreRefusedInRules() {
        for name in ["X-Forwarded-Host", "x-forwarded-for", "X-FORWARDED-PROTO"] {
            let rule = patternRule("r", "a.test", .local(port: 3000), headers: [HeaderSetting(name: name, value: "x")])
            #expect(reasons([rule]) == [.headerForbidden(name)], "\(name)")
        }
    }

    @Test(arguments: [false, true])
    func aForwardDropsXForwardedHeadersTheRequestCarried(rewriteOrigin: Bool) throws {
        let forward = try plan(patternRule("r", "shop.example.com", .local(port: 3000), rewriteOrigin: rewriteOrigin))
        let carried = browser + [
            HTTPHeaderField(name: "X-Forwarded-Host", value: "shop.example.com"),
            HTTPHeaderField(name: "x-forwarded-proto", value: "https"),
        ]
        let names = forward.headers.apply(to: carried).map { $0.name.lowercased() }
        #expect(!names.contains { $0.hasPrefix("x-forwarded-") })
        #expect(names.contains("cookie"))
    }

    @Test func aPassthroughLeavesXForwardedHeadersAsSent() throws {
        let rules = try book([patternRule("keep", "shop.example.com", .passthrough)])
        guard case .passthrough(let taken) = rules.decide(try request("https://shop.example.com/app"), method: "GET", headers: []) else {
            Issue.record("expected a passthrough")
            return
        }
        let headers = taken.headers
        let carried = [HTTPHeaderField(name: "Host", value: "shop.example.com"), HTTPHeaderField(name: "X-Forwarded-For", value: "10.0.0.1")]
        #expect(headers.apply(to: carried) == carried)
    }

    @Test func ruleHeadersReplaceWithoutCaseAndAdd() throws {
        let forward = try plan(patternRule("r", "shop.example.com", .local(port: 3000), headers: [
            HeaderSetting(name: "X-Debug", value: "1"),
            HeaderSetting(name: "Authorization", value: "Bearer t"),
        ]))
        #expect(forward.headers.apply(to: browser) == [
            HTTPHeaderField(name: "Host", value: "localhost:3000"),
            HTTPHeaderField(name: "Origin", value: "https://shop.example.com"),
            HTTPHeaderField(name: "Referer", value: "https://shop.example.com/page/a?x=1#top"),
            HTTPHeaderField(name: "Cookie", value: "s=1"),
            HTTPHeaderField(name: "X-Debug", value: "1"),
            HTTPHeaderField(name: "Authorization", value: "Bearer t"),
        ])
    }

    @Test func aRemoteTargetKeepsItsSchemeAndPort() throws {
        let https = try plan(patternRule("r", "shop.example.com", .remote("https://staging.example.com")))
        #expect(https.destination.url == "https://staging.example.com/app")
        #expect(https.headers.host == .set("staging.example.com"))
        let socket = try plan(patternRule("r", "shop.example.com", .remote("https://staging.example.com")), "wss://shop.example.com/hmr")
        #expect(socket.destination.url == "wss://staging.example.com/hmr")
        let plain = try plan(patternRule("r", "shop.example.com", .remote("http://staging.example.com:8080/"), rewriteOrigin: true))
        #expect(plain.destination.url == "http://staging.example.com:8080/app")
        #expect(plain.headers.host == .set("staging.example.com:8080"))
        #expect(plain.headers.originRewrite == "http://staging.example.com:8080")
    }

    @Test func aWebSocketOriginIsTheHTTPOrigin() throws {
        let forward = try plan(patternRule("r", "shop.example.com", .local(port: 5173), rewriteOrigin: true), "wss://shop.example.com/")
        #expect(forward.destination.url == "ws://localhost:5173/")
        #expect(forward.headers.originRewrite == "http://localhost:5173")
    }

    @Test func stripPathTakesThePatternPathOnceAndKeepsTheQuery() throws {
        let rule = patternRule("r", "shop.example.com/api", .local(port: 3000), stripPath: true)
        #expect(try plan(rule, "https://shop.example.com/api/users?id=1").destination.url == "http://localhost:3000/users?id=1")
        #expect(try plan(rule, "https://shop.example.com/api").destination.url == "http://localhost:3000/")
        #expect(try plan(rule, "https://shop.example.com/api?x").destination.url == "http://localhost:3000/?x")
        #expect(try plan(rule, "https://shop.example.com/api/api/v").destination.url == "http://localhost:3000/api/v")
    }

    @Test func transportHeadersAreRefusedAtSaveTime() {
        for name in ["Host", "content-length", "Connection", "Transfer-Encoding", "Upgrade", "Keep-Alive", "TE"] {
            let rule = patternRule("r", "a.test", .local(port: 3000), headers: [HeaderSetting(name: name, value: "x")])
            #expect(reasons([rule]) == [.headerForbidden(name)], "\(name)")
        }
    }

    @Test func badHeaderSettingsAreRefusedAtSaveTime() {
        func check(_ headers: [HeaderSetting], enabled: Bool = true) -> [RuleProblem.Reason] {
            reasons([patternRule("r", "a.test", .local(port: 3000), enabled: enabled, headers: headers)])
        }
        #expect(check([HeaderSetting(name: "Bad Name", value: "x")]) == [.headerNameInvalid("Bad Name")])
        #expect(check([HeaderSetting(name: "", value: "x")]) == [.headerNameInvalid("")])
        #expect(check([HeaderSetting(name: "X-A", value: "a\r\nX-Evil: 1")]) == [.headerValueInvalid("X-A")])
        #expect(check([HeaderSetting(name: "X-A", value: "1"), HeaderSetting(name: "x-a", value: "2")]) == [.headerDuplicate("x-a")])
        #expect(check([HeaderSetting(name: "X-A", value: nil)]) == [.headerValueMissing("X-A")])
        #expect(check([HeaderSetting(name: "X-A", value: nil)], enabled: false) == [])
    }
}

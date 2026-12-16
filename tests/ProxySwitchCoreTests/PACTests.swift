import Foundation
import JavaScriptCore
import Testing
@testable import ProxySwitchCore

/// Runs the generated script in JavaScriptCore, as a PAC host would.
func proxyFor(_ script: String, host: String) throws -> String {
    let context = try #require(JSContext())
    context.evaluateScript(script)
    #expect(context.exception == nil, "script did not load: \(String(describing: context.exception))")
    let function = try #require(context.objectForKeyedSubscript("FindProxyForURL"))
    let answer = try #require(function.call(withArguments: ["https://" + host + "/", host]))
    #expect(context.exception == nil)
    return answer.toString()
}

@Suite struct PACTests {
    static let proxy = "PROXY 127.0.0.1:9123"

    let rules: [Rule] = [
        patternRule("a", "*.example.com/app", .local(port: 3000)),
        patternRule("b", "api.test", .remote("https://staging.api.test")),
        patternRule("c", "skip.example.org", .passthrough),
        patternRule("d", "off.test", .local(port: 3000), enabled: false),
        Rule(id: "e", match: .regex("https://.*", hosts: ["*.regex.test", "Exact.Regex.Test"], stripPrefix: nil), target: .local(port: 3000)),
    ]

    func script() throws -> String {
        guard case .script(let text) = try book(rules).pac(proxyPort: 9123) else {
            Issue.record("expected a script")
            return ""
        }
        return text
    }

    @Test(arguments: [
        ("a.example.com", proxy),
        ("b.a.example.com", proxy),
        ("A.Example.COM", proxy),
        ("example.com", "DIRECT"),
        ("xexample.com", "DIRECT"),
        ("api.test", proxy),
        ("API.TEST", proxy),
        ("api.test.evil", "DIRECT"),
        ("sub.api.test", "DIRECT"),
        ("off.test", "DIRECT"),
        ("skip.example.org", "DIRECT"),
        ("x.regex.test", proxy),
        ("exact.regex.test", proxy),
        ("regex.test", "DIRECT"),
        ("unrelated.net", "DIRECT"),
    ])
    func routesOnlyHostsOfEnabledRules(_ host: String, _ expected: String) throws {
        #expect(try proxyFor(try script(), host: host) == expected)
    }

    @Test func nothingToRouteIsItsOwnAnswer() throws {
        #expect(try book([]).pac(proxyPort: 9123) == .nothingToRoute)
        #expect(try book([patternRule("d", "off.test", .local(port: 3000), enabled: false)]).pac(proxyPort: 9123) == .nothingToRoute)
        #expect(try book([patternRule("c", "skip.test", .passthrough)]).pac(proxyPort: 9123) == .nothingToRoute)
        let headerless = try book([patternRule("c", "skip.test", .passthrough)])
        #expect(!headerless.routes(host: "skip.test"))
    }

    @Test func aPassthroughWithHeadersIsRouted() throws {
        let header = [HeaderSetting(name: "X-Debug", value: "1")]
        let rules = try book([
            patternRule("h", "*.headers.test", .passthrough, headers: header),
            patternRule("off", "off.test", .passthrough, enabled: false, headers: header),
        ])
        guard case .script(let script) = try rules.pac(proxyPort: 9123) else {
            Issue.record("expected a script")
            return
        }
        #expect(try proxyFor(script, host: "a.headers.test") == Self.proxy)
        #expect(try proxyFor(script, host: "off.test") == "DIRECT")
        #expect(rules.routes(host: "A.Headers.Test"))
        #expect(!rules.routes(host: "off.test"))
    }

    /// The engine's host list (`pxs on`, `pxs status`) reads this list, so a
    /// host several rules share is named once.
    @Test func aHostSeveralRulesShareIsRoutedOnce() throws {
        let rules = try book([
            Rule(id: "reads", match: .pattern("api.example.com/orders", stripPath: false), target: .local(port: 3000), methods: [.GET]),
            Rule(id: "writes", match: .pattern("api.example.com/orders", stripPath: false), target: .local(port: 3000), methods: [.POST]),
            patternRule("users", "api.example.com/users", .local(port: 3000)),
            patternRule("web", "*.example.com", .local(port: 3001)),
            patternRule("site", "api.example.com", .local(port: 3002)),
        ])
        #expect(rules.routedHostPatterns.map(\.text) == ["api.example.com", "*.example.com"])
    }

    @Test func routesAgreesWithThePACFile() throws {
        let rules = try book(rules)
        let script = try script()
        for host in ["a.example.com", "example.com", "api.test", "skip.example.org", "off.test", "x.regex.test", "unrelated.net"] {
            #expect(rules.routes(host: host) == (try proxyFor(script, host: host) == Self.proxy), "\(host)")
        }
    }

    @Test func refusesAPortOutsideTheRange() throws {
        let rules = try book(rules)
        #expect(throws: PACPortOutOfRange(port: 0)) { try rules.pac(proxyPort: 0) }
        #expect(throws: PACPortOutOfRange(port: 65536)) { try rules.pac(proxyPort: 65536) }
    }

    @Test func hostTextCannotBreakTheScript() throws {
        let hostile = renderPAC(exact: ["a\"b", "c\\d", "e';alert(1);'", "</script>\u{2028}"], suffixes: [".x\"y"], proxyHost: "127.0.0.1", proxyPort: 8080)
        #expect(try proxyFor(hostile, host: "a\"b") == "PROXY 127.0.0.1:8080")
        #expect(try proxyFor(hostile, host: "c\\d") == "PROXY 127.0.0.1:8080")
        #expect(try proxyFor(hostile, host: "e';alert(1);'") == "PROXY 127.0.0.1:8080")
        #expect(try proxyFor(hostile, host: "z.x\"y") == "PROXY 127.0.0.1:8080")
        #expect(try proxyFor(hostile, host: "other") == "DIRECT")
    }
}

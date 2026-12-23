import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchEngine
import ProxySwitchPresentation
import Testing

@Suite struct RequestLogPresentationTests {
    private func record(kind: RequestRecord.Kind = .forward, rule: String? = nil, name: String? = nil, target: String? = "http://localhost:3000",
                        status: Int? = 200, failure: String? = nil, ms: Int = 10, url: String = "https://app.example.com/a/b") -> JSONValue {
        var ruleObject: [String: JSONValue]? = rule.map { ["id": .string($0)] }
        if let name { ruleObject?["name"] = .string(name) }
        return .object([
            "time": .string("2026-12-16T00:00:00Z"), "method": .string("GET"), "url": .string(url), "kind": .string(kind.rawValue),
            "rule": ruleObject.map(JSONValue.object) ?? .null, "target": target.map(JSONValue.string) ?? .null,
            "status": status.map(JSONValue.int) ?? .null, "failure": failure.map(JSONValue.string) ?? .null, "durationMilliseconds": .int(ms),
        ])
    }

    private func row(_ record: JSONValue, rules: [Rule] = []) throws -> RequestRow {
        try #require(RequestLog.rows(.array([record]), rules: rules, timeZone: TimeZone(identifier: "UTC")!).first)
    }

    @Test(arguments: [
        (200, nil, RequestOutcome.success), (204, nil, .success), (304, nil, .success),
        (400, nil, .clientError), (401, nil, .clientError), (499, nil, .clientError),
        (500, nil, .serverError), (502, nil, .serverError),
        (nil, nil, .failed), (nil, "connectFailed", .failed), (200, "clientClosed", .failed),
    ] as [(Int?, String?, RequestOutcome)])
    func statusesFallIntoTheirGroup(_ status: Int?, _ failure: String?, _ outcome: RequestOutcome) {
        #expect(RequestOutcome(status: status, failure: failure) == outcome)
    }

    /// Every kind the engine writes, with where the screen says it went. The
    /// switch has no default, so a new engine kind does not compile here
    /// until it has a destination.
    private func expected(_ kind: RequestRecord.Kind) -> RequestDestination? {
        switch kind {
        case .forward: .local("localhost:3000")
        case .passthrough: .realServer
        case .noMatch: .unrouted
        case .refused, .undecidable: .refused
        case .preflight: .preflight
        case .forced: .forced
        case .forcedBody: .forcedBody
        case .engine: nil
        }
    }

    @Test func eachEngineKindHasADestination() throws {
        let kinds: [RequestRecord.Kind] = [.forward, .passthrough, .noMatch, .refused, .engine, .preflight, .undecidable, .forced, .forcedBody]
        for kind in kinds {
            let rows = RequestLog.rows(.array([record(kind: kind, rule: "r-1")]), rules: [], timeZone: TimeZone(identifier: "UTC")!)
            #expect(rows.first?.destination == expected(kind), "\(kind)")
        }
    }

    @Test(arguments: [
        ("http://localhost:3000", RequestDestination.local("localhost:3000")),
        ("http://127.0.0.1:8080", .local("127.0.0.1:8080")),
        ("http://[::1]:5173", .local("[::1]:5173")),
        ("https://staging.example.com", .remote("staging.example.com")),
        ("https://qa.acme.test:8443", .remote("qa.acme.test:8443")),
    ])
    func aForwardTargetReadsAsLocalOrAnotherServer(_ target: String, _ destination: RequestDestination) {
        #expect(RequestDestination(kind: RequestRecord.Kind.forward.rawValue, target: target) == destination)
    }

    @Test func aRuleIsNamedAsItIsNowByItsID() throws {
        let rules = [
            Rule(id: "r-1", name: "web", match: .pattern("app.example.com", stripPath: false), target: .local(port: 3000)),
            Rule(id: "r-2", match: .pattern("api.example.com/v1", stripPath: true), target: .local(port: 4000)),
            Rule(id: "r-3", match: .regex(#"https://app\.example\.com/v[0-9]+/.*"#, hosts: ["app.example.com"], stripPrefix: nil),
                 target: .local(port: 4000)),
        ]
        // The engine wrote down an older name; the list's name wins.
        #expect(try row(record(rule: "r-1", name: "old-name"), rules: rules).rule == .rule("web"))
        #expect(try row(record(rule: "r-2"), rules: rules).rule == .rule("api.example.com/v1"))
        #expect(try row(record(rule: "r-3"), rules: rules).rule == .rule(#"https://app\.example\.com/v[0-9]+/.*"#))
        #expect(try row(record(kind: .noMatch, rule: nil), rules: rules).rule == .none)
    }

    @Test func aDeletedRuleSaysSoWithTheNameTheEngineKept() throws {
        let gone = try row(record(rule: "z-9", name: "old-api"))
        #expect(gone.rule == .deleted("old-api"))
        #expect(Copy.logRule(gone.rule) != "old-api" && Copy.logRule(gone.rule).contains("old-api"))
        let unnamed = try row(record(rule: "z-9"))
        #expect(unnamed.rule == .deleted(nil))
        #expect(Copy.logRule(unnamed.rule) != Copy.logRule(.none))
    }

    @Test func theFiltersPickProblemsAndRuleMatches() throws {
        let rules = [Rule(id: "r-1", match: .pattern("app.example.com", stripPath: false), target: .local(port: 3000))]
        let records: JSONValue = .array([
            record(rule: "r-1", status: 200),
            record(rule: "r-1", status: 302),
            record(rule: "r-1", status: 404),
            record(rule: "r-1", status: 503),
            record(rule: "r-1", status: nil, failure: "connectFailed"),
            record(kind: .noMatch, rule: nil, target: "https://app.example.com", status: 200),
            record(kind: .refused, rule: nil, target: nil, status: 403),
            record(kind: .forced, rule: "r-1", target: nil, status: 401),
            record(rule: "z-9", status: 200),
        ])
        let rows = RequestLog.rows(records, rules: rules, timeZone: TimeZone(identifier: "UTC")!).reversed().map { $0 }
        #expect(RequestFilter.all.rows(rows).count == 9)
        #expect(RequestFilter.problems.rows(rows).map(\.status) == ["404", "503", Copy.logFailed, "403", "401"])
        // A deleted rule still decided where its request went.
        #expect(RequestFilter.followedRule.rows(rows).count == 7)
        #expect(!RequestFilter.followedRule.rows(rows).contains { $0.destination == .unrouted || $0.destination == .refused })
    }

    @Test func slowCountsOnlyTimeBeyondTheRulesDelay() throws {
        let delayed = [Rule(id: "d", match: .pattern("app.example.com", stripPath: false), target: .local(port: 3000), delayMilliseconds: 2000)]
        #expect(try !row(record(rule: "d", ms: 2400), rules: delayed).slow)
        #expect(try row(record(rule: "d", ms: 3000), rules: delayed).slow)
        #expect(try row(record(rule: "d", ms: 3000), rules: delayed).delay == Copy.delayPhrase(2000))
        #expect(try !row(record(rule: "x", ms: RequestLog.slowMilliseconds - 1)).slow)
        #expect(try row(record(rule: "x", ms: RequestLog.slowMilliseconds)).slow)
    }

    /// The engine waits only before a target and before a rule's own answer. A
    /// preflight it answers, and a request it refuses, took no part of the delay.
    @Test func onlyARequestThatWaitedSaysSoAndIsJudgedWithoutTheDelay() throws {
        let rules = [Rule(id: "d", match: .pattern("app.example.com", stripPath: false), target: .passthrough, cors: true,
                          delayMilliseconds: 2000, forcedStatus: 503)]
        for kind in [RequestRecord.Kind.forward, .passthrough, .forced, .forcedBody] {
            let waited = try row(record(kind: kind, rule: "d", ms: 2010), rules: rules)
            #expect(waited.delay == Copy.delayPhrase(2000) && waited.excessMilliseconds == 10, "\(kind)")
        }
        for kind in [RequestRecord.Kind.preflight, .undecidable] {
            let quick = try row(record(kind: kind, rule: "d", target: nil, status: 204, ms: 3), rules: rules)
            #expect(quick.delay == nil && quick.excessMilliseconds == 3, "\(kind)")
            #expect(!quick.accessibilityLabel.contains(Copy.delayPhrase(2000)), "\(kind)")
        }
    }

    @Test func hostAndPathReadApartWithTheWholeURLKept() throws {
        let shown = try row(record(url: "https://app.example.com:8443/dashboard/settings/team"))
        #expect(shown.host == "app.example.com:8443")
        #expect(shown.path == "/dashboard/settings/team")
        #expect(shown.url == "https://app.example.com:8443/dashboard/settings/team")
        #expect(try row(record(url: "https://app.example.com")).path == "/")
    }

    @Test func aRowReadsAsOneSentence() throws {
        // The row's words are fixed when it is made, so it is made in English too.
        let failed = try Language.$bound.withValue(.english) { try row(record(rule: "r-1", status: nil, failure: "connectFailed", url: "https://app.example.com/cart"),
                             rules: [Rule(id: "r-1", name: "shop", match: .pattern("app.example.com", stripPath: false), target: .local(port: 3000))]) }
        let label = Language.$bound.withValue(.english) { failed.accessibilityLabel }
        #expect(!label.contains("\n"))
        for part in ["app.example.com/cart", "shop", "localhost:3000"] { #expect(label.contains(part), "\(part)") }
        #expect(label.contains(Language.$bound.withValue(.english) { Copy.logFailure("connectFailed") }))
    }
}

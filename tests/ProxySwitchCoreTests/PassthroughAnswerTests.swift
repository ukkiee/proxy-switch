import Foundation
import Testing
@testable import ProxySwitchCore

/// A passthrough rule with a delay or a forced status: which combinations are
/// taken, which rules the host is routed for, and what `decide` answers.
@Suite struct PassthroughAnswerTests {
    static func kept(_ change: (inout Rule) -> Void = { _ in }) -> Rule {
        var one = patternRule("p", "real.example.com", .passthrough)
        change(&one)
        return one
    }

    static let taken: [Rule] = [
        kept { $0.delayMilliseconds = 1 },
        kept { $0.delayMilliseconds = RuleBook.delayLimitMilliseconds },
        kept { $0.forcedStatus = 503 },
        kept { $0.forcedStatus = 503; $0.forcedBody = "down" },
        kept { $0.forcedStatus = 503; $0.cors = true },
        kept { $0.forcedStatus = 503; $0.cors = true; $0.forcedBody = "down"; $0.delayMilliseconds = 10 },
        kept { $0.forcedStatus = 401; $0.responseHeaders = [ResponseHeader(name: "WWW-Authenticate", value: "Bearer")] },
    ]

    @Test(arguments: taken.indices)
    func theseAreTaken(_ index: Int) {
        #expect(reasons([Self.taken[index]]) == [])
    }

    static let refused: [(Rule, RuleProblem.Reason)] = [
        (kept { $0.cors = true }, .responseOptionsOnPassthrough),
        (kept { $0.cors = true; $0.delayMilliseconds = 10 }, .responseOptionsOnPassthrough),
        (kept { $0.cacheOff = true }, .responseOptionsOnPassthrough),
        (kept { $0.cacheOff = true; $0.forcedStatus = 503 }, .responseOptionsOnPassthrough),
        (kept { $0.keepResponseAddresses = true }, .responseOptionsOnPassthrough),
        (kept { $0.keepResponseAddresses = true; $0.forcedStatus = 503 }, .responseOptionsOnPassthrough),
        (kept { $0.delayMilliseconds = 0 }, .delayOutOfRange),
        (kept { $0.delayMilliseconds = RuleBook.delayLimitMilliseconds + 1 }, .delayOutOfRange),
        (kept { $0.forcedStatus = 302 }, .forcedStatusNotAllowed),
        (kept { $0.forcedStatus = 401 }, .forcedStatusNeedsHeader("WWW-Authenticate")),
        (kept { $0.forcedBody = "down" }, .forcedBody(.needsStatus)),
        (kept { $0.forcedStatus = 503; $0.forcedBody = "" }, .forcedBody(.empty)),
        (kept { $0.forcedStatus = 204; $0.forcedBody = "x" }, .forcedBody(.statusHasNoBody)),
        (kept { $0.forcedStatus = 503; $0.forcedBody = String(repeating: "a", count: RuleBook.forcedBodyLimit + 1) }, .forcedBody(.tooLarge)),
        (kept { $0.forcedStatus = 503; $0.replaceResponseBody = "x" }, .responseBody(.withForcedStatus)),
    ]

    @Test(arguments: refused.indices)
    func theseAreRefused(_ index: Int) {
        #expect(reasons([Self.refused[index].0]) == [Self.refused[index].1])
    }

    static let routing: [(Rule, Bool)] = [
        (kept(), false),
        (kept { $0.delayMilliseconds = 10 }, true),
        (kept { $0.forcedStatus = 503 }, true),
        (kept { $0.forcedStatus = 503; $0.forcedBody = "x" }, true),
        (kept { $0.forcedStatus = 503; $0.enabled = false }, false),
        (kept { $0.responseHeaders = [ResponseHeader(name: "X-A", value: "1")] }, true),
    ]

    // One list: the PAC file, the CONNECT judgment and the address test read it.
    @Test(arguments: routing.indices)
    func aPassthroughRuleIsRoutedOnlyWhileItDoesSomething(_ index: Int) throws {
        let (one, routed) = Self.routing[index]
        let rules = try book([one])
        #expect(rules.routes(host: "real.example.com") == routed)
        #expect(rules.routedHostPatterns.map(\.text) == (routed ? ["real.example.com"] : []))
        let pac = try rules.pac(proxyPort: 9000)
        if routed {
            guard case .script(let script) = pac else { return #expect(Bool(false), "no script") }
            #expect(script.contains("real.example.com"))
        } else {
            #expect(pac == .nothingToRoute)
        }
        #expect(rules.test(try request("https://real.example.com/"), method: .GET).routed == routed)
    }

    @Test func theDecisionKeepsTheRequestsOwnAddressAndCarriesTheDirectAnswer() throws {
        let rules = try book([Self.kept { $0.forcedStatus = 503; $0.forcedBody = "down"; $0.delayMilliseconds = 20 }])
        let url = try request("https://real.example.com/a?b=1")
        guard case .passthrough(let taken) = rules.decide(url, method: "GET", headers: []) else { return #expect(Bool(false), "not taken") }
        #expect(taken.destination == Destination(scheme: .https, host: "real.example.com", port: 443, path: "/a", query: "b=1"))
        #expect(taken.delayMilliseconds == 20)
        #expect(taken.answer(method: "GET", requestHeaders: []) == .forced(status: 503, body: "down"))
        let report = rules.test(url, method: .GET)
        #expect(report.sentTo == nil && report.sentRequest == nil && report.verdict == .taken)
    }

    @Test func thePreflightOrderIsTheForwardRules() throws {
        let asked = [HTTPHeaderField(name: "Access-Control-Request-Method", value: "PUT")]
        let page = asked + [HTTPHeaderField(name: "Origin", value: "https://real.example.com")]
        let url = try request("https://real.example.com/a")
        for cors in [true, false] {
            let rules = try book([Self.kept { $0.forcedStatus = 503; $0.cors = cors }])
            guard case .passthrough(let taken) = rules.decide(url, method: "OPTIONS", headers: page) else { return #expect(Bool(false), "not taken") }
            if case .preflight = taken.answer(method: "OPTIONS", requestHeaders: page) {
                #expect(cors)
            } else {
                #expect(!cors && taken.answer(method: "OPTIONS", requestHeaders: page) == .forced(status: 503, body: nil))
            }
            #expect(taken.answer(method: "OPTIONS", requestHeaders: asked) == .forced(status: 503, body: nil))
        }
    }
}

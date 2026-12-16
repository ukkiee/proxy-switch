import Foundation
import Testing
@testable import ProxySwitchCore

/// `delayMilliseconds` and `forcedStatus` as stored, checked and decided.
/// The allowed statuses follow RFC 9110 section 15: an answer with no body
/// and no header the engine makes up is whole only for a final status that
/// needs neither a Location, a Content-Range, nor a header a rule may not set.
@Suite struct DelayStatusTests {
    func forward(_ change: (inout Rule) -> Void = { _ in }) -> Rule {
        var one = patternRule("a", "app.example.com", .local(port: 3000))
        change(&one)
        return one
    }

    @Test func neitherFieldIsWrittenUnlessSetAndBothReadBack() throws {
        let plain = forward()
        let set = forward {
            $0.delayMilliseconds = 1500
            $0.forcedStatus = 503
        }
        let text = String(decoding: ConfigFile(rules: [plain]).encoded(), as: UTF8.self)
        #expect(!text.contains("delayMilliseconds") && !text.contains("forcedStatus"))
        let back = try ConfigFile.parse(ConfigFile(rules: [plain, set]).encoded())
        #expect(back.rules == [plain, set])
        let object = try #require(try JSONSerialization.jsonObject(with: ConfigFile(rules: [set]).encoded()) as? [String: Any])
        let rule = try #require((object["rules"] as? [[String: Any]])?.first)
        #expect(rule["delayMilliseconds"] as? Int == 1500)
        #expect(rule["forcedStatus"] as? Int == 503)
    }

    @Test func aStatusThatIsNotANumberDoesNotRead() throws {
        let text = #"{"version":1,"rules":[{"id":"a","enabled":true,"match":{"kind":"pattern","pattern":"app.example.com"},"#
            + #""target":{"kind":"local","port":3000},"forcedStatus":"503"}]}"#
        #expect(throws: ConfigFileError.wrongType(at: "rules[0].forcedStatus")) { try ConfigFile.parse(Data(text.utf8)) }
    }

    // One minute, the limit docs/design.md gives.
    @Test(arguments: [(1, true), (60_000, true), (0, false), (-5, false), (60_001, false)])
    func theDelayIsFromOneMillisecondToAMinute(_ delay: Int, _ allowed: Bool) {
        #expect(reasons([forward { $0.delayMilliseconds = delay }]) == (allowed ? [] : [.delayOutOfRange]))
    }

    @Test(arguments: [200, 201, 204, 205, 299, 400, 403, 404, 408, 418, 429, 500, 502, 503, 504, 599])
    func aFinalStatusThatNeedsNoBodyOrExtraHeaderCanBeForced(_ status: Int) {
        #expect(reasons([forward { $0.forcedStatus = status }]) == [])
    }

    // 1xx interim, 206 needs Content-Range, 3xx needs Location (304 a cached
    // response), 407 Proxy-Authenticate, 426 Upgrade; the rest are no status.
    @Test(arguments: [0, 99, 100, 101, 103, 199, 206, 300, 301, 302, 303, 304, 307, 308, 399, 407, 426, 600, 999])
    func anyOtherStatusIsRefused(_ status: Int) {
        #expect(reasons([forward { $0.forcedStatus = status }]) == [.forcedStatusNotAllowed])
    }

    // RFC 9110 15.5.2 and 15.5.6: a 401 MUST carry WWW-Authenticate, a 405 MUST carry Allow.
    @Test func a401Or405NeedsTheHeaderTheStandardRequires() {
        #expect(reasons([forward { $0.forcedStatus = 401 }]) == [.forcedStatusNeedsHeader("WWW-Authenticate")])
        #expect(reasons([forward { $0.forcedStatus = 405 }]) == [.forcedStatusNeedsHeader("Allow")])
        #expect(reasons([forward {
            $0.forcedStatus = 401
            $0.responseHeaders = [ResponseHeader(name: "www-authenticate", value: "Bearer")]
        }]) == [])
        #expect(reasons([forward {
            $0.forcedStatus = 405
            $0.responseHeaders = [ResponseHeader(name: "Allow", value: "GET")]
        }]) == [])
    }

    @Test func aPassthroughRuleTakesNeither() {
        var delayed = patternRule("p", "app.example.com", .passthrough)
        delayed.delayMilliseconds = 100
        var forced = patternRule("p", "app.example.com", .passthrough)
        forced.forcedStatus = 503
        #expect(reasons([delayed]) == [.responseOptionsOnPassthrough])
        #expect(reasons([forced]) == [.responseOptionsOnPassthrough])
    }

    @Test func aForwardCarriesBoth() throws {
        let decided = try forwarding(try book([forward {
            $0.delayMilliseconds = 250
            $0.forcedStatus = 503
        }]).decide(try request("https://app.example.com/x"), method: "GET", headers: []))
        #expect(decided.delayMilliseconds == 250)
        #expect(decided.forcedStatus == 503)
        let plain = try forwarding(try book([forward()]).decide(try request("https://app.example.com/x"), method: "GET", headers: []))
        #expect(plain.delayMilliseconds == nil && plain.forcedStatus == nil)
    }

    func answer(_ rule: Rule, status: Int, origin: String? = nil) throws -> [HTTPHeaderField] {
        let decided = try forwarding(try book([rule]).decide(try request("https://app.example.com/x"), method: "GET", headers: []))
        let headers = origin.map { [HTTPHeaderField(name: "Origin", value: $0)] } ?? []
        return decided.response.forcedAnswer(status: status, requestHeaders: headers)
    }

    func values(_ name: String, _ fields: [HTTPHeaderField]) -> [String] {
        fields.filter { $0.name.lowercased() == name.lowercased() }.map(\.value)
    }

    // RFC 9110 8.6: no Content-Length on a 204; any other bodiless answer says 0.
    @Test func theForcedAnswerFramesNoBodyAndIsNotKept() throws {
        let noContent = try answer(forward(), status: 204)
        #expect(values("Content-Length", noContent).isEmpty)
        #expect(values("Cache-Control", noContent) == ["no-store"])
        let unavailable = try answer(forward(), status: 503)
        #expect(values("Content-Length", unavailable) == ["0"])
        #expect(values("Cache-Control", unavailable) == ["no-store"])
    }

    @Test func theRulesResponseOptionsApplyToTheForcedAnswer() throws {
        let corsRule = forward { $0.cors = true }
        let readable = try answer(corsRule, status: 503, origin: "https://app.example.com")
        #expect(values("Access-Control-Allow-Origin", readable) == ["https://app.example.com"])
        #expect(values("Access-Control-Allow-Credentials", readable) == ["true"])
        #expect(try values("Access-Control-Allow-Origin", answer(corsRule, status: 503, origin: "https://elsewhere.example.org")).isEmpty)

        let challenged = try answer(forward {
            $0.forcedStatus = 401
            $0.responseHeaders = [ResponseHeader(name: "WWW-Authenticate", value: "Bearer"), ResponseHeader(name: "Cache-Control", value: "max-age=5")]
        }, status: 401)
        #expect(values("WWW-Authenticate", challenged) == ["Bearer"])
        #expect(values("Cache-Control", challenged) == ["max-age=5"])
    }

    @Test func aRuleThatDiffersOnlyInDelayOrStatusIsAConflict() throws {
        let current = forward()
        for incoming in [forward { $0.delayMilliseconds = 100 }, forward { $0.forcedStatus = 503 }] {
            let plan = try ImportPlan.make(importing: RuleExport.export([incoming], headerValues: .include), into: [current], mode: .append) { "new" }
            #expect(plan.conflicts.map(\.reason) == [.sameMatchDifferentRule])
            let again = try ImportPlan.make(importing: RuleExport.export([incoming], headerValues: .include), into: [incoming], mode: .append) { "new" }
            #expect(again.duplicates.count == 1)
        }
        let scope = RuleScope(forward {
            $0.delayMilliseconds = 100
            $0.forcedStatus = 503
        })
        #expect(scope.delayMilliseconds == 100 && scope.forcedStatus == 503)
    }
}

import Foundation
import Testing
@testable import ProxySwitchCore

/// `forcedBody` as stored, checked and put into the forced answer's head.
@Suite struct ForcedBodyTests {
    func forward(_ change: (inout Rule) -> Void = { _ in }) -> Rule {
        var one = patternRule("a", "app.example.com", .local(port: 3000))
        change(&one)
        return one
    }

    func answering(_ status: Int, _ body: String?, headers: [ResponseHeader] = []) -> Rule {
        forward {
            $0.forcedStatus = status
            $0.forcedBody = body
            $0.responseHeaders = headers
        }
    }

    @Test func theFieldIsWrittenOnlyWhenSetAndReadsBack() throws {
        let plain = answering(503, nil)
        let bodied = answering(503, #"{"error":"down"}"#)
        #expect(!String(decoding: ConfigFile(rules: [plain]).encoded(), as: UTF8.self).contains("forcedBody"))
        #expect(try ConfigFile.parse(ConfigFile(rules: [plain, bodied]).encoded()).rules == [plain, bodied])
        let object = try #require(try JSONSerialization.jsonObject(with: ConfigFile(rules: [bodied]).encoded()) as? [String: Any])
        #expect((object["rules"] as? [[String: Any]])?.first?["forcedBody"] as? String == #"{"error":"down"}"#)
    }

    @Test func aBodyNeedsAStatusThatMayCarryOne() {
        #expect(reasons([forward { $0.forcedBody = "down" }]) == [.forcedBody(.needsStatus)])
        #expect(reasons([answering(503, "")]) == [.forcedBody(.empty)])
        // RFC 9110 15.3.5 and 15.3.6: no content in a 204 or a 205.
        #expect(reasons([answering(204, "x")]) == [.forcedBody(.statusHasNoBody)])
        #expect(reasons([answering(205, "x")]) == [.forcedBody(.statusHasNoBody)])
        var passthrough = patternRule("p", "app.example.com", .passthrough)
        passthrough.forcedBody = "x"
        #expect(reasons([passthrough]).contains(.responseOptionsOnPassthrough))
    }

    // The limit counts UTF-8 bytes, what the settings file and the wire carry, not characters.
    @Test func theLimitIsInUTF8Bytes() {
        let limit = RuleBook.forcedBodyLimit
        #expect(reasons([answering(200, String(repeating: "a", count: limit))]) == [])
        #expect(reasons([answering(200, String(repeating: "a", count: limit + 1))]) == [.forcedBody(.tooLarge)])
        let wide = String(repeating: "가", count: limit / 3 + 1)
        #expect(wide.count < limit)
        #expect(reasons([answering(200, wide)]) == [.forcedBody(.tooLarge)])
    }

    func head(_ rule: Rule) throws -> [HTTPHeaderField] {
        let decided = try forwarding(try book([rule]).decide(try request("https://app.example.com/x"), method: "GET", headers: []))
        #expect(decided.forcedBody == rule.forcedBody)
        return decided.response.forcedAnswer(status: try #require(decided.forcedStatus), body: decided.forcedBody, requestHeaders: [])
    }

    func values(_ name: String, _ fields: [HTTPHeaderField]) -> [String] {
        fields.filter { $0.name.lowercased() == name.lowercased() }.map(\.value)
    }

    @Test(arguments: [
        (#"{"error":"down"}"#, "application/json"),
        (" [1, 2]\n", "application/json"),
        ("42", "text/plain; charset=utf-8"),
        (#""quoted""#, "text/plain; charset=utf-8"),
        ("서버 점검 중", "text/plain; charset=utf-8"),
        (#"{"broken": "#, "text/plain; charset=utf-8"),
    ])
    func withoutAContentTypeRuleTheBodyPicksOne(_ body: String, _ type: String) throws {
        let fields = try head(answering(503, body))
        #expect(values("Content-Type", fields) == [type])
        #expect(values("Content-Length", fields) == [String(body.utf8.count)])
    }

    @Test func theRulesOwnContentTypeWins() throws {
        let fields = try head(answering(200, "<p>hi</p>", headers: [ResponseHeader(name: "content-type", value: "text/html; charset=utf-8")]))
        #expect(values("Content-Type", fields) == ["text/html; charset=utf-8"])
        #expect(values("Content-Length", fields) == ["9"])
    }

    @Test func aRuleThatDiffersOnlyInItsBodyIsAConflict() throws {
        let current = answering(503, "one")
        for incoming in [answering(503, "two"), answering(503, nil)] {
            let plan = try ImportPlan.make(importing: RuleExport.export([incoming], headerValues: .include), into: [current], mode: .append) { "new" }
            #expect(plan.conflicts.map(\.reason) == [.sameMatchDifferentRule])
        }
        let again = try ImportPlan.make(importing: RuleExport.export([current], headerValues: .include), into: [current], mode: .append) { "new" }
        #expect(again.duplicates.count == 1)
        #expect(RuleScope(answering(503, "가나")).forcedBodyBytes == 6)
        #expect(RuleScope(answering(503, nil)).forcedBodyBytes == nil)
    }
}

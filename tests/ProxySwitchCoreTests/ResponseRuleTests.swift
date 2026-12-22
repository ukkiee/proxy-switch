import Foundation
import Testing
@testable import ProxySwitchCore

/// The three response settings as stored, checked and compared on import.
@Suite struct ResponseRuleTests {
    let fine = patternRule("a", "a.test", .local(port: 3000))

    func with(_ change: (inout Rule) -> Void) -> Rule {
        var rule = fine
        change(&rule)
        return rule
    }

    func header(_ name: String, _ value: String = "1") -> ResponseHeader {
        ResponseHeader(name: name, value: value)
    }

    @Test func aFileWithoutTheNewFieldsReadsWithAllOff() throws {
        let file = #"{"version": 1, "rules": [{"id": "a", "enabled": true, "match": {"kind": "pattern", "pattern": "a.test"}, "target": {"kind": "local", "port": 3000}}]}"#
        let rule = try #require(try ConfigFile.parse(Data(file.utf8)).rules.first)
        #expect(!rule.cors)
        #expect(!rule.cacheOff)
        #expect(rule.responseHeaders.isEmpty)
    }

    @Test func theNewFieldsAreWrittenOnlyWhenSetAndReadBack() throws {
        let set = with {
            $0.cors = true
            $0.cacheOff = true
            $0.responseHeaders = [header("X-Served-By", "dev")]
        }
        let data = ConfigFile(rules: [fine, set]).encoded()
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["version"] as? Int == 1)
        let rules = try #require(object["rules"] as? [[String: Any]])
        #expect(Set(rules[0].keys) == ["id", "enabled", "source", "match", "target", "keepHost", "rewriteOrigin", "headers"])
        #expect(rules[1]["cors"] as? Bool == true)
        #expect(rules[1]["cacheOff"] as? Bool == true)
        #expect(rules[1]["responseHeaders"] as? [[String: String]] == [["name": "X-Served-By", "value": "dev"]])
        #expect(try ConfigFile.parse(data).rules == [fine, set])
    }

    @Test func aResponseHeaderMustCarryItsValue() {
        let file = #"{"version": 1, "rules": [{"id": "a", "enabled": true, "match": {"kind": "pattern", "pattern": "a.test"}, "target": {"kind": "local", "port": 3000}, "responseHeaders": [{"name": "X-A"}]}]}"#
        #expect(throws: ConfigFileError.missingField(at: "rules[0].responseHeaders[0].value")) { try ConfigFile.parse(Data(file.utf8)) }
    }

    @Test(arguments: ["Content-Length", "transfer-encoding", "Connection", "Content-Encoding", "Set-Cookie", "Location",
                      "Access-Control-Allow-Origin", "access-control-max-age", "Access-Control-Expose-Headers"])
    func headersTheEngineOrCORSOwnAreRefused(name: String) {
        #expect(reasons([with { $0.responseHeaders = [header(name)] }]) == [.responseHeader(name, .forbidden)])
    }

    @Test func namesAndValuesAreCheckedLikeRequestHeaders() {
        #expect(reasons([with { $0.responseHeaders = [header("X Bad")] }]) == [.responseHeader("X Bad", .nameInvalid)])
        #expect(reasons([with { $0.responseHeaders = [header("X-A"), header("x-a")] }]) == [.responseHeader("x-a", .duplicate)])
        #expect(reasons([with { $0.responseHeaders = [header("X-A", "1\r\nSet-Cookie: a=1")] }]) == [.responseHeader("X-A", .valueInvalid)])
        #expect(reasons([with { $0.responseHeaders = [header("Cache-Control", "no-cache"), header("X-Frame-Options", "DENY")] }]) == [])
    }

    @Test func countAndValueLengthStopAtTheirLimits() {
        let most = (1...RuleBook.responseHeaderLimit).map { header("X-\($0)") }
        #expect(reasons([with { $0.responseHeaders = most }]) == [])
        #expect(reasons([with { $0.responseHeaders = most + [header("X-Extra")] }]) == [.responseHeadersTooMany])
        let longest = String(repeating: "a", count: RuleBook.responseHeaderValueLimit)
        #expect(reasons([with { $0.responseHeaders = [header("X-A", longest)] }]) == [])
        #expect(reasons([with { $0.responseHeaders = [header("X-A", longest + "a")] }]) == [.responseHeader("X-A", .valueTooLong)])
        // Bytes, not characters: 1366 Hangul syllables are 4098 bytes.
        #expect(reasons([with { $0.responseHeaders = [header("X-A", String(repeating: "가", count: 1366))] }]) == [.responseHeader("X-A", .valueTooLong)])
    }

    @Test(arguments: ["Cache-Control", "ETag", "last-modified", "Expires"])
    func cacheOffRefusesAHeaderItWouldFightOver(name: String) {
        #expect(reasons([with { $0.cacheOff = true; $0.responseHeaders = [header(name)] }]) == [.responseHeader(name, .overridesCacheOff)])
        #expect(reasons([with { $0.responseHeaders = [header(name)] }]) == [])
    }

    /// CORS and cache off would open or change a real server's answer for
    /// other origins; response headers change only what this browser reads.
    @Test func aPassthroughRuleCarriesResponseHeadersAlone() {
        let passthrough = patternRule("p", "a.test", .passthrough)
        for change in [{ (rule: inout Rule) in rule.cors = true }, { $0.cacheOff = true }] {
            var rule = passthrough
            change(&rule)
            #expect(reasons([rule]) == [.responseOptionsOnPassthrough])
        }
        var headed = passthrough
        headed.responseHeaders = [ResponseHeader(name: "X-A", value: "1")]
        #expect(reasons([headed]) == [])
        #expect(reasons([passthrough]) == [])
    }

    func importing(_ incoming: Rule, into current: Rule) throws -> ImportPlan {
        try ImportPlan.make(importing: RuleExport.export([incoming], headerValues: .include), into: [current], mode: .append) { "new" }
    }

    @Test func aRuleThatDiffersOnlyInAResponseSettingIsAConflict() throws {
        let differing: [Rule] = [with { $0.cors = true }, with { $0.cacheOff = true }, with { $0.responseHeaders = [header("X-A")] }]
        for incoming in differing {
            #expect(try importing(incoming, into: fine).conflicts.map(\.reason) == [.sameMatchDifferentRule])
            #expect(try importing(incoming, into: incoming).duplicates.count == 1)
        }
        let valued = with { $0.responseHeaders = [header("X-A", "1")] }
        #expect(try importing(with { $0.responseHeaders = [header("x-a", "1")] }, into: valued).duplicates.count == 1)
        #expect(try importing(with { $0.responseHeaders = [header("X-A", "2")] }, into: valued).conflicts.count == 1)
    }

    @Test func anExportWithoutHeaderValuesKeepsResponseHeaderValues() throws {
        let rule = with {
            $0.headers = [HeaderSetting(name: "Authorization", value: "Bearer s3cret")]
            $0.responseHeaders = [header("X-Served-By", "dev")]
        }
        let back = try #require(try ConfigFile.parse(RuleExport.export([rule], headerValues: .omit)).rules.first)
        #expect(back.headers == [HeaderSetting(name: "Authorization", value: nil)])
        #expect(back.responseHeaders == [header("X-Served-By", "dev")])
    }

    @Test func theScopeNamesEverySetting() {
        let scope = RuleScope(with { $0.cors = true; $0.cacheOff = true; $0.responseHeaders = [header("X-Served-By", "dev")] })
        #expect(scope.cors)
        #expect(scope.cacheOff)
        #expect(scope.responseHeaderNames == ["X-Served-By"])
    }
}

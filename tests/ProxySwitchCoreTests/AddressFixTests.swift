import Foundation
import Testing
@testable import ProxySwitchCore

/// Location and Set-Cookie on a forward rule's response. Expected cookies
/// follow RFC 6265bis-21: 5.6 for how a line reads, 5.1.3 for domain-match,
/// 5.7 for what the browser drops (Domain not matching, SameSite=None or a
/// "__Secure-"/"__Host-" name without Secure, "__Host-" with Domain), and
/// MDN for Partitioned needing Secure. Expected Locations follow the
/// design's table: only the target's own origin goes back to the request's.
@Suite struct AddressFixTests {
    let app = patternRule("app", "app.example.com", .local(port: 3000))

    func head(_ rules: [Rule], _ url: String, _ lines: [(String, String)]) throws -> [HTTPHeaderField] {
        let rules = try book(rules)
        let forward = try forwarding(rules.decide(try request(url), method: "GET", headers: []))
        return rules.responseHead(lines.map { HTTPHeaderField(name: $0.0, value: $0.1) }, status: 200, plan: forward.response, requestHeaders: []).headers
    }

    func location(_ value: String, rules: [Rule]? = nil, url: String = "https://app.example.com/start") throws -> String? {
        try head(rules ?? [app], url, [("Location", value)]).first { $0.name == "Location" }?.value
    }

    func cookie(_ value: String, url: String = "https://app.example.com/") throws -> String? {
        try head([app], url, [("Set-Cookie", value)]).first { $0.name == "Set-Cookie" }?.value
    }

    @Test(arguments: [
        ("http://localhost:3000/login?next=%2Fhome#top", "https://app.example.com/login?next=%2Fhome#top"),
        ("http://127.0.0.1:3000/login", "https://app.example.com/login"),
        ("http://[::1]:3000/login", "https://app.example.com/login"),
        ("HTTP://LOCALHOST:3000/a", "https://app.example.com/a"),
        ("http://localhost:3000", "https://app.example.com/"),
        // The dev server kept the browser's Host and built an http URL from it.
        ("http://app.example.com/x", "https://app.example.com/x"),
    ])
    func aLocationNamingTheTargetGoesBackToTheSite(sent: String, expected: String) throws {
        #expect(try location(sent) == expected)
    }

    @Test(arguments: [
        "http://localhost:3001/login", "https://localhost:3000/login", "https://idp.example.com/authorize?redirect_uri=http://localhost:3000/cb",
        "login", "/login", "//localhost:3000/x", "http://user@localhost:3000/x", "https://app.example.com/already",
    ])
    func everyOtherLocationStaysAsSent(sent: String) throws {
        #expect(try location(sent) == sent)
    }

    @Test func anHttpPageKeepsAnHttpLocationToItself() throws {
        #expect(try location("http://app.example.com/x", url: "http://app.example.com/") == "http://app.example.com/x")
        #expect(try location("http://localhost:3000/x", url: "http://app.example.com/") == "http://app.example.com/x")
    }

    @Test func aRemoteTargetsOwnOriginGoesBackToo() throws {
        let api = patternRule("api", "api.example.com", .remote("https://staging.example.com"))
        #expect(try location("https://staging.example.com/v1/next", rules: [api], url: "https://api.example.com/v1") == "https://api.example.com/v1/next")
        // Only a localhost target is reached on the loopback addresses.
        #expect(try location("https://127.0.0.1/v1/next", rules: [api], url: "https://api.example.com/v1") == "https://127.0.0.1/v1/next")
    }

    @Test func aStrippedPrefixIsPutBack() throws {
        let admin = patternRule("admin", "app.example.com/admin", .local(port: 3000), stripPath: true)
        let url = "https://app.example.com/admin/users"
        #expect(try location("/login?x=1", rules: [admin], url: url) == "/admin/login?x=1")
        #expect(try location("http://localhost:3000/login", rules: [admin], url: url) == "https://app.example.com/admin/login")
        #expect(try location("/", rules: [admin], url: url) == "/admin/")
        #expect(try location("//localhost:3000/x", rules: [admin], url: url) == "//localhost:3000/x")
    }

    @Test func aPrefixNotTakenOffThisRequestIsNotAdded() throws {
        let api = Rule(id: "api", match: .regex(#"https://api\.example\.com/.*"#, hosts: ["api.example.com"], stripPrefix: "/v1"), target: .local(port: 8080))
        #expect(try location("/login", rules: [api], url: "https://api.example.com/v2/items") == "/login")
        #expect(try location("http://localhost:8080/login", rules: [api], url: "https://api.example.com/v2/items") == "https://api.example.com/login")
        #expect(try location("/login", rules: [api], url: "https://api.example.com/v1/items") == "/v1/login")
    }

    // Rewritten, these would leave the rule: the first for the real server,
    // the second for another rule. The target's own address is the lesser harm.
    @Test func aLocationThatWouldNotComeBackToTheSameRuleStays() throws {
        let part = patternRule("part", "app.example.com/app", .local(port: 3000))
        let url = "https://app.example.com/app/home"
        #expect(try location("http://localhost:3000/login", rules: [part], url: url) == "http://localhost:3000/login")
        #expect(try location("http://localhost:3000/app/next", rules: [part], url: url) == "https://app.example.com/app/next")

        let api = patternRule("api", "app.example.com/api", .local(port: 8080))
        #expect(try location("http://localhost:3000/api/x", rules: [api, app], url: "https://app.example.com/page") == "http://localhost:3000/api/x")
        #expect(try location("http://localhost:3000/page2", rules: [api, app], url: "https://app.example.com/page") == "https://app.example.com/page2")
    }

    @Test(arguments: [
        ("sid=1; Domain=localhost; Path=/; HttpOnly", "sid=1; Path=/; HttpOnly"),
        ("sid=1; Domain=ample.com", "sid=1"),
        ("sid=1; Domain=app.example.com.evil.test", "sid=1"),
        // The last non-empty Domain is the one the browser uses (5.6.3, 5.7).
        ("a=1; Domain=example.com; Domain=localhost", "a=1"),
        ("a=1; Domain=localhost; Domain=", "a=1"),
        ("a=1; Expires=Wed, 21 Oct 2026 07:28:00 GMT; Domain=localhost", "a=1; Expires=Wed, 21 Oct 2026 07:28:00 GMT"),
        ("__Host-sid=1; Domain=app.example.com; Path=/; Secure", "__Host-sid=1; Path=/; Secure"),
        ("a=1; SameSite=None", "a=1; SameSite=None; Secure"),
        ("a=1; samesite=none", "a=1; samesite=none; Secure"),
        ("__Secure-a=1", "__Secure-a=1; Secure"),
        ("__secure-a=1; Path=/", "__secure-a=1; Path=/; Secure"),
        ("__Host-a=1; Path=/", "__Host-a=1; Path=/; Secure"),
        ("a=1; Partitioned", "a=1; Partitioned; Secure"),
        ("a=1; Domain=localhost; SameSite=None", "a=1; SameSite=None; Secure"),
    ])
    func aCookieTheBrowserWouldDropIsFixedNarrowly(sent: String, expected: String) throws {
        #expect(try cookie(sent) == expected)
    }

    @Test(arguments: [
        "sid=1; Domain=.app.example.com", "sid=1; Domain=example.com", "sid=1; domain=EXAMPLE.COM", "sid=1; Domain=app.example.com",
        "a=1; Domain=localhost; Domain=example.com", "a=1; SameSite=Lax", "a=1; SameSite=None; SameSite=Lax", "a=1; SameSite=None; secure",
        "a=1;Path=/;  HttpOnly", "a=b=c; Path=/", "plain",
    ])
    func aCookieTheBrowserKeepsPassesByteForByte(sent: String) throws {
        #expect(try cookie(sent) == sent)
    }

    @Test func overHttpSecureIsNeverAdded() throws {
        let url = "http://app.example.com/"
        #expect(try cookie("a=1; SameSite=None", url: url) == "a=1; SameSite=None")
        #expect(try cookie("__Secure-a=1", url: url) == "__Secure-a=1")
        #expect(try cookie("a=1; Domain=localhost", url: url) == "a=1")
    }

    @Test func eachSetCookieLineStaysItsOwnLine() throws {
        let out = try head([app], "https://app.example.com/", [
            ("Set-Cookie", "a=1; Domain=localhost"), ("Content-Type", "text/html"), ("set-cookie", "b=2, c=3; Expires=Wed, 21 Oct 2026 07:28:00 GMT"),
        ])
        #expect(out.map(\.name) == ["Set-Cookie", "Content-Type", "set-cookie"])
        #expect(out.map(\.value) == ["a=1", "text/html", "b=2, c=3; Expires=Wed, 21 Oct 2026 07:28:00 GMT"])
    }

    @Test func aRuleThatKeepsAddressesChangesNeither() throws {
        var kept = app
        kept.keepResponseAddresses = true
        let rules = try book([kept])
        let forward = try forwarding(rules.decide(try request("https://app.example.com/"), method: "GET", headers: []))
        #expect(forward.response.addresses == nil)
        #expect(forward.response.changesNothing)
        let lines = [HTTPHeaderField(name: "Location", value: "http://localhost:3000/login"),
                     HTTPHeaderField(name: "Set-Cookie", value: "a=1; Domain=localhost; SameSite=None")]
        #expect(rules.responseHead(lines, status: 302, plan: forward.response, requestHeaders: []).headers == lines)
    }
}

/// `keepResponseAddresses` as stored, checked and compared on import.
@Suite struct KeepResponseAddressesRuleTests {
    let fine = patternRule("a", "a.test", .local(port: 3000))

    @Test func aFileWithoutTheFieldFixesAddresses() throws {
        let file = #"{"version": 1, "rules": [{"id": "a", "enabled": true, "match": {"kind": "pattern", "pattern": "a.test"}, "target": {"kind": "local", "port": 3000}}]}"#
        let rule = try #require(try ConfigFile.parse(Data(file.utf8)).rules.first)
        #expect(!rule.keepResponseAddresses)
    }

    @Test func theFieldIsWrittenOnlyWhenSet() throws {
        var kept = fine
        kept.keepResponseAddresses = true
        let data = ConfigFile(rules: [fine, kept]).encoded()
        let rules = try #require((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["rules"] as? [[String: Any]])
        #expect(rules[0]["keepResponseAddresses"] == nil)
        #expect(rules[1]["keepResponseAddresses"] as? Bool == true)
        #expect(try ConfigFile.parse(data).rules == [fine, kept])
    }

    @Test func aPassthroughRuleCannotKeepAddresses() {
        var passthrough = patternRule("p", "a.test", .passthrough)
        passthrough.keepResponseAddresses = true
        #expect(reasons([passthrough]) == [.responseOptionsOnPassthrough])
    }

    @Test func aRuleThatDiffersOnlyInKeepingAddressesIsAConflict() throws {
        var kept = fine
        kept.keepResponseAddresses = true
        let plan = try ImportPlan.make(importing: RuleExport.export([kept], headerValues: .include), into: [fine], mode: .append) { "new" }
        #expect(plan.conflicts.map(\.reason) == [.sameMatchDifferentRule])
        let same = try ImportPlan.make(importing: RuleExport.export([kept], headerValues: .include), into: [kept], mode: .append) { "new" }
        #expect(same.duplicates.count == 1)
        #expect(RuleScope(kept).keepResponseAddresses)
        #expect(!RuleScope(fine).keepResponseAddresses)
    }
}

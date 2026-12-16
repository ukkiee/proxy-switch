import Testing
@testable import ProxySwitchCore

@Suite struct RegexRuleTests {
    func regexRule(_ source: String, hosts: [String] = ["example.com"], stripPrefix: String? = nil) -> Rule {
        Rule(id: "r", match: .regex(source, hosts: hosts, stripPrefix: stripPrefix), target: .local(port: 3000))
    }

    /// Forwarded by this rule is a match and no match is a miss; anything
    /// else (undecidable, another rule) fails the test rather than counting.
    func matches(_ source: String, _ url: String) throws -> Bool {
        let decision = try book([regexRule(source)]).decide(try request(url), method: "GET", headers: [])
        switch decision {
        case .forward(let forwarding) where forwarding.rule.id == "r": return true
        case .noMatch: return false
        default:
            Issue.record("neither forwarded by r nor missed: \(decision)")
            return false
        }
    }

    /// The sample app rule with the host dot and base boundary fixed.
    static let studio = #"^(?:http|ws)s?:\/\/acme\.test\/sample-app(?=\/|\?|$)(?:(?!\/login)(?!\/oauth)(?!\/_\/api).)*$"#

    @Test(arguments: [
        ("https://acme.test/sample-app", true),
        ("https://acme.test/sample-app/", true),
        ("https://acme.test/sample-app/page?x=1", true),
        ("wss://acme.test/sample-app/hmr", true),
        ("https://acme.test/sample-app/login", false),
        ("https://acme.test/sample-app/login-help", false),
        ("https://acme.test/sample-app/x?next=/login", false),
        ("https://acme.test/sample-app/_/api/v1", false),
        ("https://acme.test/sample-app-other", false),
        ("https://acme.test:8443/sample-app", false),
    ])
    func studioRegex(_ url: String, _ expected: Bool) throws {
        #expect(try matches(Self.studio, url) == expected)
    }

    static let backtracking = #"https://slow\.example\.com/(a|aa)+b"#

    // A pattern whose backtracking grows exponentially gives up within the
    // time budget instead of holding the engine's event loop.
    @Test func aBacktrackingRegexStopsWithinItsBudget() throws {
        let rules = try book([regexRule(Self.backtracking, hosts: ["slow.example.com"])])
        let url = try request("https://slow.example.com/" + String(repeating: "a", count: 38) + "c")
        let started = ContinuousClock.now
        let decision = rules.decide(url, method: "GET", headers: [])
        let elapsed = ContinuousClock.now - started
        if case .undecidable = decision {} else { Issue.record("expected undecidable, got \(decision)") }
        #expect(elapsed < .milliseconds(300), "took \(elapsed)")
    }

    // The longest URL a regex is run on, which never ends without the budget,
    // and the reason told apart from a URL over the limit.
    @Test func aBacktrackingRegexOnTheLongestURLIsStoppedAsTimedOut() throws {
        let rules = try book([regexRule(Self.backtracking, hosts: ["slow.example.com"])])
        let prefix = "https://slow.example.com/"
        let url = try request(prefix + String(repeating: "a", count: RuleBook.regexInputLimit - prefix.utf8.count - 1) + "c")
        #expect(url.matchText.utf8.count == RuleBook.regexInputLimit)
        let started = ContinuousClock.now
        #expect(rules.decide(url, method: "GET", headers: []) == .undecidable(RuleRef(index: 0, id: "r", name: nil), .timedOut))
        #expect(ContinuousClock.now - started < .milliseconds(300))
    }

    @Test func matchesTheWholeURLNotAPart() throws {
        #expect(try matches(#"https://example\.com/a"#, "https://example.com/a"))
        #expect(try !matches(#"https://example\.com/a"#, "https://example.com/a/b"))
        #expect(try !matches(#"example\.com"#, "https://example.com/"))
        // The longer branch counts: a first-match engine would stop at "a".
        #expect(try matches(#"https://example\.com/(a|ab)"#, "https://example.com/ab"))
    }

    @Test func matchTextDropsTheFragmentAndDefaultPort() throws {
        #expect(try request("https://Example.com:443/a?b=1#frag").matchText == "https://example.com/a?b=1")
        #expect(try request("https://example.com:8443/a").matchText == "https://example.com:8443/a")
        #expect(try request("http://example.com").matchText == "http://example.com/")
        #expect(try request("https://example.com/a?").matchText == "https://example.com/a?")
    }

    /// 8 KiB is the documented regex input limit; written out so the test
    /// does not move with the constant.
    static func longURL(bytes: Int) -> String {
        let base = "https://example.com/?q="
        return base + String(repeating: "a", count: bytes - base.utf8.count)
    }

    @Test func aURLOverTheLimitIsUndecidableNotAMiss() throws {
        let rules = try book([regexRule(#"https://example\.com/.*"#)])
        let atLimit = Self.longURL(bytes: 8192)
        #expect(atLimit.utf8.count == 8192)
        #expect(try forwarding(rules.decide(try request(atLimit), method: "GET", headers: [])).destination.port == 3000)
        let over = Self.longURL(bytes: 8193)
        #expect(rules.decide(try request(over), method: "GET", headers: []) == .undecidable(RuleRef(index: 0, id: "r", name: nil), .tooLong))
    }

    @Test func anUndecidableRegexStopsTheSearchWhileRulesAboveItStillDecide() throws {
        let rules = try book([
            patternRule("early", "example.com/early", .local(port: 1111)),
            regexRule(#"https://example\.com/.*"#),
            patternRule("late", "example.com", .local(port: 2222)),
        ])
        let early = "https://example.com/early?q=" + String(repeating: "a", count: 9000)
        #expect(try forwarding(rules.decide(try request(early), method: "GET", headers: [])).destination.port == 1111)
        #expect(rules.decide(try request(Self.longURL(bytes: 9000)), method: "GET", headers: []) == .undecidable(RuleRef(index: 1, id: "r", name: nil), .tooLong))
    }

    @Test func patternRulesAreNotBoundByTheRegexLimit() throws {
        let rules = try book([patternRule("p", "example.com", .local(port: 3000))])
        #expect(try forwarding(rules.decide(try request(Self.longURL(bytes: 20_000)), method: "GET", headers: [])).destination.port == 3000)
    }

    @Test func aRegexThatDoesNotCompileIsASaveTimeProblem() {
        #expect(reasons([regexRule("(")]) == [.regexDoesNotCompile])
        // Only compiles once wrapped; must still be refused.
        #expect(reasons([regexRule("a)|(b")]) == [.regexDoesNotCompile])
        #expect(throws: RuleProblems.self) { try book([regexRule("[")]) }
    }

    @Test func aRegexRuleNamesItsPACHosts() {
        #expect(reasons([regexRule("a", hosts: [])]) == [.regexHostsEmpty])
        #expect(reasons([regexRule("a", hosts: ["bad host"])]) == [.regexHost("bad host", .hostInvalid("bad host"))])
    }

    @Test func stripPrefixMustBeAPath() {
        #expect(reasons([regexRule("a", stripPrefix: "widget")]) == [.stripPrefixInvalid])
        #expect(reasons([regexRule("a", stripPrefix: "/widget/")]) == [.stripPrefixInvalid])
        #expect(reasons([regexRule("a", stripPrefix: "/")]) == [.stripPrefixInvalid])
        #expect(reasons([regexRule("a", stripPrefix: "/w?x")]) == [.stripPrefixInvalid])
        #expect(reasons([regexRule("a", stripPrefix: "/sample-app")]) == [])
    }

    @Test func stripPrefixTakesOffOnlyAtABoundary() throws {
        let rules = try book([regexRule(#"https://example\.com/.*"#, stripPrefix: "/sample-app")])
        let under = try forwarding(rules.decide(try request("https://example.com/sample-app/a?q=1"), method: "GET", headers: []))
        #expect(under.destination.path == "/a")
        #expect(under.destination.query == "q=1")
        let beside = try forwarding(rules.decide(try request("https://example.com/sample-app-x"), method: "GET", headers: []))
        #expect(beside.destination.path == "/sample-app-x")
    }
}

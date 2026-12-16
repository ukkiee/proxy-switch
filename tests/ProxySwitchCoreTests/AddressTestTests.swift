import Foundation
import Testing
@testable import ProxySwitchCore

/// The address test: `decide`'s own answer, the PAC answer for the host, and
/// why each other rule on the address did not take the request.
struct AddressTestTests {
    /// Top to bottom: an off rule, a POST-only rule and the one that takes a
    /// GET, all on one path, then a whole-site rule below them.
    let rules = [
        patternRule("off", "app.example.com/api", .local(port: 4000), enabled: false),
        Rule(id: "writes", match: .pattern("app.example.com/api", stripPath: false), target: .local(port: 5000), forcedStatus: 503, methods: [.POST]),
        patternRule("api", "app.example.com/api", .local(port: 3000), stripPath: true, name: "api"),
        patternRule("site", "app.example.com", .local(port: 3001)),
        patternRule("v1", "api.example.com/v1", .remote("https://staging.example.com")),
    ]

    @Test func takenNamesTheRuleTheAddressAfterStrippingAndEveryRulePassedOver() throws {
        let test = try book(rules).test(try request("https://app.example.com/api/users?id=1"), method: .GET)
        #expect(test.verdict == .taken)
        #expect(test.rule?.id == "api")
        #expect(test.sentTo == "http://localhost:3000/users?id=1")
        #expect(test.passedOver.map(\.rule.id) == ["off", "writes", "site"])
        #expect(test.passedOver.map(\.reason) == [.disabled, .method([.POST]), .hidden(by: try #require(test.rule))])
    }

    @Test func aPreflightIsJudgedByTheMethodItAsksAbout() throws {
        let test = try book(rules).test(try request("https://app.example.com/api/users"), method: .POST, preflight: true)
        #expect(test.decision == (try book(rules)).decide(try request("https://app.example.com/api/users"), method: "OPTIONS",
                                                            headers: [HTTPHeaderField(name: "Access-Control-Request-Method", value: "POST")]))
        #expect(test.rule?.id == "writes")
        // A forced answer: nothing is sent on.
        #expect(test.sentTo == nil)
        #expect(test.passedOver.map(\.reason).last == .hidden(by: try #require(test.rule)))
    }

    @Test func aRoutedHostWithNoMatchingRuleGoesToItsOwnAddress() throws {
        let test = try book(rules).test(try request("https://api.example.com/v2/items"), method: .GET)
        #expect(test.verdict == .noRule)
        #expect(test.routed)
        #expect(test.rule == nil)
        #expect(test.sentTo == "https://api.example.com/v2/items")
        #expect(test.passedOver.isEmpty)
    }

    @Test func aHostNoEnabledRuleNamesNeverReachesTheProxy() throws {
        let other = try book(rules).test(try request("https://other.example.com/"), method: .GET)
        #expect(other.verdict == .notRouted)
        #expect(!other.routed)
        // The rule that is off is the only one for this host: PAC leaves it out too.
        let offOnly = try book([patternRule("off", "app.example.com", .local(port: 4000), enabled: false)])
        let test = offOnly.test(try request("https://app.example.com/"), method: .GET)
        #expect(test.verdict == .notRouted)
        #expect(test.passedOver.map(\.reason) == [.disabled])
    }

    /// A regex matches a host its host list leaves out: `decide` would take
    /// it, but the browser never sends it to the proxy.
    @Test func aRegexMatchOnAHostOutsideItsHostListIsNotRouted() throws {
        let regex = Rule(id: "cdn", match: .regex(#"https://cdn\.example\.com/.*"#, hosts: ["static.example.com"], stripPrefix: nil),
                         target: .local(port: 3000))
        let test = try book([regex]).test(try request("https://cdn.example.com/a.js"), method: .GET)
        #expect(test.verdict == .notRouted)
        #expect(test.rule?.id == "cdn")
    }

    @Test func aRegexThatCannotRunIsUndecidableAndHidesTheRulesBelow() throws {
        let regex = Rule(id: "long", match: .regex(#"https://app\.example\.com/.*"#, hosts: ["app.example.com"], stripPrefix: nil),
                         target: .local(port: 3000))
        let below = patternRule("below", "app.example.com", .local(port: 3001))
        let url = try request("https://app.example.com/" + String(repeating: "a", count: RuleBook.regexInputLimit))
        let test = try book([regex, below]).test(url, method: .GET)
        #expect(test.verdict == .undecidable)
        #expect(test.sentTo == nil)
        #expect(test.passedOver.map(\.reason) == [.hidden(by: try #require(test.rule))])
    }

    @Test(arguments: [
        ("app.example.com/api", AddressInputError.noScheme),
        ("localhost:3000/api", .noScheme),
        ("ftp://app.example.com/", .schemeNotAllowed("ftp")),
        ("wss://app.example.com/socket", .schemeNotAllowed("wss")),
        ("https://", .invalid),
        ("https://user@app.example.com/", .invalid),
        ("https://app.example.com:70000/", .invalid),
    ])
    func addressesThatAreNotHTTPURLsAreRefused(_ text: String, _ error: AddressInputError) {
        #expect(AddressTest.parse(text) == .failure(error))
    }

    @Test func anAddressReadsAsTheEngineReadsARequest() throws {
        #expect(AddressTest.parse(" HTTPS://App.Example.com/a?b=1#top ") == .success(try request("https://app.example.com/a?b=1")))
    }
}

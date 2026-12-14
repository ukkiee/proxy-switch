import Testing
@testable import ProxySwitchCore

/// Finding 12: every place that reads a host gives the same ASCII form, so a
/// name in the PAC list is the name the engine compares. "xn--bcher-kva.test"
/// is the IDNA form of "bücher.test".
@Suite struct HostFormTests {
    static let ascii = "xn--bcher-kva.test"

    @Test func eachParserGivesTheSameASCIIHost() throws {
        #expect(RequestURL(string: "http://xn--bcher-kva.test/a")?.host == Self.ascii)
        #expect(RequestURL(string: "http://B%C3%BCcher.test/a")?.host == Self.ascii)
        #expect(try HostPattern(parsing: "Bücher.test").base == Self.ascii)
        #expect(try SimplePattern(parsing: "https://xn--bcher-kva.test/app").host.base == Self.ascii)
        #expect(webOrigin(of: "https://xn--bcher-kva.test") == "https://" + Self.ascii)
    }

    @Test func aHostWithNoASCIIFormIsRefusedForThatReason() {
        // A 64-character label is over the 63 a DNS label can hold, so IDNA
        // has no form for it.
        let long = String(repeating: "ü", count: 64) + ".test"
        #expect(throws: PatternError.hostHasNoASCIIForm(long)) { try HostPattern(parsing: long) }
        let rule = Rule(id: "p", match: .pattern(long, stripPath: false), target: .local(port: 3000))
        #expect(RuleBook.problems(in: ConfigFile(rules: [rule])).map(\.reason) == [.pattern(.hostHasNoASCIIForm(long))])
    }
}

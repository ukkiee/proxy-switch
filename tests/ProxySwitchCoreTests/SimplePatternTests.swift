import Testing
@testable import ProxySwitchCore

struct MatchCase: Sendable, CustomTestStringConvertible {
    let pattern: String
    let url: String
    let matches: Bool
    var testDescription: String { "\(pattern) ~ \(url) = \(matches)" }
    init(_ pattern: String, _ url: String, _ matches: Bool) {
        self.pattern = pattern
        self.url = url
        self.matches = matches
    }
}

@Suite struct SimplePatternTests {
    static let cases: [MatchCase] = [
        // Path prefix that keeps to segment boundaries, query included.
        MatchCase("*.example.com/app", "https://a.example.com/app", true),
        MatchCase("*.example.com/app", "https://a.example.com/app/", true),
        MatchCase("*.example.com/app", "https://a.example.com/app/x/y", true),
        MatchCase("*.example.com/app", "https://a.example.com/app?x=1", true),
        MatchCase("*.example.com/app", "https://a.example.com/app-other", false),
        MatchCase("*.example.com/app", "https://a.example.com/ap", false),
        MatchCase("*.example.com/app", "https://a.example.com/", false),
        MatchCase("*.example.com/app", "https://a.example.com/APP", false),
        // "*." is one or more labels, never the apex.
        MatchCase("*.example.com/app", "https://example.com/app", false),
        MatchCase("*.example.com/app", "https://b.a.example.com/app", true),
        MatchCase("*.example.com/app", "https://aexample.com/app", false),
        MatchCase("*.example.com/app", "https://a.example.com.evil.net/app", false),
        // No scheme: all four, each on its default port.
        MatchCase("*.example.com/app", "http://a.example.com/app", true),
        MatchCase("*.example.com/app", "ws://a.example.com/app", true),
        MatchCase("*.example.com/app", "wss://a.example.com/app/hmr", true),
        MatchCase("*.example.com/app", "https://a.example.com:8443/app", false),
        MatchCase("*.example.com/app", "http://a.example.com:443/app", false),
        // Host without case.
        MatchCase("*.example.com/app", "https://A.EXAMPLE.COM/app", true),
        MatchCase("Example.COM/App", "https://example.com/App", true),
        // No path: the whole host.
        MatchCase("example.com", "https://example.com/anything?q=1", true),
        MatchCase("example.com", "https://www.example.com/", false),
        // A written scheme and its WebSocket pair only.
        MatchCase("https://example.com/app", "https://example.com/app", true),
        MatchCase("https://example.com/app", "wss://example.com/app", true),
        MatchCase("https://example.com/app", "http://example.com/app", false),
        MatchCase("https://example.com/app", "ws://example.com/app", false),
        MatchCase("http://example.com", "ws://example.com/", true),
        MatchCase("http://example.com", "https://example.com/", false),
        MatchCase("wss://example.com", "https://example.com/", true),
        // A written port, on every scheme the pattern covers.
        MatchCase("dev.test:3000/x", "http://dev.test:3000/x", true),
        MatchCase("dev.test:3000/x", "https://dev.test:3000/x/y", true),
        MatchCase("dev.test:3000/x", "http://dev.test/x", false),
        // A trailing slash in the pattern is the same prefix.
        MatchCase("example.com/app/", "https://example.com/app", true),
        MatchCase("example.com/app/", "https://example.com/app-x", false),
    ]

    @Test(arguments: cases) func matches(_ example: MatchCase) throws {
        let pattern = try SimplePattern(parsing: example.pattern)
        #expect(pattern.matches(try request(example.url)) == example.matches)
    }

    @Test func spellingsOfOnePatternWriteBackTheSame() throws {
        #expect(try SimplePattern(parsing: "HTTPS://Example.com/app/").text == "https://example.com/app")
        #expect(try SimplePattern(parsing: "wss://x.com").text == "https://x.com")
        #expect(try SimplePattern(parsing: "ws://a.com").text == "http://a.com")
        #expect(try SimplePattern(parsing: "*.A.com:8080/p").text == "*.a.com:8080/p")
    }

    @Test(arguments: [
        ("", PatternError.empty),
        (" example.com", .surroundingWhitespace),
        ("ftp://example.com", .unsupportedScheme("ftp")),
        ("example.com/app?x=1", .queryNotAllowed),
        ("example.com/app#x", .fragmentNotAllowed),
        ("user@example.com", .userInfoNotAllowed),
        ("example.com:0", .portOutOfRange),
        ("*.*.example.com", .hostInvalid("*.*.example.com")),
        ("*example.com", .hostInvalid("*example.com")),
        ("foo.*.com", .hostInvalid("foo.*.com")),
        ("example.com/app/*", .wildcardInPath),
    ])
    func rejects(_ text: String, _ expected: PatternError) {
        #expect(throws: expected) { try SimplePattern(parsing: text) }
    }
}

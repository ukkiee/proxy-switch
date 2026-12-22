import Testing
@testable import ProxySwitchCore

/// Every setting away from its default. Together they pass the checks but
/// for one pair no rule may hold at once: a replaced response body beside a
/// forced status.
let fullRule = Rule(
    id: "full", name: "staging-api", note: "payments on staging", enabled: false, source: .cli,
    match: .pattern("api.example.com/v1", stripPath: true), target: .remote("https://staging.example.com"),
    keepHost: true, rewriteOrigin: true, headers: [HeaderSetting(name: "X-Debug", value: "1")],
    cors: true, cacheOff: true, responseHeaders: [ResponseHeader(name: "X-Frame-Options", value: "DENY")],
    keepResponseAddresses: true, delayMilliseconds: 1500, forcedStatus: 503,
    forcedBody: #"{"error":"maintenance"}"#, group: "staging", methods: [.POST], graphQLOperations: ["SaveOrder"],
    dropHeaders: ["X-Old"], dropResponseHeaders: ["Server"], cookies: [CookieSetting(name: "flag", value: "on")],
    dropCookies: ["tracking"], responseCookies: ["seen=1; Path=/"], dropResponseCookies: ["ads"],
    replaceRequestBody: RequestBodySetting(text: #"{"amount":1}"#), replaceResponseBody: #"{"ok":true}"#)

/// The stored properties of `rule` that still hold `Rule`'s defaults: a
/// fixture with none of them shows a copy that drops a setting, including
/// one added to `Rule` later.
func settingsAtDefault(_ rule: Rule) -> [String] {
    let plain = Rule(id: "", match: .pattern("", stripPath: false), target: .local(port: 0))
    let defaults = Dictionary(uniqueKeysWithValues: Mirror(reflecting: plain).children.compactMap { child in
        child.label.map { ($0, String(describing: child.value)) }
    })
    return Mirror(reflecting: rule).children.compactMap { child in
        guard let label = child.label, defaults[label] == String(describing: child.value) else { return nil }
        return label
    }
}

/// The stored properties outside `except` whose values differ between the two rules.
func differingSettings(_ one: Rule, _ other: Rule, except: Set<String>) -> [String] {
    let theirs = Dictionary(uniqueKeysWithValues: Mirror(reflecting: other).children.compactMap { child in
        child.label.map { ($0, String(describing: child.value)) }
    })
    return Mirror(reflecting: one).children.compactMap { child in
        guard let label = child.label, !except.contains(label), theirs[label] != String(describing: child.value) else { return nil }
        return label
    }
}

@Suite struct RuleCopyTests {
    @Test func theFixtureSetsEverySetting() {
        #expect(settingsAtDefault(fullRule) == [])
        #expect(reasons([fullRule]) == [.responseBody(.withForcedStatus)])
    }

    @Test func aCopyKeepsEverySettingButItsIdMatchNameAndSource() {
        let match = RuleMatch.pattern("api.example.com/v2", stripPath: true)
        let copy = fullRule.copy(id: "new", match: match, name: nil, source: .app)
        #expect(differingSettings(fullRule, copy, except: ["id", "match", "name", "source"]) == [])
        #expect(copy.id == "new" && copy.match == match && copy.name == nil && copy.source == .app)
    }

    @Test func aNewPatternKeepsTheKindOfMatch() {
        #expect(RuleMatch.pattern("a.example.com/x", stripPath: true).replacingPattern(with: "b.example.com/y")
            == .pattern("b.example.com/y", stripPath: true))
        #expect(RuleMatch.regex("https://a\\.example\\.com/.*", hosts: ["a.example.com"], stripPrefix: "/x").replacingPattern(with: "https://a\\.example\\.com/v2/.*")
            == .regex("https://a\\.example\\.com/v2/.*", hosts: ["a.example.com"], stripPrefix: "/x"))
    }

    @Test func sameMatchReadsPatternsAsTheChecksDo() {
        let one = patternRule("a", "app.example.com/api", .local(port: 3000))
        #expect(RuleBook.sameMatch(one, patternRule("b", "app.example.com/api", .passthrough)))
        #expect(!RuleBook.sameMatch(one, patternRule("b", "app.example.com/web", .local(port: 3000))))
        let regex = Rule(id: "r", match: .regex("app.example.com/api", hosts: ["app.example.com"], stripPrefix: nil), target: .local(port: 3000))
        #expect(!RuleBook.sameMatch(one, regex))
        #expect(!RuleBook.sameMatch(patternRule("bad", "app.example.com?x=1", .local(port: 3000)), patternRule("bad2", "app.example.com?x=1", .local(port: 3000))))
    }
}

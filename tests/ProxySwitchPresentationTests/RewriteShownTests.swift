import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

@Suite struct RewriteShownTests {
    /// The response headers a rule sets go on the engine's forced answer and
    /// on the target's answer as on the real server's, and are counted once.
    @Test func theRulesResponseHeadersShowOnEveryAnswer() {
        func setting(_ id: String, _ host: String, _ target: RuleTarget, forced: Bool) -> Rule {
            var rule = Rule(id: id, match: .pattern(host, stripPath: false), target: target)
            rule.responseHeaders = [ResponseHeader(name: "X-R", value: "1")]
            if forced { rule.forcedStatus = 503 }
            return rule
        }
        let status = ControllerStatus(power: .off, rules: [
            setting("f", "forced.example.com", .local(port: 3000), forced: true),
            setting("n", "plain.example.com", .local(port: 3000), forced: false),
            setting("p", "real.example.com", .passthrough, forced: false),
        ])
        for (language, phrase) in [(Language.english, "1 response header"), (.korean, "응답 헤더 1개")] {
            for host in ["forced", "plain", "real"] {
                let adds = Language.$bound.withValue(language) { () -> String? in
                    guard case .lines(let lines) = AddressTestShown.run("https://\(host).example.com/x", method: .GET, status: status) else { return nil }
                    return lines.adds
                } ?? ""
                #expect(adds.components(separatedBy: phrase).count == 2, "\(language) \(host): \(adds)")
            }
        }
    }

    /// One rule holding a cookie whose value the file left out and one whose
    /// value is there: each name is marked for what it is, no value shown.
    @Test func aMixOfLeftOutAndHeldCookieValuesIsMarkedPerName() throws {
        var rule = Rule(id: "k", match: .pattern("app.example.com/api", stripPath: false), target: .local(port: 3000))
        rule.cookies = [CookieSetting(name: "sid", value: nil), CookieSetting(name: "beta", value: "secret-1")]
        let data = ConfigFile(rules: [rule]).encoded()
        for (language, held, leftOut) in [(Language.english, "beta (values hidden)", "sid (values left out)"), (.korean, "beta (값 숨김)", "sid (값 빠짐)")] {
            let options = try Language.$bound.withValue(language) { try ImportPreview.make(data: data, current: []).get() }.additions.first?.options ?? []
            let line = try #require(options.first { $0.contains("sid") })
            #expect(line.contains(held) && line.contains(leftOut), "\(language): \(line)")
            #expect(!options.joined().contains("secret-1"))
        }
    }
}

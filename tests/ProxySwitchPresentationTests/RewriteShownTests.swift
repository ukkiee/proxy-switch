import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

@Suite struct RewriteShownTests {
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

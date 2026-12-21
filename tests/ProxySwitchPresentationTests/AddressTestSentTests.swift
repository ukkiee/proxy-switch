import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import Testing
@testable import ProxySwitchPresentation

/// The panel's address test lines name the same request rewrites as
/// `pxs test` (RewriteGuardCLITests): none for a forced answer, the body
/// only for a method that sends one.
@Suite struct AddressTestSentTests {
    func rewriting(_ id: String, _ host: String) -> Rule {
        var rule = Rule(id: id, name: nil, enabled: true, match: .pattern(host, stripPath: false), target: .local(port: 3000))
        rule.headers = [HeaderSetting(name: "X-A", value: "1")]
        rule.dropHeaders = ["X-Debug"]
        rule.cookies = [CookieSetting(name: "sid", value: "secret-value")]
        rule.replaceRequestBody = RequestBodySetting(text: "{}")
        rule.responseCookies = ["beta=1; Path=/"]
        return rule
    }

    var status: ControllerStatus {
        var forced = rewriting("f", "forced.example.com")
        forced.forcedStatus = 503
        return ControllerStatus(power: .off, rules: [forced, rewriting("n", "plain.example.com")])
    }

    func adds(_ address: String, _ method: RuleMethod) -> String? {
        Language.$bound.withValue(.english) {
            guard case .lines(let lines) = AddressTestShown.run(address, method: method, status: status) else { return nil }
            return lines.adds
        }
    }

    @Test func aForcedAnswerShowsOnlyTheResponseRewrites() {
        #expect(adds("https://forced.example.com/x", .POST) == "1 response cookie")
    }

    @Test func aSentRequestShowsItsRewritesAndTheBodyOnlyForAMethodThatSendsOne() throws {
        let post = try #require(adds("https://plain.example.com/x", .POST))
        for phrase in ["1 request header", "1 request header removed", "1 request cookie", "request body replaced (2 bytes)", "1 response cookie"] {
            #expect(post.contains(phrase), "\(phrase)")
        }
        let get = try #require(adds("https://plain.example.com/x", .GET))
        #expect(get.contains("1 request cookie"))
        #expect(!get.contains("request body"))
    }
}

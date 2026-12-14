import Foundation
import Testing
@testable import ProxySwitchCore

func request(_ text: String) throws -> RequestURL {
    try #require(RequestURL(string: text), "not a request URL: \(text)")
}

func patternRule(_ id: String, _ pattern: String, _ target: RuleTarget, stripPath: Bool = false, enabled: Bool = true,
                 keepHost: Bool = false, rewriteOrigin: Bool = false, headers: [HeaderSetting] = [], name: String? = nil) -> Rule {
    Rule(id: id, name: name, enabled: enabled, match: .pattern(pattern, stripPath: stripPath), target: target,
         keepHost: keepHost, rewriteOrigin: rewriteOrigin, headers: headers)
}

func book(_ rules: [Rule]) throws -> RuleBook {
    try RuleBook(ConfigFile(rules: rules))
}

func reasons(_ rules: [Rule]) -> [RuleProblem.Reason] {
    RuleBook.problems(in: ConfigFile(rules: rules)).map(\.reason)
}

func forwarding(_ decision: Decision) throws -> Forwarding {
    guard case .forward(let forwarding) = decision else {
        Issue.record("expected a forward, got \(decision)")
        throw ExpectedForward()
    }
    return forwarding
}

struct ExpectedForward: Error {}

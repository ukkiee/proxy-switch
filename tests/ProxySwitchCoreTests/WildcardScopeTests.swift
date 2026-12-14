import Foundation
import Testing
@testable import ProxySwitchCore

/// A wildcard over a single label ("*.com", "*.localhost") would intercept a
/// whole top-level domain; its base needs two labels or more.
@Suite struct WildcardScopeTests {
    @Test(arguments: ["*.com", "*.COM", "*.localhost", "https://*.dev/app"])
    func aOneLabelWildcardIsRefusedOnSaveAndImport(_ pattern: String) {
        #expect(!reasons([patternRule("w", pattern, .local(port: 3000))]).isEmpty)
        let regex = Rule(id: "r", match: .regex("https://a\\.example\\.com/.*", hosts: ["a.example.com", pattern.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "/app", with: "")], stripPrefix: nil),
                         target: .local(port: 3000))
        #expect(!reasons([regex]).isEmpty)
        let file = RuleExport.export([patternRule("w", pattern, .local(port: 3000))], headerValues: .include)
        #expect(throws: ConfigFileError.self) { _ = try ImportPlan.make(importing: file, into: [], mode: .append, newID: { "n" }) }
    }

    @Test(arguments: ["*.example.com", "*.co.kr", "*.app.localhost", "example.com", "localhost"])
    func twoLabelsOrAnExactHostAreFine(_ pattern: String) {
        #expect(reasons([patternRule("w", pattern, .local(port: 3000))]).isEmpty)
        let regex = Rule(id: "r", match: .regex("https://a\\.example\\.com/.*", hosts: [pattern], stripPrefix: nil), target: .local(port: 3000))
        #expect(reasons([regex]).isEmpty)
    }
}

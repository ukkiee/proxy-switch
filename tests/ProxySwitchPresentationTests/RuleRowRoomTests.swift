import Foundation
import ProxySwitchApplication
import ProxySwitchCore
@testable import ProxySwitchPresentation
import Testing

/// What a rule row keeps when its second line runs short: the counts in a
/// short form that can drop the number, methods cut to the first and a count,
/// and the end of the target. VoiceOver still reads everything in full.
@Suite struct RuleRowRoomTests {
    let now = Date(timeIntervalSince1970: 100_000)

    @Test(arguments: [
        (12, "12회", "12×"), (999, "999회", "999×"), (1_284, "1284회", "1.2k×"), (1_999, "1999회", "1.9k×"),
        (12_345, "1.2만회", "12k×"), (2_500_000, "250만회", "2.5M×"),
    ])
    func countsShortenWithoutReadingLarger(count: Int, korean: String, english: String) {
        #expect(Language.$bound.withValue(.korean) { Copy.countShort(count) } == korean)
        #expect(Language.$bound.withValue(.english) { Copy.countShort(count) } == english)
    }

    @Test func theRowShowsShortCountsAndMethodsWhileVoiceOverReadsThemWhole() throws {
        var rule = rule("h", "api.example.com/orders", .remote("https://orders-staging.acme.test:8443"))
        rule.methods = [.PUT, .PATCH, .DELETE]
        let seen = RuleHitsSeen(hits: ["h": RuleHit(count: 1_284, lastAt: now.addingTimeInterval(-5 * 3600))], readAt: now)
        let english = try #require(Language.$bound.withValue(.english) { RuleRows.rows([rule], answers: [:], hits: seen).first })
        #expect(english.methodsShown == "PUT +2")
        #expect(english.activityShort == "5h ago · 1.2k×")
        #expect(english.activityTime == "5h ago")
        #expect(english.targetTail == "acme.test:8443")
        #expect(english.spokenPattern == "PUT, PATCH, DELETE api.example.com/orders")
        #expect(Language.$bound.withValue(.english) { Copy.ruleRowDetails(english) }
            == "https://orders-staging.acme.test:8443, 5 hr ago · 1284 requests")
        let korean = try #require(Language.$bound.withValue(.korean) { RuleRows.rows([rule], answers: [:], hits: seen).first })
        #expect(korean.methodsShown == "PUT 외 2")
        #expect(korean.activityShort == "5시간 전 · 1284회")
        #expect(korean.activityTime == "5시간 전")
    }

    @Test func twoMethodsStayWholeAndALocalTargetKeepsItsPort() throws {
        var rule = rule("h", "api.example.com/orders", .local(port: 3000))
        rule.methods = [.GET, .POST]
        let row = try #require(RuleRows.rows([rule], answers: [:]).first)
        #expect(row.methodsShown == "GET, POST")
        #expect(row.targetTail == ":3000")
    }
}

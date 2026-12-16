import Foundation
import ProxySwitchCore
@testable import ProxySwitchPresentation
import Testing

/// The rule row's "3 min ago · 12 requests": worded from the moment the counts were read.
@Suite struct RuleHitsWordsTests {
    @Test(arguments: [
        (-5, "방금", "Just now"), (0, "방금", "Just now"), (59, "방금", "Just now"),
        (60, "1분 전", "1 min ago"), (3599, "59분 전", "59 min ago"),
        (3600, "1시간 전", "1 hr ago"), (86399, "23시간 전", "23 hr ago"),
        (86400, "1일 전", "1 day ago"), (2 * 86400, "2일 전", "2 days ago"),
    ])
    func agesRoundDownToWholeUnits(seconds: Int, korean: String, english: String) {
        #expect(Language.$bound.withValue(.korean) { Copy.timeAgo(seconds: seconds) } == korean)
        #expect(Language.$bound.withValue(.english) { Copy.timeAgo(seconds: seconds) } == english)
    }

    @Test func aRowSaysHowLongAgoAndHowManyOrThatThereIsNoneYet() {
        let now = Date(timeIntervalSince1970: 10_000)
        let rules = [rule("a", "a.example.com", .local(port: 3000)), rule("b", "b.example.com", .local(port: 3001)),
                     rule("off", "c.example.com", .local(port: 3002), enabled: false)]
        let seen = RuleHitsSeen(hits: ["a": RuleHit(count: 12, lastAt: now.addingTimeInterval(-180)), "off": RuleHit(count: 1, lastAt: now)],
                                readAt: now)
        let korean = Language.$bound.withValue(.korean) { RuleRows.rows(rules, answers: [:], hits: seen).map(\.activity) }
        #expect(korean == ["3분 전 · 12회", "아직 요청 없음", nil])
        let english = Language.$bound.withValue(.english) { RuleRows.rows(rules, answers: [:], hits: seen).map(\.activity) }
        #expect(english == ["3 min ago · 12 requests", "No requests yet", nil])
        #expect(Language.$bound.withValue(.english) { Copy.ruleActivity(RuleHit(count: 1, lastAt: now), now: now) } == "Just now · 1 request")
        #expect(RuleRows.rows(rules, answers: [:]).allSatisfy { $0.activity == nil })
    }

    @Test func voiceOverReadsTheActivityWithTheTarget() {
        let now = Date(timeIntervalSince1970: 10_000)
        let row = Language.$bound.withValue(.english) {
            RuleRows.rows([rule("a", "a.example.com", .local(port: 3000))], answers: [:], hits: RuleHitsSeen(hits: [:], readAt: now))[0]
        }
        #expect(Language.$bound.withValue(.english) { Copy.ruleRowDetails(row) } == "localhost:3000, No requests yet")
    }
}

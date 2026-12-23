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

/// The panel's address test: the lines name the rule as the list numbers it.
@Suite struct AddressTestWordsTests {
    @Test func linesNameTheTakingRuleWhereItGoesAndWhyOthersDidNot() throws {
        var writes = rule("writes", "app.example.com/api", .local(port: 5000))
        writes.methods = [.POST]
        var api = rule("api", "app.example.com/api", .local(port: 3000))
        api.delayMilliseconds = 1500
        let status = ControllerStatus(power: .off, rules: [rule("off", "app.example.com/api", .local(port: 4000), enabled: false), writes, api])
        let shown = Language.$bound.withValue(.english) { AddressTestShown.run("https://app.example.com/api/a", method: .GET, status: status) }
        guard case .lines(let lines) = shown else { throw Mismatch(shown: shown) }
        #expect(lines.verdict == .taken)
        #expect(lines.headline == "Rule 3 (app.example.com/api) takes it and sends it to http://localhost:3000/api/a")
        #expect(lines.adds == "1.5s delay")
        #expect(lines.passedOver == "Off: Rule 1 (app.example.com/api) · Other methods only: Rule 2 (POST app.example.com/api)")
    }

    /// A delayed answer is not "at once": the line says who answers, and the delay stands after it.
    @Test(arguments: [nil, "down"])
    func aDelayedDirectAnswerIsNotSaidToComeAtOnce(_ body: String?) throws {
        var held = rule("held", "app.example.com", .passthrough)
        (held.forcedStatus, held.forcedBody, held.delayMilliseconds) = (503, body, 2000)
        let status = ControllerStatus(power: .off, rules: [held])
        let shown = Language.$bound.withValue(.korean) { AddressTestShown.run("https://app.example.com/a", method: .GET, status: status) }
        guard case .lines(let lines) = shown else { throw Mismatch(shown: shown) }
        #expect(lines.headline.hasSuffix("503 응답을 만들어요") && !lines.headline.contains("바로"))
        #expect(lines.adds == "2초 지연")
    }

    /// The preflight the app answers does not wait; the one that goes on does.
    @Test func thePreflightLinesPutTheDelayOnThePageThatWaits() throws {
        var held = rule("held", "app.example.com", .local(port: 3000))
        (held.cors, held.delayMilliseconds) = (true, 2000)
        func lines() throws -> AddressTestLines {
            let url = try AddressTest.parse("https://app.example.com/a").get()
            return AddressTestLines(try AddressTestReport.make(url, method: .PUT, preflight: true, status: ControllerStatus(power: .off, rules: [held])).get())
        }
        let split = try Language.$bound.withValue(.korean) { try lines() }
        #expect(split.adds == "CORS")
        #expect(split.headline.hasSuffix("http://localhost:3000/a (2초 지연)"), "\(split.headline)")
        held.cors = false
        #expect(try Language.$bound.withValue(.korean) { try lines() }.adds == "2초 지연")
    }

    @Test func projectRulesInForceAreNumberedInTheirOwnList() throws {
        let status = ControllerStatus(power: .on, rules: [rule("site", "app.example.com", .local(port: 3000))],
                                      projectRules: ProjectRules(path: "pxs.json", rules: [rule("p", "web.example.com", .local(port: 5173))]))
        let shown = Language.$bound.withValue(.korean) { AddressTestShown.run("https://web.example.com/", method: .GET, status: status) }
        guard case .lines(let lines) = shown else { throw Mismatch(shown: shown) }
        #expect(lines.headline == "프로젝트 규칙 1번(web.example.com)이 받아서 보내요 → http://localhost:5173/")
    }

    @Test func anAddressWithoutSchemeIsRefusedInWords() {
        let shown = Language.$bound.withValue(.english) { AddressTestShown.run("app.example.com", method: .GET, status: ControllerStatus(power: .off, rules: [])) }
        #expect(shown == .refused("Enter an address starting with http:// or https://"))
    }

    struct Mismatch: Error {
        let shown: AddressTestShown
    }
}

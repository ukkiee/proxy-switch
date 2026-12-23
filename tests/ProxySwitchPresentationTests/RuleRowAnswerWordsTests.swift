import Foundation
import ProxySwitchApplication
import ProxySwitchCore
@testable import ProxySwitchPresentation
import Testing

/// What a rule row says of a rule that answers here (no target, no dot, the
/// status ahead of the delay), and the delay as the row rounds it.
@Suite struct RuleRowAnswerWordsTests {
    private func made(delay: Int? = 2000, target: RuleTarget = .local(port: 3000)) -> Rule {
        var one = rule("m", "api.example.com", target)
        (one.forcedStatus, one.delayMilliseconds) = (503, delay)
        return one
    }

    private func row(_ rule: Rule, answers: [String: Bool] = [:]) throws -> RuleRow {
        try #require(RuleRows.rows([rule], answers: answers).first)
    }

    @Test(arguments: [
        (Language.korean, "503 응답 생성 · 2초 지연", "503 규칙 응답 · 2초 지연"),
        (.english, "503 (rule) · 2s delay", "rule response 503 · 2s delay"),
    ])
    func theMadeStatusComesBeforeTheDelay(_ language: Language, _ shown: String, _ spoken: String) throws {
        try Language.$bound.withValue(language) {
            for target in [.local(port: 3000), .remote("https://staging.example.com"), .passthrough] as [RuleTarget] {
                let made = try row(made(target: target))
                #expect(made.forcedStatus == 503)
                #expect(made.responseShown == shown)
                // Nothing of the target is read either, as the row shows none of it.
                #expect(made.targetLine == spoken)
                #expect(Copy.ruleRowDetails(made) == spoken)
            }
        }
    }

    @Test(arguments: [(Language.korean, "localhost:3000 · 2초 지연"), (.english, "localhost:3000 · 2s delay")])
    func aRuleThatAnswersHereHasNoDotWhateverItsTargetSaid(_ language: Language, _ spoken: String) throws {
        let answers = ["http://localhost:3000/": false]
        var asks = made()
        asks.forcedStatus = nil
        try Language.$bound.withValue(language) {
            #expect(try row(made(), answers: answers).reach == .none)
            // The row holds its words, so it is made in the language it is read in.
            let server = try row(asks, answers: answers)
            #expect(server.reach == .down && server.forcedStatus == nil)
            #expect(Copy.ruleRowDetails(server) == spoken)
        }
        // A server the rule never asks is neither checked nor missed, unless another rule asks it.
        #expect(TargetProbe.targets([made()]) == [] && TargetProbe.targets([made(), asks]) == ["http://localhost:3000/"])
        var watch = LocalTargetWatch()
        watch.record(answers: answers)
        #expect(watch.down(rules: [made()]) == [] && watch.down(rules: [made(), asks]) == ["localhost:3000"])
    }

    @Test(arguments: [
        (999, "999ms", "999ms"), (1000, "1", "1"), (1049, "1", "1.049"), (1050, "1.1", "1.05"), (1234, "1.2", "1.234"), (1500, "1.5", "1.5"),
        (2000, "2", "2"), (59_949, "59.9", "59.949"), (59_950, "60", "59.95"), (59_999, "60", "59.999"), (60_000, "60", "60"),
    ])
    func onlyTheRowRoundsADelayToATenth(_ milliseconds: Int, _ shown: String, _ exact: String) throws {
        func words(_ seconds: String) -> String { seconds.hasSuffix("ms") ? "\(seconds) delay" : "\(seconds)s delay" }
        try Language.$bound.withValue(.english) {
            var server = rule("d", "api.example.com", .local(port: 3000))
            server.delayMilliseconds = milliseconds
            let asked = try row(server), answered = try row(made(delay: milliseconds))
            #expect(asked.responseShown == words(shown))
            #expect(answered.responseShown == "503 (rule) · " + words(shown))
            #expect(Copy.ruleRowDetails(asked) == "localhost:3000 · " + words(exact))
            #expect(Copy.ruleRowDetails(answered) == "rule response 503 · " + words(exact))
            #expect(Copy.delayPhrase(milliseconds) == words(exact))
        }
    }

    @Test func aDelayAndAReplacedBodyKeepTheirOrder() throws {
        var server = rule("b", "api.example.com", .local(port: 3000))
        (server.delayMilliseconds, server.replaceResponseBody) = (2000, "{}")
        #expect(try Language.$bound.withValue(.korean) { try row(server) }.responseShown == "2초 지연 · 본문 교체")
    }

    @Test(arguments: [Language.korean, .english])
    func theImportPreviewListsTheStatusBeforeTheDelay(_ language: Language) throws {
        try Language.$bound.withValue(language) {
            let data = RuleExport.export([made(delay: 1234)], headerValues: .include)
            let options = try #require(try ImportPreview.make(data: data, current: []).get().additions.first).options
            let status = try #require(options.firstIndex(of: Copy.importForcesStatus(503)))
            let delay = try #require(options.firstIndex(of: Copy.importDelays(1234)))
            #expect(status < delay)
        }
    }
}

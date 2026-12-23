import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import Testing
@testable import ProxySwitchPresentation

/// How the panel shows a rule's delay and forced status.
@Suite struct DelayStatusWordsTests {
    func stood(delay: Int? = 1500, status: Int? = 503) -> Rule {
        var one = rule("s", "api.example.com", .local(port: 3000))
        one.delayMilliseconds = delay
        one.forcedStatus = status
        return one
    }

    @Test func theRuleRowSaysWhatTheAnswerIsMadeOf() {
        let rows = RuleRows.rows([rule("p", "app.example.com", .local(port: 3000)), stood(), stood(status: nil), stood(delay: nil)], answers: [:])
        #expect(rows[0].response == nil)
        #expect(rows[1].response == Copy.ruleRowResponse(delayMilliseconds: 1500, forcedStatus: 503))
        #expect(rows[2].response == Copy.delayPhrase(1500))
        #expect(rows[3].response == Copy.forcedStatusPhrase(503))
        #expect(rows[1].target == "localhost:3000")
    }

    @Test func editingKeepsBothOnEitherKindOfTarget() throws {
        let original = stood()
        let saved = try RuleFormCheck.check(RuleForm(rule: original), id: "s", source: .app, others: []).get()
        #expect(saved.delayMilliseconds == 1500 && saved.forcedStatus == 503)
        var form = RuleForm(rule: original)
        form.targetMode = .passthrough
        let passed = try RuleFormCheck.check(form, id: "s", source: .app, others: []).get()
        #expect(passed.delayMilliseconds == 1500 && passed.forcedStatus == 503)
    }

    // Both have fields in the editor, so Advanced has no line for them.
    @Test func advancedSaysNothingOfThem() {
        #expect(RuleForm(rule: stood()).setWithPxsNote == nil)
    }

    @Test(arguments: [(1, "1ms"), (999, "999ms"), (1000, "1s"), (1500, "1.5s"), (1250, "1.25s"), (1005, "1.005s"), (60_000, "60s")])
    func aDelayIsShownInTheUnitThatReadsShortest(_ milliseconds: Int, _ english: String) {
        #expect(Language.$bound.withValue(.english) { Copy.delayLength(milliseconds) } == english)
    }

    @Test func aForcedAnswerIsNamedInTheLogInsteadOfATarget() throws {
        let records: JSONValue = .array([
            .object(["time": .string("2026-12-16T00:00:00Z"), "method": .string("GET"), "url": .string("https://api.example.com/v1"),
                     "kind": .string(RequestLog.forcedKind), "rule": .object(["id": .string("s")]), "target": .null, "status": .int(503),
                     "durationMilliseconds": .int(2), "failure": .null]),
        ])
        let row = try #require(RequestLog.rows(records, rules: [], timeZone: TimeZone(identifier: "UTC")!).first)
        #expect(Copy.logDestination(row.destination) == Copy.logForcedTarget)
        #expect(row.status == "503")
    }

    @Test func theImportPreviewListsBoth() throws {
        let data = RuleExport.export([stood()], headerValues: .include)
        let preview = try ImportPreview.make(data: data, current: []).get()
        let options = try #require(preview.additions.first).options
        #expect(options.contains(Copy.importDelays(1500)))
        #expect(options.contains(Copy.importForcesStatus(503)))
    }
}

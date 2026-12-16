import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

/// The panel has no field for a forced body: it says one is there and keeps it.
@Suite struct ForcedBodyWordsTests {
    let rule = Rule(id: "api", match: .pattern("api.example.com", stripPath: false), target: .local(port: 3000),
                    forcedStatus: 503, forcedBody: #"{"error":"maintenance"}"#)

    @Test func savingFromThePanelKeepsTheBody() throws {
        var form = RuleForm(rule: rule)
        form.note = "edited in the panel"
        let saved = try RuleFormCheck.check(form, id: rule.id, source: .app, others: []).get()
        #expect(saved.forcedBody == rule.forcedBody)
        #expect(saved.forcedStatus == 503)
    }

    // The saved rule starts from the opened one, so a body left behind on a
    // passthrough would be refused by Core and the switch could not be saved.
    @Test func aPassthroughSavesWithoutTheBody() throws {
        var form = RuleForm(rule: rule)
        form.targetMode = .passthrough
        let saved = try RuleFormCheck.check(form, id: rule.id, source: .app, others: []).get()
        #expect(saved.forcedBody == nil)
        #expect(saved.forcedStatus == nil)
    }

    @Test func theSetWithPxsLineNamesTheBodyAndItsSize() {
        Language.$bound.withValue(.english) {
            #expect(RuleForm(rule: rule).setWithPxsNote == "Set with pxs: forced 503, body (23 bytes)")
            #expect(Copy.bodySize(RuleBook.forcedBodyLimit) == "64KB")
            #expect(Copy.bodySize(1536) == "1.5KB")
        }
        Language.$bound.withValue(.korean) {
            #expect(RuleForm(rule: rule).setWithPxsNote == "pxs 로 설정: 503 응답 강제, 응답 본문 23바이트")
        }
    }

    @Test func aBodiedAnswerReadsApartFromABareForcedOneInTheLog() {
        #expect(RequestDestination(kind: RequestLog.forcedBodyKind, target: nil) == .forcedBody)
        #expect(RequestDestination.forcedBody.followedRule)
        #expect(Copy.logDestination(.forcedBody) != Copy.logDestination(.forced))
    }
}

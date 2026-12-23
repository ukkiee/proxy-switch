import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

/// A forced body in the panel: the response editor's body while the answer is set here.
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

    @Test func aPassthroughSavesTheBodyToo() throws {
        var form = RuleForm(rule: rule)
        form.targetMode = .passthrough
        let saved = try RuleFormCheck.check(form, id: rule.id, source: .app, others: []).get()
        #expect(saved.forcedBody == rule.forcedBody)
        #expect(saved.forcedStatus == 503)
    }

    @Test func aBodySizeReadsInItsUnit() {
        Language.$bound.withValue(.english) {
            #expect(Copy.bodySize(RuleBook.forcedBodyLimit) == "64KB")
            #expect(Copy.bodySize(1536) == "1.5KB")
        }
    }

    @Test func aBodiedAnswerReadsApartFromABareForcedOneInTheLog() {
        #expect(RequestDestination(kind: RequestLog.forcedBodyKind, target: nil) == .forcedBody)
        #expect(RequestDestination.forcedBody.followedRule)
        #expect(Copy.logDestination(.forcedBody) != Copy.logDestination(.forced))
    }
}

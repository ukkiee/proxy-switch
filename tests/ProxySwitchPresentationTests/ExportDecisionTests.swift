import ProxySwitchPresentation
import Testing

/// Finding 7: the export warning follows the data the Controller returned.
@Suite struct ExportDecisionTests {
    @Test func headerValuesInTheReturnedDataWarnFirstUnlessAlreadyWarnedOrOmitted() {
        #expect(ExportDecision.decide(carriesHeaderValues: true, omitted: false, warned: false) == .warnFirst)
        #expect(ExportDecision.decide(carriesHeaderValues: true, omitted: false, warned: true) == .save)
        #expect(ExportDecision.decide(carriesHeaderValues: true, omitted: true, warned: false) == .save)
        #expect(ExportDecision.decide(carriesHeaderValues: false, omitted: false, warned: false) == .save)
    }
}

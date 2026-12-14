import ProxySwitchEngine
import ProxySwitchPresentation
import Testing

/// In a file of its own: the engine's RequestLog shares a name with the
/// presentation's, and imports are per file.
@Suite struct FailureWordsTests {
    // Every reason the engine can record has words; one it does not know yet
    // shows as its code rather than nothing.
    @Test func everyEngineFailureHasWordsAndAnUnknownOneShowsItsCode() {
        for failure in RequestFailure.allCases {
            #expect(Copy.logFailure(failure.rawValue) != failure.rawValue, "\(failure)")
        }
        #expect(Copy.logFailure("somethingNew") == "somethingNew")
    }
}

import ProxySwitchCore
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

    // The log screen names a forced answer by the engine's own kind.
    @Test func theForcedKindIsTheEnginesOwn() {
        #expect(ProxySwitchPresentation.RequestLog.forcedKind == RequestRecord.Kind.forced.rawValue)
    }

    @Test func everyEngineFailureIsWordedInEnglishToo() {
        for failure in RequestFailure.allCases {
            let english = Language.$current.withValue(.english) { Copy.logFailure(failure.rawValue) }
            let korean = Language.$current.withValue(.korean) { Copy.logFailure(failure.rawValue) }
            #expect(!LanguageWordsTests.hasHangul(english), "\(failure): \(english)")
            #expect(LanguageWordsTests.hasHangul(korean), "\(failure): \(korean)")
        }
    }
}

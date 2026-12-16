import ProxySwitchCore
import Testing
@testable import ProxySwitchPresentation

@Suite struct LanguagePickerWordsTests {
    /// Someone who cannot read the language showing must still find their own.
    @Test(arguments: Language.allCases)
    func eachLanguageIsNamedInItself(shown: Language) {
        Language.$bound.withValue(shown) {
            #expect(Copy.languageChoice(.korean) == "한국어")
            #expect(Copy.languageChoice(.english) == "English")
        }
    }
}

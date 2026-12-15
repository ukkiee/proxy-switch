import Foundation
import ProxySwitchCore
import Testing

@Suite struct LanguageTests {
    @Test(arguments: [
        (["ko-KR"], Language.korean),
        (["ko"], .korean),
        (["ko-Kore-KR", "en-US"], .korean),
        (["en-US", "ko-KR"], .english),
        // Only the first choice counts, even when Korean comes second.
        (["ja-JP", "ko-KR"], .english),
        // Konkani shares the letters "ko" but is another language.
        (["kok-IN"], .english),
        ([], .english),
    ])
    func theFirstPreferredLanguageDecides(preferred: [String], expected: Language) {
        #expect(Language(preferredLanguages: preferred) == expected)
    }

    @Test func eachLanguagePicksItsOwnWords() {
        #expect(Language.korean.text("켜기", "Turn on") == "켜기")
        #expect(Language.english.text("켜기", "Turn on") == "Turn on")
    }
}

import Foundation
import Testing
@testable import ProxySwitchCore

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

    @Test func aBoundLanguageComesFirstThenTheSettingsThenTheSystem() {
        #expect(Language.resolve(bound: .english, chosen: .korean, system: .korean) == .english)
        #expect(Language.resolve(bound: nil, chosen: .english, system: .korean) == .english)
        #expect(Language.resolve(bound: nil, chosen: nil, system: .korean) == .korean)
    }

    @Test func eachLanguagePicksItsOwnWords() {
        #expect(Language.korean.text("켜기", "Turn on") == "켜기")
        #expect(Language.english.text("켜기", "Turn on") == "Turn on")
    }
}

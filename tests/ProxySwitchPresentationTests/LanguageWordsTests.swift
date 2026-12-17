import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

/// Every worded kind has an English sentence with no Korean in it, and a
/// Korean one that is not the English: a sentence pasted into the wrong slot
/// fails here.
@Suite struct LanguageWordsTests {
    static func hasHangul(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) }
    }

    /// The same words in both languages, each bound for this test only.
    static func both(_ words: () -> [String]) -> (korean: [String], english: [String]) {
        (Language.$bound.withValue(.korean, operation: words), Language.$bound.withValue(.english, operation: words))
    }

    static func check(_ words: () -> [String], sourceLocation: SourceLocation = #_sourceLocation) {
        let (korean, english) = both(words)
        for (ko, en) in zip(korean, english) {
            #expect(!hasHangul(en), "English: \(en)", sourceLocation: sourceLocation)
            #expect(hasHangul(ko), "Korean: \(ko)", sourceLocation: sourceLocation)
        }
    }

    @Test func problemsAreWordedInBothLanguages() {
        Self.check { Problem.Kind.allCases.flatMap { [Copy.problem($0).cause, Copy.problem($0).action ?? "없음"] } }
    }

    @Test func failuresAreWordedInBothLanguages() {
        Self.check { ControlErrorKind.allCases.map(Copy.failure) }
    }

    @Test func settingsIssuesAndCertificateGapsAreWordedInBothLanguages() {
        Self.check { ConfigIssue.Kind.allCases.map(Copy.configIssue) + OnboardingGap.allCases.map(Copy.gap) }
    }

    @Test func theMenuBarIconIsNamedInBothLanguages() {
        Self.check { IconState.allCases.flatMap { state in [false, true].map { IconLooks.accessibilityLabel(state, updateAvailable: $0) } } }
    }

    @Test func notificationsAreWordedInBothLanguages() {
        let alerts: [AppAlert] = [.engineExited(remaining: []), .engineExited(remaining: ["Wi-Fi"]),
                                  .leftoverRestored(services: ["Wi-Fi"], remaining: []),
                                  .leftoverRestored(services: ["Wi-Fi"], remaining: ["Ethernet"]), .trustLost]
        Self.check { alerts.flatMap { [$0.title, $0.body] } }
    }
}

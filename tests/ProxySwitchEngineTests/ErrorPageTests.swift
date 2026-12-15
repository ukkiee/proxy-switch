import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchEngine

/// The browser's error page follows the language too, and says which one it is in.
@Suite struct ErrorPageTests {
    static var pages: [String] { [
        ErrorPage.cannotConnect(to: "http://localhost:1", tried: ["::1"], local: true),
        ErrorPage.cannotConnect(to: "https://staging.example.com", tried: [], local: false),
        ErrorPage.certificateRejected(for: "https://staging.example.com"),
        ErrorPage.badUpstream("http://localhost:3000"),
        ErrorPage.urlTooLongForRegex(rule: "r", limit: 8192),
        ErrorPage.regexTimedOut(rule: "r"),
        ErrorPage.noResponse("http://localhost:3000", waitedMilliseconds: 30000),
        ErrorPage.tlsTimedOut("https://localhost:3443"),
    ] }

    static func hasHangul(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) }
    }

    @Test func englishPagesHaveNoKorean() {
        for page in Language.$current.withValue(.english, operation: { Self.pages }) {
            #expect(page.contains("<html lang=\"en\">"))
            #expect(!Self.hasHangul(page), "\(page)")
        }
    }

    @Test func koreanPagesAreInKorean() {
        for page in Language.$current.withValue(.korean, operation: { Self.pages }) {
            #expect(page.contains("<html lang=\"ko\">"))
            #expect(Self.hasHangul(page), "\(page)")
        }
    }
}

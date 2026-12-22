import Foundation
import ProxySwitchCore

/// Every page the engine draws, filled with made-up values, in
/// `Language.current`. render-pages writes them out for review, and tests
/// walk the same list.
public enum PageCatalog {
    public struct Sample: Sendable {
        public let name: String
        public let html: String
        /// What a browser must get with it: CSP and the like.
        public let headers: [String: String]
        /// Shown in a browser on the intercepted site's origin, or on the
        /// phone listener to a device not let in: no script may run there.
        public let forbidsScript: Bool
    }

    static let samplePAC = PhoneLink.pacURL(address: "192.168.0.10", port: PhoneLink.defaultPort)

    public static func samples() -> [Sample] {
        func sample(_ name: String, _ page: Page, forbidsScript: Bool = true) -> Sample {
            Sample(name: name, html: page.html, headers: Dictionary(page.headers, uniquingKeysWith: { first, _ in first }), forbidsScript: forbidsScript)
        }
        var halfway = PhoneProgress()
        halfway.note(.certificate)
        halfway.note(.pac)
        halfway.note(.tlsFailed)
        var httpsFailed = PhoneProgress()
        for fact: PhoneProgress.Fact in [.certificate, .pac, .tlsFailed] { httpsFailed.note(fact) }
        // Paired again after removing an earlier profile: no download this time.
        var neverDownloaded = PhoneProgress()
        for fact: PhoneProgress.Fact in [.pac, .tlsFailed] { neverDownloaded.note(fact) }
        var finished = PhoneProgress()
        for fact: PhoneProgress.Fact in [.certificate, .pac, .tlsSucceeded] { finished.note(fact) }
        return [
            sample("error-cannot-connect-local", ErrorPage.cannotConnect(to: "http://localhost:3000", tried: ["127.0.0.1", "::1"], local: true)),
            sample("error-cannot-connect", ErrorPage.cannotConnect(to: "https://staging.example.com", tried: [], local: false)),
            sample("error-certificate", ErrorPage.certificateRejected(for: "https://staging.example.com")),
            sample("error-bad-upstream", ErrorPage.badUpstream("http://localhost:3000")),
            sample("error-url-too-long", ErrorPage.urlTooLongForRegex(rule: "api routes", limit: RuleBook.regexInputLimit)),
            sample("error-regex-timeout", ErrorPage.regexTimedOut(rule: "api routes")),
            sample("error-graphql-body-too-large", ErrorPage.graphQLBodyTooLarge(rule: "save order", limit: GraphQLOperation.bodyLimit)),
            sample("error-graphql-body-encoded", ErrorPage.graphQLBodyEncoded(rule: "save order")),
            sample("error-no-response", ErrorPage.noResponse("http://localhost:3000", waitedMilliseconds: 30000)),
            sample("error-tls-timeout", ErrorPage.tlsTimedOut("https://localhost:3443")),
            sample("error-target-on-this-mac", ErrorPage.targetOnThisMac()),
            sample("phone-setup-ios", PhonePage.setup(pacURL: samplePAC, platform: .iOS, progress: PhoneProgress(), nonce: "00000000000000000000000000000000"),
                   forbidsScript: false),
            sample("phone-setup-android-halfway", PhonePage.setup(pacURL: samplePAC, platform: .android, progress: halfway, nonce: "00000000000000000000000000000000"),
                   forbidsScript: false),
            sample("phone-setup-ios-https-failed", PhonePage.setup(pacURL: samplePAC, platform: .iOS, progress: httpsFailed, nonce: "00000000000000000000000000000000"),
                   forbidsScript: false),
            sample("phone-setup-ios-https-failed-not-downloaded", PhonePage.setup(pacURL: samplePAC, platform: .iOS, progress: neverDownloaded, nonce: "00000000000000000000000000000000"),
                   forbidsScript: false),
            sample("phone-setup-ios-outside-safari", PhonePage.setup(pacURL: samplePAC, platform: .iOS, progress: neverDownloaded, nonce: "00000000000000000000000000000000",
                                                                     safariAddress: PhoneLink.setupURL(address: "192.168.0.10", port: PhoneLink.defaultPort)),
                   forbidsScript: false),
            sample("phone-setup-android-https-failed-not-downloaded", PhonePage.setup(pacURL: samplePAC, platform: .android, progress: neverDownloaded, nonce: "00000000000000000000000000000000"),
                   forbidsScript: false),
            sample("phone-setup-other-finished", PhonePage.setup(pacURL: samplePAC, platform: .other, progress: finished, nonce: "00000000000000000000000000000000"),
                   forbidsScript: false),
            sample("phone-full", PhonePage.full()),
            sample("phone-code-unusable", PhonePage.unusableCode(deviceAllowed: false)),
            sample("phone-code-unusable-paired", PhonePage.unusableCode(deviceAllowed: true)),
        ]
    }
}

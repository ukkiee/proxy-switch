import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchEngine

/// Every page the engine draws: one frame, both languages, the policy that
/// travels with it, escaped values, and colours that stay readable.
@Suite struct PageTests {
    static let noScriptPolicy = "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'"
    static let payload = "<img src=x onerror=1>\"'&"
    static let escapedPayload = "&lt;img src=x onerror=1&gt;&quot;&#39;&amp;"

    static func samples(_ language: Language) -> [PageCatalog.Sample] {
        Language.$bound.withValue(language) { PageCatalog.samples() }
    }

    static func hasHangul(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) }
    }

    /// An attribute like ` onerror=`: a letter run after " on", then "=".
    static func hasEventHandlerAttribute(_ html: String) -> Bool {
        var rest = html[...]
        while let found = rest.range(of: " on") {
            let after = rest[found.upperBound...]
            let name = after.prefix { $0.isASCII && $0.isLetter }
            if !name.isEmpty, after.dropFirst(name.count).first == "=" { return true }
            rest = after
        }
        return false
    }

    static func count(_ needle: String, in text: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    @Test(arguments: Language.allCases)
    func everyPageIsInOneFrameAndInItsLanguage(language: Language) {
        let samples = Self.samples(language)
        #expect(samples.count >= 15)
        for sample in samples {
            let html = sample.html
            #expect(html.hasPrefix("<!doctype html>"), "\(sample.name)")
            #expect(html.contains("<html lang=\"\(language.rawValue)\">"), "\(sample.name)")
            #expect(html.contains("<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">"), "\(sample.name)")
            #expect(html.contains("<meta name=\"color-scheme\" content=\"light dark\">"), "\(sample.name)")
            #expect(html.contains("@media (prefers-color-scheme:dark)"), "\(sample.name)")
            #expect(Self.count("<h1>", in: html) == 1, "\(sample.name)")
            #expect(Self.hasHangul(html) == (language == .korean), "\(sample.name)")
            // Nothing is fetched from anywhere: no stylesheet, image, frame or font.
            for external in ["<link", "<img", "<iframe", "@import", "url(", " src="] {
                #expect(!html.contains(external), "\(sample.name) \(external)")
            }
            #expect(sample.headers["X-Content-Type-Options"] == "nosniff", "\(sample.name)")
        }
    }

    @Test(arguments: Language.allCases)
    func pagesWhereNoScriptMayRunHaveNoneAndSayItInTheirPolicy(language: Language) {
        for sample in Self.samples(language) where sample.forbidsScript {
            #expect(!sample.html.contains("<script"), "\(sample.name)")
            #expect(!Self.hasEventHandlerAttribute(sample.html), "\(sample.name)")
            #expect(sample.headers["Content-Security-Policy"] == Self.noScriptPolicy, "\(sample.name)")
        }
        let scripted = Self.samples(language).filter { !$0.forbidsScript }
        #expect(scripted.allSatisfy { $0.name.hasPrefix("phone-setup") })
        for sample in scripted {
            #expect(Self.count("<script", in: sample.html) == 1)
            #expect(sample.headers["Content-Security-Policy"]?.contains("script-src 'nonce-00000000000000000000000000000000'") == true)
        }
    }

    @Test func errorPagesSayWhatHappenedWhoSentThemWhatToDoAndHowToRetryInThatOrder() {
        for (language, sender, todo, retry) in [
            (Language.korean, "이 페이지는 사이트가 아니라 이 Mac 의 Proxy Switch 가 보냈어요.", "할 일", "다시 시도"),
            (Language.english, "This page came from Proxy Switch on this Mac, not from the site.", "What to do", "Try Again"),
        ] {
            for sample in Self.samples(language) where sample.name.hasPrefix("error-") {
                let html = sample.html
                let marks = ["<h1>", sender, "<h2>\(todo)</h2>", "<a class=\"button\" href=\"\">\(retry)</a>"].map { html.range(of: $0)?.lowerBound }
                #expect(marks.allSatisfy { $0 != nil }, "\(sample.name)")
                let found = marks.compactMap { $0 }
                #expect(found == found.sorted(), "\(sample.name)")
            }
        }
    }

    @Test func theUnusableCodePageNamesNeitherTheAppNorThisMac() {
        for language in Language.allCases {
            let page = Language.$bound.withValue(language) { PhonePage.unusableCode(deviceAllowed: false) }
            #expect(!page.html.contains("Proxy Switch"))
            #expect(!page.html.contains("href="))
            let paired = Language.$bound.withValue(language) { PhonePage.unusableCode(deviceAllowed: true) }
            #expect(paired.html.contains("href=\"/setup\""))
        }
    }

    /// A one-sided colour stripe, a gradient or a cast shadow reads as
    /// decoration: the pages keep to flat surfaces and plain marks.
    @Test func thePagesDrawNoStripeGradientOrCastShadow() {
        let style = PageFrame.style.rendered
        for banned in ["border-left", "border-right", "border-top", "border-bottom", "gradient(", "text-shadow"] {
            #expect(!style.contains(banned), "\(banned)")
        }
        // The quiet button's ring is an inset shadow; nothing casts one outward.
        #expect(style.components(separatedBy: "box-shadow:").dropFirst().allSatisfy { $0.hasPrefix("inset") })
    }

    @Test func theSetupPageOpensThePhonesOwnStepsAndShowsDoneOnlyWhenDone() {
        let pac = "http://192.168.0.10:9117/proxy.pac"
        let fresh = Language.$bound.withValue(.korean) {
            PhonePage.setup(pacURL: pac, platform: .android, progress: PhoneProgress(), nonce: "ab")
        }
        #expect(fresh.html.contains("<details open><summary>Android"))
        #expect(fresh.html.contains("<details><summary>iPhone"))
        #expect(fresh.html.contains(">\(pac)</code>"))
        #expect(fresh.html.contains("href=\"/proxy-switch-ca.cer\""))
        #expect(fresh.html.contains("<div id=\"finished\" class=\"finished\" hidden>"))
        #expect(fresh.html.contains("<p class=\"status\">다 됐어요</p>"))
        #expect(fresh.html.contains("Wi-Fi 프록시를 다시 ‘끔’으로 돌려요."))

        var done = PhoneProgress()
        for fact: PhoneProgress.Fact in [.pac, .tlsSucceeded] { done.note(fact) }
        let finished = Language.$bound.withValue(.english) { PhonePage.setup(pacURL: pac, platform: .other, progress: done, nonce: "ab") }
        #expect(finished.html.contains("<div id=\"finished\" class=\"finished\"><p class=\"status\">All set</p>"))
        // Neither platform is guessed: both stay folded.
        #expect(!finished.html.contains("<details open>"))

        var failed = PhoneProgress()
        for fact: PhoneProgress.Fact in [.pac, .proxied, .tlsFailed] { failed.note(fact) }
        #expect(!failed.isDone)
    }

    /// The open block an id or attribute starts, up to its first "</div>";
    /// nil when it is missing or carries hidden.
    static func shown(_ opening: String, in html: String) -> String? {
        guard let start = html.range(of: opening + ">") else { return nil }
        let rest = html[start.upperBound...]
        return String(rest[..<(rest.range(of: "</div>")?.lowerBound ?? rest.endIndex)])
    }

    static let pac = "http://192.168.0.10:9117/proxy.pac"

    static func setup(_ language: Language, _ facts: [PhoneProgress.Fact], platform: PhonePlatform = .iOS) -> String {
        var progress = PhoneProgress()
        for fact in facts { progress.note(fact) }
        return Language.$bound.withValue(language) {
            PhonePage.setup(pacURL: pac, platform: platform, progress: progress, nonce: "ab").html
        }
    }

    /// Where an iPhone keeps the profile and the trust switch, and how to get
    /// the certificate again, as the page must say them.
    static let iPhoneChecks: [(Language, profile: String, trust: String, again: String)] = [
        (.korean, "VPN 및 기기 관리", "설정 → 일반 → 정보 → 인증서 신뢰 설정", "Safari 에서 아래 ‘인증서 받기’를 눌러 내려받기를 허용"),
        (.english, "VPN &amp; Device Management", "Settings → General → About → Certificate Trust Settings", "in Safari, tap Get the Certificate below and allow the download"),
    ]

    @Test func anIPhoneThatDownloadedTheCertificateButFailedHTTPSSeesBothPlacesAndTheWayBack() throws {
        for (language, profile, trust, again) in Self.iPhoneChecks {
            let html = Self.setup(language, [.certificate, .pac, .tlsFailed])
            #expect(html.contains("<div id=\"tls-failed\" class=\"trouble\">"))
            let steps = try #require(Self.shown("<div data-certificate=\"seen\"", in: html))
            #expect(steps.contains(profile))
            #expect(steps.contains(trust))
            #expect(steps.localizedCaseInsensitiveContains(again))
            #expect(html.contains("<div data-certificate=\"unseen\" hidden>"))
            // A download is not an install: the line is no longer marked done.
            #expect(html.contains("<li data-step=\"certificate\" class=\"warn\">"))
            #expect(!html.contains("<div id=\"finished\" class=\"finished\">"))
        }
    }

    /// A phone that installed the certificate once, removed it, and paired
    /// again without downloading it: the engine saw no download.
    @Test func anIPhoneThatNeverDownloadedTheCertificateIsSentToGetItThenTrustIt() throws {
        for (language, _, trust, again) in Self.iPhoneChecks {
            let html = Self.setup(language, [.pac, .tlsFailed])
            let steps = try #require(Self.shown("<div data-certificate=\"unseen\"", in: html))
            let get = try #require(steps.range(of: again, options: .caseInsensitive))
            let trustAt = try #require(steps.range(of: trust))
            #expect(get.lowerBound < trustAt.lowerBound)
            #expect(html.contains("<div data-certificate=\"seen\" hidden>"))
            #expect(html.contains("<li data-step=\"certificate\" class=\"todo\">"))
            // The certificate is one tap away, inside the warning itself.
            let warning = try #require(html.range(of: "<div id=\"tls-failed\" class=\"trouble\">"))
            let end = try #require(html.range(of: "</section>", range: warning.upperBound..<html.endIndex))
            #expect(html[warning.upperBound..<end.lowerBound].contains("href=\"/proxy-switch-ca.cer\""))
        }
    }

    /// The menu that lists user certificates has another name on each
    /// maker's phone, so the page names none of them.
    @Test func anAndroidThatFailedHTTPSIsToldToFindItsInstalledCertificatesAndToInstallAgain() throws {
        for (language, place, varies, install) in [
            (Language.korean, "설치된 인증서를 보는 메뉴", "메뉴 이름은 기기마다 달라요", "CA 인증서로 설치"),
            (Language.english, "open the option that shows installed certificates", "Menu names vary by phone", "install it as a CA certificate"),
        ] {
            let html = Self.setup(language, [.certificate, .tlsFailed], platform: .android)
            let steps = try #require(Self.shown("<div data-certificate=\"seen\"", in: html))
            #expect(steps.contains(place))
            #expect(steps.contains(varies))
            #expect(steps.contains(install))
            #expect(!html.contains("VPN"))
            for name in ["사용자 인증서", "user certificates", "사용자 인증 정보", "User credentials"] { #expect(!steps.contains(name), "\(name)") }
        }
    }

    @Test func aLaterHTTPSSuccessClearsTheWarningAndShowsDone() {
        for language in Language.allCases {
            let html = Self.setup(language, [.certificate, .pac, .tlsFailed, .tlsSucceeded])
            #expect(html.contains("<div id=\"tls-failed\" class=\"trouble\" hidden>"))
            #expect(html.contains("<div id=\"finished\" class=\"finished\">"))
            #expect(html.contains("<li data-step=\"certificate\" class=\"done\">"))
        }
    }

    /// An app on the same phone that takes no user certificates, or pins its
    /// own, fails https after the browser worked; the page stays done.
    @Test func anHTTPSFailureAfterASuccessKeepsThePageDone() {
        for language in Language.allCases {
            let html = Self.setup(language, [.certificate, .pac, .tlsSucceeded, .tlsFailed])
            #expect(html.contains("<div id=\"tls-failed\" class=\"trouble\" hidden>"))
            #expect(html.contains("<div id=\"finished\" class=\"finished\">"))
            #expect(html.contains("<li data-step=\"certificate\" class=\"done\">"))
        }
    }

    @Test func noWarningShowsBeforeAnyHTTPSWasTried() {
        let html = Self.setup(.korean, [.certificate, .pac])
        #expect(html.contains("<div id=\"tls-failed\" class=\"trouble\" hidden>"))
        #expect(html.contains("<li data-step=\"certificate\" class=\"done\">"))
    }

    @Test func anIPhoneOutsideSafariIsAskedToOpenThePageInSafari() throws {
        let address = "http://192.168.0.10:9117/setup"
        var failed = PhoneProgress()
        failed.note(.tlsFailed)
        for (language, ask) in [(Language.korean, "Safari 로 다시 열어 주세요."), (Language.english, "Open this page in Safari.")] {
            let outside = Language.$bound.withValue(language) {
                PhonePage.setup(pacURL: Self.pac, platform: .iOS, progress: failed, nonce: "ab", safariAddress: address).html
            }
            let steps = try #require(outside.range(of: "<details open><summary>iPhone"))
            let firstAsk = try #require(outside.range(of: ask, range: steps.lowerBound..<outside.endIndex))
            let button = try #require(outside.range(of: "href=\"/proxy-switch-ca.cer\"", range: steps.lowerBound..<outside.endIndex))
            #expect(button.lowerBound < firstAsk.lowerBound)
            #expect(outside.contains(">\(address)</code>"))
            let inSafari = Self.setup(language, [.tlsFailed])
            #expect(!inSafari.contains(ask))
        }
    }

    @Test func valuesAreEscapedWhereverTheyGo() {
        let pages = [
            ErrorPage.cannotConnect(to: Self.payload, tried: [Self.payload], local: true),
            ErrorPage.certificateRejected(for: Self.payload),
            ErrorPage.badUpstream(Self.payload),
            ErrorPage.urlTooLongForRegex(rule: Self.payload, limit: 1),
            ErrorPage.regexTimedOut(rule: Self.payload),
            ErrorPage.noResponse(Self.payload, waitedMilliseconds: 1),
            ErrorPage.tlsTimedOut(Self.payload),
            PhonePage.setup(pacURL: Self.payload, platform: .iOS, progress: PhoneProgress(), nonce: "ab", safariAddress: Self.payload),
        ]
        for page in pages {
            #expect(page.html.contains(Self.escapedPayload))
            #expect(!page.html.contains("<img"))
        }
        let value = Self.payload
        let markup: HTML = "<p>\(value)</p>"
        #expect(markup.rendered == "<p>\(Self.escapedPayload)</p>")
        #expect(HTML.text(Self.payload).rendered == Self.escapedPayload)
    }

    @Test func everyTextColourReadsAtLeastFourAndAHalfToOne() {
        for (theme, palette) in [("light", PagePalette.light), ("dark", PagePalette.dark)] {
            for pair in palette.textPairs {
                #expect(pair.text.contrast(with: pair.background) >= 4.5, "\(theme) \(pair.name): \(pair.text.contrast(with: pair.background))")
            }
        }
    }

    /// The panel's brand colours and measures, as the app icon and panel show them.
    @Test func thePageStyleCarriesThePanelsColoursAndMeasures() {
        let style = PageFrame.style.rendered
        #expect(style.contains("--brand:#5C45CC"))
        #expect(style.contains("--brand:#8570F5"))
        #expect(style.contains("--card:#F7F7F7"))
        #expect(style.contains("--card:#1F1F1F"))
        #expect(style.contains("border-radius:20px"))
        #expect(style.contains("border-radius:8px"))
    }
}

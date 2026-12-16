import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

/// Finding 8: what the icon, the status line and the trust notification say
/// about the certificate.
@Suite struct CertificateStateTests {
    @Test func trustLostIsPostedOnlyAfterTheCertificateWasTrusted() {
        let lost = situation(.off, certificate: .incomplete([.certificateNotInKeychain, .sslTrustMissing]))
        let neverSetUp = situation(.off, certificate: .incomplete(OnboardingGap.allCases))
        #expect(AlertPicker.alerts(from: neverSetUp, to: lost, removingCertificate: false).isEmpty)
        #expect(AlertPicker.alerts(from: situation(.off, certificate: .unreadable("x")), to: lost, removingCertificate: false).isEmpty)
        #expect(AlertPicker.alerts(from: situation(.off, certificate: .ready), to: lost, removingCertificate: false) == [.trustLost])
        #expect(AlertPicker.alerts(from: situation(.off, certificate: .expiringSoon(daysLeft: 3)), to: lost, removingCertificate: false) == [.trustLost])
        #expect(AlertPicker.alerts(from: situation(.off, certificate: .expiringSoon(daysLeft: 3)), to: lost, removingCertificate: true).isEmpty)
    }

    // The coming end is a calm line: no problem, the icon as it is, no onboarding.
    @Test func anExpiringCAIsANoticeNotAProblem() {
        let soon = situation(.on, rules: [rule("a", "a.example.com", .local(port: 3000))], certificate: .expiringSoon(daysLeft: 12))
        #expect(soon.iconState == .on)
        #expect(soon.certificateProblem == nil)
        #expect(HeaderModel(soon).problem == nil)
        #expect(HeaderModel(soon).certificateExpiryLine == Copy.certificateExpiring(12))
        #expect(situation(.off, certificate: .expiringSoon(daysLeft: 0)).iconState == .off)
        #expect(HeaderModel(situation(.off, certificate: .ready)).certificateExpiryLine == nil)
        #expect(HeaderModel(situation(.off, certificate: .incomplete([.caExpired]))).certificateExpiryLine == nil)
        #expect(OnboardingPlan.firstStep(certificate: .expiringSoon(daysLeft: 0), finishedBefore: true) == nil)
        #expect(OnboardingPlan.canLeaveCertificate(.expiringSoon(daysLeft: 0)))
        #expect(OnboardingPlan.reopen(onboardingVisible: false, certificate: .expiringSoon(daysLeft: 0), finishedBefore: true) == .openPanel)
    }

    @Test func theDaysLeftAreWordedInBothLanguages() {
        let words = { (days: Int) in
            (Language.$bound.withValue(.korean) { Copy.certificateExpiring(days) },
             Language.$bound.withValue(.english) { Copy.certificateExpiring(days) })
        }
        #expect(words(12) == ("인증서가 12일 뒤 만료돼요", "The certificate expires in 12 days"))
        #expect(words(1) == ("인증서가 하루 뒤 만료돼요", "The certificate expires in 1 day"))
        #expect(words(0) == ("인증서가 24시간 안에 만료돼요", "The certificate expires within 24 hours"))
    }

    @Test func anExpiredCAWhileOnIsAProblem() {
        let expired = situation(.on, rules: [rule("a", "a.example.com", .local(port: 3000))], certificate: .incomplete([.caExpired]))
        #expect(expired.iconState == .problem)
        #expect(HeaderModel(expired).problem == Copy.caExpired)
        #expect(situation(.off, certificate: .incomplete([.caExpired])).iconState == .problem)
    }
}

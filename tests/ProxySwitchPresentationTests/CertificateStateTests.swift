import Foundation
import ProxySwitchControl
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
    }

    @Test func anExpiredCAWhileOnIsAProblem() {
        let expired = situation(.on, rules: [rule("a", "a.example.com", .local(port: 3000))], certificate: .incomplete([.caExpired]))
        #expect(expired.iconState == .problem)
        guard case .problem = HeaderModel(expired).line else { Issue.record("status line \(HeaderModel(expired).line)"); return }
        #expect(situation(.off, certificate: .incomplete([.caExpired])).iconState == .problem)
    }
}

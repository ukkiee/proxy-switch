import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

@Suite struct OnboardingPlanTests {
    @Test func theWindowOpensAtTheRightStep() {
        #expect(OnboardingPlan.firstStep(certificate: .ready, finishedBefore: false) == .intro)
        #expect(OnboardingPlan.firstStep(certificate: .incomplete(OnboardingGap.allCases), finishedBefore: false) == .intro)
        #expect(OnboardingPlan.firstStep(certificate: .ready, finishedBefore: true) == nil)
        #expect(OnboardingPlan.firstStep(certificate: .incomplete([.sslTrustMissing]), finishedBefore: true) == .certificate)
        #expect(OnboardingPlan.firstStep(certificate: .unreadable("keychain: -1"), finishedBefore: true) == .certificate)
    }

    @Test func reopeningFollowsTheLaunchRuleAndOtherwiseOpensThePanel() {
        let missing = CertificateStatus.incomplete([.sslTrustMissing])
        #expect(OnboardingPlan.reopen(onboardingVisible: false, certificate: .ready, finishedBefore: false) == .showOnboarding(.intro))
        #expect(OnboardingPlan.reopen(onboardingVisible: false, certificate: missing, finishedBefore: true) == .showOnboarding(.certificate))
        #expect(OnboardingPlan.reopen(onboardingVisible: false, certificate: .unreadable("keychain: -1"), finishedBefore: true)
            == .showOnboarding(.certificate))
        #expect(OnboardingPlan.reopen(onboardingVisible: false, certificate: .ready, finishedBefore: true) == .openPanel)
    }

    @Test func reopeningWithTheOnboardingWindowUpOnlyBringsItForward() {
        #expect(OnboardingPlan.reopen(onboardingVisible: true, certificate: .incomplete([.sslTrustMissing]), finishedBefore: false) == .raiseOnboarding)
        #expect(OnboardingPlan.reopen(onboardingVisible: true, certificate: .ready, finishedBefore: true) == .raiseOnboarding)
    }

    @Test func aRenewalEndsOnTheCertificateStepAndTheSetupMovesOn() {
        #expect(OnboardingPlan.afterCertificate(.setup) == .cli)
        #expect(OnboardingPlan.afterCertificate(.renewal) == nil)
    }

    @Test func tryingARenewalAgainRemovesTheOldCertificateOnlyWhileItIsStillThere() {
        let all: [CertificateSetupOutcome] = [.ready, .createFailed("x"), .trustDenied, .trustFailed("x"), .stillIncomplete([.sslTrustMissing]),
                                              .unreadable("x"), .oldCertificateNotRemoved("x")]
        for outcome in [nil] + all.map(Optional.some) {
            #expect(OnboardingPlan.certificateWork(.setup, after: outcome) == .make)
        }
        #expect(OnboardingPlan.certificateWork(.renewal, after: nil) == .renew)
        #expect(OnboardingPlan.certificateWork(.renewal, after: .oldCertificateNotRemoved("denied")) == .renew)
        for outcome in all where outcome != .oldCertificateNotRemoved("x") {
            #expect(OnboardingPlan.certificateWork(.renewal, after: outcome) == .make, "\(outcome)")
        }
    }

    @Test func onlyAReadyCertificateMovesOn() {
        #expect(OnboardingPlan.canLeaveCertificate(.ready))
        #expect(!OnboardingPlan.canLeaveCertificate(.incomplete([.sslTrustMissing])))
        #expect(!OnboardingPlan.canLeaveCertificate(.unreadable("x")))
    }
}

@Suite struct CertificateSetupWordsTests {
    @Test func aRefusedPromptHasItsWords() {
        #expect(CertificateSetupOutcome.trustDenied.message == Copy.certificateDenied)
        // In a renewal the old certificate is already gone by then.
        #expect(CertificateSetupOutcome.trustDenied.message(for: .renewal) == Copy.renewDenied)
    }
}

@Suite struct AlertTests {
    @Test func anEngineDeathIsPostedOnceAndOtherProblemsNever() {
        let before = situation(.on)
        let dead = situation(.problem, problem: .engineExited)
        #expect(AlertPicker.alerts(from: before, to: dead, removingCertificate: false) == [.engineExited(remaining: [])])
        #expect(AlertPicker.alerts(from: dead, to: dead, removingCertificate: false).isEmpty)
        for kind in Problem.Kind.allCases where kind != .engineExited {
            #expect(AlertPicker.alerts(from: before, to: situation(.problem, problem: kind), removingCertificate: false).isEmpty)
        }
    }

    @Test func eachLeftoverRestoreIsPostedOnce() {
        let one = Notice(kind: .leftoverRestored, services: ["Wi-Fi", "VPN"])
        let first = situation(.off, notices: [one])
        #expect(AlertPicker.alerts(from: situation(.off), to: first, removingCertificate: false) == [.leftoverRestored(services: ["Wi-Fi", "VPN"], remaining: [])])
        #expect(AlertPicker.alerts(from: first, to: first, removingCertificate: false).isEmpty)
        #expect(AlertPicker.alerts(from: nil, to: first, removingCertificate: false) == [.leftoverRestored(services: ["Wi-Fi", "VPN"], remaining: [])])
    }

    @Test func powerChangesAreNotPosted() {
        #expect(AlertPicker.alerts(from: situation(.on), to: situation(.off), removingCertificate: false).isEmpty)
        #expect(AlertPicker.alerts(from: situation(.off), to: situation(.turningOn), removingCertificate: false).isEmpty)
        #expect(AlertPicker.alerts(from: situation(.turningOn), to: situation(.on), removingCertificate: false).isEmpty)
    }

    @Test func trustGoingAwayIsPostedUnlessThePersonRemovedIt() {
        let ready = situation(.off, certificate: .ready)
        let lost = situation(.off, certificate: .incomplete([.sslTrustMissing]))
        #expect(AlertPicker.alerts(from: ready, to: lost, removingCertificate: false) == [.trustLost])
        #expect(AlertPicker.alerts(from: ready, to: lost, removingCertificate: true).isEmpty)
        #expect(AlertPicker.alerts(from: lost, to: lost, removingCertificate: false).isEmpty)
        #expect(AlertPicker.alerts(from: situation(.off, certificate: nil), to: lost, removingCertificate: false).isEmpty)
        #expect(AlertPicker.alerts(from: nil, to: lost, removingCertificate: false).isEmpty)
        let removed = situation(.off, certificate: .incomplete(OnboardingGap.allCases))
        #expect(AlertPicker.alerts(from: ready, to: removed, removingCertificate: false).isEmpty)
    }
}

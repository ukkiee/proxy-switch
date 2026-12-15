import Foundation
import ProxySwitchApplication
import ProxySwitchCore

public enum OnboardingStep: Int, CaseIterable, Sendable {
    case intro, certificate, cli
}

public enum OnboardingPlan {
    /// Where the onboarding window opens, or nil when it stays shut. A Mac
    /// that finished once and lost its certificate goes straight to the
    /// certificate step.
    public static func firstStep(certificate: CertificateStatus, finishedBefore: Bool) -> OnboardingStep? {
        guard finishedBefore else { return .intro }
        return certificate == .ready ? nil : .certificate
    }

    /// The certificate step is required: only a ready certificate moves on.
    public static func canLeaveCertificate(_ status: CertificateStatus) -> Bool {
        status == .ready
    }

    /// What opening the app again (Finder, `open`) does while it runs. The
    /// launch decision is made only once, so a launch with no window (pxs
    /// starts the app in the background) is answered here with the same rule.
    public static func reopen(onboardingVisible: Bool, certificate: CertificateStatus, finishedBefore: Bool) -> ReopenResponse {
        // The step it is on stays: the person may be halfway through it.
        if onboardingVisible { return .raiseOnboarding }
        if let step = firstStep(certificate: certificate, finishedBefore: finishedBefore) { return .showOnboarding(step) }
        return .openPanel
    }
}

public enum ReopenResponse: Equatable, Sendable {
    case raiseOnboarding
    case showOnboarding(OnboardingStep)
    case openPanel
}

extension CertificateSetupOutcome {
    public var message: String? {
        switch self {
        case .ready: nil
        case .createFailed(let detail): Copy.certificateCreateFailed(detail)
        case .trustDenied: Copy.certificateDenied
        case .trustFailed(let detail): Copy.certificateTrustFailed(detail)
        case .stillIncomplete(let gaps): Copy.certificateStillIncomplete(gaps.map(Copy.gap).joined(separator: ", "))
        case .unreadable(let reason): Copy.certificateUnreadable(reason)
        case .oldCertificateNotRemoved(let detail): Copy.certificateOldNotRemoved(detail)
        }
    }
}

import Foundation
import ProxySwitchApplication
import ProxySwitchCore

public enum OnboardingStep: Int, CaseIterable, Sendable {
    case intro, certificate, cli
}

/// Why the onboarding window is open.
public enum OnboardingPurpose: Equatable, Sendable {
    /// First setup, or a certificate that went missing.
    case setup
    /// "Renew" from the expiry notice: the certificate in use is replaced,
    /// and the window ends on the certificate step.
    case renewal
}

/// What the certificate step's button runs.
public enum CertificateWork: Equatable, Sendable {
    /// `CertificateSetup.run()`: makes what is missing, keeps what is usable.
    case make
    /// `CertificateSetup.renew()`: removes the certificate in use first.
    case renew
}

public enum OnboardingPlan {
    /// Where the onboarding window opens, or nil when it stays shut. A Mac
    /// that finished once and lost its certificate goes straight to the
    /// certificate step.
    public static func firstStep(certificate: CertificateStatus, finishedBefore: Bool) -> OnboardingStep? {
        guard finishedBefore else { return .intro }
        return certificate.isUsable ? nil : .certificate
    }

    /// Where a finished certificate step goes; nil closes the window. A
    /// renewal ends there: the CLI step belongs to the first setup.
    public static func afterCertificate(_ purpose: OnboardingPurpose) -> OnboardingStep? {
        switch purpose {
        case .setup: .cli
        case .renewal: nil
        }
    }

    /// What the certificate step's button runs, given how the last attempt
    /// ended (nil: none has run, or routing could not be turned off first).
    /// A renewal that stopped before the old certificate went is started
    /// again; past that point the old one is gone, so only what is missing
    /// is made, without another new certificate.
    public static func certificateWork(_ purpose: OnboardingPurpose, after outcome: CertificateSetupOutcome?) -> CertificateWork {
        guard purpose == .renewal else { return .make }
        switch outcome {
        case nil, .oldCertificateNotRemoved: return .renew
        case .ready, .createFailed, .trustDenied, .trustFailed, .stillIncomplete, .unreadable: return .make
        }
    }

    /// The certificate step is required: only a usable certificate moves on.
    public static func canLeaveCertificate(_ status: CertificateStatus) -> Bool {
        status.isUsable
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
    public var message: String? { message(for: .setup) }

    public func message(for purpose: OnboardingPurpose) -> String? {
        switch self {
        case .ready: nil
        case .createFailed(let detail): Copy.certificateCreateFailed(detail)
        case .trustDenied: purpose == .renewal ? Copy.renewDenied : Copy.certificateDenied
        case .trustFailed(let detail): Copy.certificateTrustFailed(detail)
        case .stillIncomplete(let gaps): Copy.certificateStillIncomplete(gaps.map(Copy.gap).joined(separator: ", "))
        case .unreadable(let reason): Copy.certificateUnreadable(reason)
        case .oldCertificateNotRemoved(let detail): Copy.certificateOldNotRemoved(detail)
        }
    }
}

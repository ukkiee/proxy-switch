import Foundation
import ProxySwitchApplication
import Security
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

/// The result of asking the keychain to change trust.
public enum TrustChange: Equatable, Sendable {
    case done
    /// The person cancelled or refused the password prompt.
    case denied
    case failed(String)
}

/// User-domain SSL trust for one certificate, in the login keychain. Never the
/// admin domain: no password for the system keychain, no helper.
public protocol TrustStore: Sendable {
    /// Adds the certificate to the login keychain (one already there is fine)
    /// and sets user-domain trust as an SSL root. macOS asks the person.
    func install(certificateDER: Data) async -> TrustChange
    /// Removes the user-domain trust setting and the keychain item. Missing
    /// ones are not failures.
    func remove(certificateDER: Data) async -> TrustChange
}

public enum CertificateSetupOutcome: Equatable, Sendable {
    case ready
    case createFailed(String)
    case trustDenied
    case trustFailed(String)
    /// Trust went through but the state read back is still not ready.
    case stillIncomplete([OnboardingGap])
    case unreadable(String)
    /// The old CA's trust could not be removed, so its files were kept and
    /// no new CA was made.
    case oldCertificateNotRemoved(String)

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

public enum CertificateRemovalOutcome: Equatable, Sendable {
    case removed
    case incomplete(String)
}

/// Makes the CA with the bundled `pxs ca create` (the app links no
/// certificate library), trusts it, and judges by reading the state back.
public struct CertificateSetup: Sendable {
    let paths: ControlPaths
    let pxs: String
    let commands: any CommandRunner
    let fileSystem: any FileSystem
    let trust: any TrustStore
    let inspector: CertificateInspector

    public init(paths: ControlPaths, pxs: String, commands: any CommandRunner, fileSystem: any FileSystem, trust: any TrustStore,
                inspector: CertificateInspector) {
        self.paths = paths
        self.pxs = pxs
        self.commands = commands
        self.fileSystem = fileSystem
        self.trust = trust
        self.inspector = inspector
    }

    public func run() async -> CertificateSetupOutcome {
        switch inspector.status() {
        case .ready:
            return .ready
        case .unreadable(let reason):
            return .unreadable(reason)
        case .incomplete(let gaps):
            if gaps.contains(.caKeyMissing) || gaps.contains(.caCertificateMissing) || gaps.contains(.caExpired) {
                // `pxs ca create` refuses a folder holding any CA file, and a
                // certificate without its key, or past its date, is of no use:
                // clear it, trust included, and make a new one. The files go
                // only after the keychain let go: they are what names the CA.
                // Removal runs even when the login keychain lacks the item: the
                // user-domain trust setting is not tied to that item.
                switch storedCertificate() {
                case .none: break
                case .unclear(let reason): return .oldCertificateNotRemoved(reason)
                case .der(let old):
                    switch await trust.remove(certificateDER: old) {
                    case .done: break
                    case .denied: return .oldCertificateNotRemoved("denied")
                    case .failed(let detail): return .oldCertificateNotRemoved(detail)
                    }
                }
                removeFiles()
                if let failure = await create() { return .createFailed(failure) }
            }
        }
        guard let der = certificateDER() else { return .createFailed(paths.caCertificate) }
        switch await trust.install(certificateDER: der) {
        case .done: break
        case .denied: return .trustDenied
        case .failed(let detail): return .trustFailed(detail)
        }
        switch inspector.status() {
        case .ready: return .ready
        case .incomplete(let gaps): return .stillIncomplete(gaps)
        case .unreadable(let reason): return .unreadable(reason)
        }
    }

    /// Trust setting, keychain item, then CA files. The caller turns routing
    /// off first. A refused or failed keychain change keeps every file, so
    /// the same call can be tried again.
    public func remove() async -> CertificateRemovalOutcome {
        switch storedCertificate() {
        case .none: break
        case .unclear(let reason): return .incomplete(reason)
        case .der(let der):
            switch await trust.remove(certificateDER: der) {
            case .done: break
            case .denied: return .incomplete("denied")
            case .failed(let detail): return .incomplete(detail)
            }
        }
        removeFiles()
        return somethingToRemove() ? .incomplete("CA files remain") : .removed
    }

    /// The state read now, for leaving the certificate step.
    public func currentStatus() -> CertificateStatus {
        inspector.status()
    }

    /// Any CA file left (one that does not read counts as left), so the
    /// settings screen still offers removal.
    public func somethingToRemove() -> Bool {
        [paths.caKey, paths.caCertificate, paths.caCertificateDER].contains { path in
            do throws(FileReadFailure) {
                _ = try fileSystem.read(path)
                return true
            } catch {
                if case .notFound = error { return false }
                return true
            }
        }
    }

    /// Key generation takes well under a second; this only stops a hung run.
    static let caCreateDeadline = Duration.seconds(30)

    private func create() async -> String? {
        do throws(CommandFailure) {
            let output = try await commands.run(pxs, ["ca", "create", "--ca-dir", paths.caDirectory], deadline: Self.caCreateDeadline)
            guard output.exitCode == 0 else {
                let said = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                return "exit \(output.exitCode)" + (said.isEmpty ? "" : ": " + said)
            }
            return nil
        } catch {
            switch error {
            case .launchFailed(let detail): return detail
            case .timedOut(_, _, let deadline): return "pxs ca create did not finish within \(deadline)"
            }
        }
    }

    enum StoredCertificate: Equatable {
        case none
        case der(Data)
        /// The files do not say which certificate is the CA; nothing may be
        /// removed by them, since they are what names it.
        case unclear(String)
    }

    /// The CA the files name, for removing its trust: the PEM's certificate,
    /// or the DER copy when the PEM is gone or broken. When both hold a
    /// certificate and they differ, or a file does not read, which one the
    /// keychain holds is unknown.
    func storedCertificate() -> StoredCertificate {
        func contents(_ path: String) -> Result<Data?, FileReadFailure> {
            do throws(FileReadFailure) { return .success(try fileSystem.read(path)) } catch {
                if case .notFound = error { return .success(nil) }
                return .failure(error)
            }
        }
        let pem: Data?
        let copy: Data?
        switch (contents(paths.caCertificate), contents(paths.caCertificateDER)) {
        case (.failure(let failure), _): return .unclear("\(paths.caCertificate): \(failure)")
        case (_, .failure(let failure)): return .unclear("\(paths.caCertificateDER): \(failure)")
        case (.success(let a), .success(let b)):
            pem = a.flatMap(CertificateInspector.der(fromPEM:))
            copy = b.flatMap { $0.isEmpty ? nil : $0 }
        }
        func isCertificate(_ der: Data?) -> Bool { der.map { SecCertificateCreateWithData(nil, $0 as CFData) != nil } ?? false }
        if isCertificate(pem), isCertificate(copy), pem != copy {
            return .unclear("ca-cert.pem and ca-cert.der hold different certificates")
        }
        let chosen = isCertificate(pem) ? pem : isCertificate(copy) ? copy : pem ?? copy
        return chosen.map(StoredCertificate.der) ?? .none
    }

    /// From the PEM file, or from the DER copy when the PEM is gone or broken.
    private func certificateDER() -> Data? {
        if let pem = try? fileSystem.read(paths.caCertificate), let der = CertificateInspector.der(fromPEM: pem) { return der }
        guard let der = try? fileSystem.read(paths.caCertificateDER), !der.isEmpty else { return nil }
        return der
    }

    private func removeFiles() {
        for path in [paths.caKey, paths.caCertificate, paths.caCertificateDER] { fileSystem.remove(path) }
    }
}

import Foundation
import ProxySwitchCore
import Security

/// One missing piece of onboarding, in the order onboarding fixes them.
public enum OnboardingGap: String, Codable, CaseIterable, Sendable {
    case caKeyMissing
    case caCertificateMissing
    /// Past its notValidAfter: browsers refuse what it signs, so onboarding
    /// makes a new CA.
    case caExpired
    /// The CA certificate is not in the keychain.
    case certificateNotInKeychain
    /// In the keychain, without the user-domain SSL trust setting.
    case sslTrustMissing
}

public enum CertificateStatus: Equatable, Sendable {
    case ready
    /// Ready, with `CertificateInspector.expiryNoticeDays` or fewer whole
    /// days (24 hours each, counted down) before its notValidAfter. It works
    /// as `.ready` does: only the notice differs.
    case expiringSoon(daysLeft: Int)
    case incomplete([OnboardingGap])
    /// Something could not be read, so the state is unknown.
    case unreadable(String)

    /// The CA is there, in date and trusted: turning on and onboarding let it through.
    public var isUsable: Bool {
        switch self {
        case .ready, .expiringSoon: true
        case .incomplete, .unreadable: false
        }
    }
}

/// Reads the CA files and the keychain. Writes nothing.
public struct CertificateInspector: Sendable {
    /// From this many whole days before its end, a usable CA reads as `.expiringSoon`.
    public static let expiryNoticeDays = 30
    static let secondsPerDay: TimeInterval = 24 * 3600

    let fileSystem: any FileSystem
    let trust: any TrustReader
    let paths: ControlPaths
    let now: @Sendable () -> Date

    public init(fileSystem: any FileSystem, trust: any TrustReader, paths: ControlPaths, now: @escaping @Sendable () -> Date = Date.init) {
        self.fileSystem = fileSystem
        self.trust = trust
        self.paths = paths
        self.now = now
    }

    public func status() -> CertificateStatus {
        var gaps: [OnboardingGap] = []
        switch read(paths.caKey) {
        case .success: break
        case .failure(.notFound): gaps.append(.caKeyMissing)
        case .failure(.failed(let code)): return .unreadable("\(paths.caKey): \(String(cString: strerror(code)))")
        }
        let certificate: Data
        switch read(paths.caCertificate) {
        case .success(let data): certificate = data
        case .failure(.notFound):
            gaps += [.caCertificateMissing, .certificateNotInKeychain, .sslTrustMissing]
            return .incomplete(gaps)
        case .failure(.failed(let code)): return .unreadable("\(paths.caCertificate): \(String(cString: strerror(code)))")
        }
        guard let der = Self.der(fromPEM: certificate) else { return .unreadable("\(paths.caCertificate): not a PEM certificate") }
        guard let parsed = SecCertificateCreateWithData(nil, der as CFData),
              let notAfter = SecCertificateCopyNotValidAfterDate(parsed) as Date?
        else { return .unreadable("\(paths.caCertificate): not a certificate with an expiry date") }
        let secondsLeft = notAfter.timeIntervalSince(now())
        if secondsLeft <= 0 { gaps.append(.caExpired) }
        switch trust.lookup(certificateDER: der) {
        case .trustedForSSL: break
        case .inKeychainWithoutSSLTrust: gaps.append(.sslTrustMissing)
        case .notInKeychain: gaps += [.certificateNotInKeychain, .sslTrustMissing]
        case .lookupFailed(let reason): return .unreadable("keychain: \(reason)")
        }
        guard gaps.isEmpty else { return .incomplete(gaps) }
        let daysLeft = Int(secondsLeft / Self.secondsPerDay)
        return daysLeft <= Self.expiryNoticeDays ? .expiringSoon(daysLeft: daysLeft) : .ready
    }

    private func read(_ path: String) -> Result<Data, FileReadFailure> {
        do { return .success(try fileSystem.read(path)) } catch { return .failure(error) }
    }

    /// The first CERTIFICATE block of a PEM file.
    public static func der(fromPEM data: Data) -> Data? {
        let text = String(decoding: data, as: UTF8.self)
        guard let begin = text.range(of: "-----BEGIN CERTIFICATE-----"),
              let end = text.range(of: "-----END CERTIFICATE-----", range: begin.upperBound..<text.endIndex)
        else { return nil }
        let body = text[begin.upperBound..<end.lowerBound].filter { !$0.isWhitespace }
        return Data(base64Encoded: String(body))
    }
}

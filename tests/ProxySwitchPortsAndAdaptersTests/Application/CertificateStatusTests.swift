import Foundation
import ProxySwitchCore
import ProxySwitchEngine
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication

@Suite struct CertificateStatusTests {
    let paths = ControlPaths(directory: "/fake")

    func status(key: Bool, certificate: Bool, trust: TrustLookup) -> CertificateStatus {
        let fs = FakeFileSystem()
        if key { fs.put(paths.caKey, "key") }
        if certificate { fs.put(paths.caCertificate, testCertificatePEM) }
        return CertificateInspector(fileSystem: fs, trust: FakeTrust(answer: trust), paths: paths).status()
    }

    @Test func eachMissingPieceIsNamed() {
        #expect(status(key: true, certificate: true, trust: .trustedForSSL) == .ready)
        #expect(status(key: true, certificate: true, trust: .inKeychainWithoutSSLTrust) == .incomplete([.sslTrustMissing]))
        #expect(status(key: true, certificate: true, trust: .notInKeychain) == .incomplete([.certificateNotInKeychain, .sslTrustMissing]))
        #expect(status(key: false, certificate: true, trust: .trustedForSSL) == .incomplete([.caKeyMissing]))
        #expect(status(key: true, certificate: false, trust: .trustedForSSL) == .incomplete([.caCertificateMissing, .certificateNotInKeychain, .sslTrustMissing]))
    }

    @Test func unreadableStateIsNotAGap() {
        guard case .unreadable = status(key: true, certificate: true, trust: .lookupFailed("-25300")) else {
            Issue.record("read as a gap")
            return
        }
        let fs = FakeFileSystem()
        fs.put(paths.caKey, "key")
        fs.put(paths.caCertificate, "not pem")
        guard case .unreadable = CertificateInspector(fileSystem: fs, trust: FakeTrust(answer: .trustedForSSL), paths: paths).status() else {
            Issue.record("read as fine")
            return
        }
    }

    // An expired CA cannot sign anything a browser accepts: onboarding makes a new one.
    @Test func anExpiredCAIsItsOwnGap() throws {
        let folder = shortTemporaryFolder()
        let paths = ControlPaths(directory: folder)
        _ = try CertificateAuthority.create(in: paths.caDirectory, now: Date().addingTimeInterval(-3 * 365 * 24 * 3600))
        let status = CertificateInspector(fileSystem: LocalFileSystem(), trust: FakeTrust(answer: .trustedForSSL), paths: paths).status()
        #expect(status == .incomplete([.caExpired]))
        let fresh = ControlPaths(directory: shortTemporaryFolder())
        _ = try CertificateAuthority.create(in: fresh.caDirectory)
        #expect(CertificateInspector(fileSystem: LocalFileSystem(), trust: FakeTrust(answer: .trustedForSSL), paths: fresh).status() == .ready)
    }

    /// Reads this Mac's keychain (no writes): a CA made just now is not in it.
    @Test func keychainReaderFindsNothingForAFreshCA() throws {
        let folder = shortTemporaryFolder() + "/ca"
        _ = try CertificateAuthority.create(in: folder)
        let pem = try LocalFileSystem().read(folder + "/ca-cert.pem")
        let der = try #require(CertificateInspector.der(fromPEM: pem))
        #expect(KeychainTrustReader().lookup(certificateDER: der) == .notInKeychain)
    }
}

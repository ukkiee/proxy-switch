import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

/// The CA files name the certificate whose trust is removed; when they do
/// not agree, nothing is removed by them.
@Suite struct CertificateFilesDisagreeTests {
    let paths = ControlPaths(directory: "/settings")

    /// Another real certificate, different from `FakeCACreate`'s.
    static let otherDER = CertificateInspector.der(fromPEM: Data("""
-----BEGIN CERTIFICATE-----
MIIBgzCCASqgAwIBAgIUP4UxnOny253BCvWk8z4ZXN9netIwCgYIKoZIzj0EAwIw
JzElMCMGA1UEAwwcUHJveHkgU3dpdGNoIFRlc3QgRml4dHVyZSBDQTAgFw0yNjEy
MTQxNTI0MTlaGA8yMTI2MTEyMDE1MjQxOVowJzElMCMGA1UEAwwcUHJveHkgU3dp
dGNoIFRlc3QgRml4dHVyZSBDQTBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABEH7
XvbFwBD5pIPJMMHSzEkqeLWQkSXAP1+IUWB+K5ixvRYdUwp7xFEW+01SjAtKByla
d2uuFZbu50gsgkKxVVWjMjAwMB0GA1UdDgQWBBQnlQFLWRECOztsJiHoKBEeOV5W
0TAPBgNVHRMBAf8EBTADAQH/MAoGCCqGSM49BAMCA0cAMEQCIB0dQAnAblezPIS6
EMOEXxWE7kHKWUK6MpIt3tLMOv4SAiBv9VkMyq+WfRU5Nl9oMQepKqKQ7BAEOKFo
0v+bXkxK3Q==
-----END CERTIFICATE-----
""".utf8))!

    func parts() -> (MemoryFiles, FakeKeychain, CertificateSetup) {
        let files = MemoryFiles()
        let keychain = FakeKeychain()
        let setup = CertificateSetup(paths: paths, pxs: "/bundle/pxs", commands: FakeCACreate(files: files, paths: paths), fileSystem: files,
                                     trust: keychain, inspector: CertificateInspector(fileSystem: files, trust: keychain, paths: paths))
        return (files, keychain, setup)
    }

    @Test func aPEMAndADEROfDifferentCertificatesKeepEverything() async throws {
        let (files, keychain, setup) = parts()
        files.put(paths.caKey, "key")
        files.put(paths.caCertificate, FakeCACreate.pem)
        try files.write(Self.otherDER, to: paths.caCertificateDER)
        keychain.trust(FakeCACreate.der)
        keychain.trust(Self.otherDER)
        guard case .incomplete(let reason) = await setup.remove() else { Issue.record("removed by files that disagree"); return }
        #expect(reason.contains("different"))
        #expect(keychain.removals == 0)
        #expect(files.has(paths.caKey) && files.has(paths.caCertificate) && files.has(paths.caCertificateDER))
        #expect(keychain.lookup(certificateDER: FakeCACreate.der) == .trustedForSSL)
        #expect(keychain.lookup(certificateDER: Self.otherDER) == .trustedForSSL)
    }

    @Test func aPEMAndADEROfTheSameCertificateAreRemoved() async throws {
        let (files, keychain, setup) = parts()
        files.put(paths.caKey, "key")
        files.put(paths.caCertificate, FakeCACreate.pem)
        try files.write(FakeCACreate.der, to: paths.caCertificateDER)
        keychain.trust(FakeCACreate.der)
        #expect(await setup.remove() == .removed)
        #expect(keychain.lookup(certificateDER: FakeCACreate.der) == .notInKeychain)
    }

    @Test func aTimedOutWriteNamesWhatItLeftBehind() {
        let left = RestoreSummary(outcome: .incomplete, restored: ["Wi-Fi"], remaining: ["Ethernet"], services: [:], error: nil)
        let error = ControlError(.systemProxyTimedOut, "x", detail: .object(["restore": left.json]))
        let words = Copy.failure(error)
        #expect(!words.contains("되돌렸어요"))
        #expect(words.contains("Ethernet"))
        #expect(words.contains("pxs restore"))
        let back = RestoreSummary(outcome: .complete, restored: ["Wi-Fi"], remaining: [], services: [:], error: nil)
        #expect(Copy.failure(ControlError(.systemProxyTimedOut, "x", detail: .object(["restore": back.json]))) == Copy.failure(.systemProxyTimedOut))
    }
}

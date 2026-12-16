import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import Testing

/// Finding 3: the CA files stay until the keychain has let go of the CA, so a
/// refused or failed removal can be tried again.
@Suite struct CertificateRemovalTests {
    let paths = ControlPaths(directory: "/settings")

    func parts(now: Date = Date()) -> (MemoryFiles, FakeKeychain, FakeCACreate, CertificateSetup) {
        let files = MemoryFiles()
        let keychain = FakeKeychain()
        let pxs = FakeCACreate(files: files, paths: paths)
        let setup = CertificateSetup(paths: paths, pxs: "/bundle/pxs", commands: pxs, fileSystem: files, trust: keychain,
                                     inspector: CertificateInspector(fileSystem: files, trust: keychain, paths: paths, now: { now }))
        return (files, keychain, pxs, setup)
    }

    @Test func aRefusedRemovalKeepsTheFilesAndATryAgainRemovesEverything() async throws {
        let (files, keychain, _, setup) = parts()
        #expect(await setup.run() == .ready)
        try files.write(FakeCACreate.der, to: paths.caCertificateDER)
        keychain.removeAnswer = .denied
        guard case .incomplete(let reason) = await setup.remove() else { Issue.record("removed while the keychain refused"); return }
        #expect(reason.contains("denied"))
        #expect(files.has(paths.caKey) && files.has(paths.caCertificate) && files.has(paths.caCertificateDER))
        #expect(keychain.lookup(certificateDER: FakeCACreate.der) == .trustedForSSL)

        keychain.removeAnswer = .done
        #expect(await setup.remove() == .removed)
        #expect(keychain.lookup(certificateDER: FakeCACreate.der) == .notInKeychain)
        #expect(!files.has(paths.caKey) && !files.has(paths.caCertificate) && !files.has(paths.caCertificateDER))
    }

    @Test func anExpiredCAWhoseRemovalIsRefusedIsNotReplaced() async throws {
        // The fixture runs to 2126; reading it from 2200 makes it expired.
        let (files, keychain, pxs, setup) = parts(now: Date(timeIntervalSince1970: 7_258_118_400))
        files.put(paths.caKey, "old key")
        files.put(paths.caCertificate, FakeCACreate.pem)
        keychain.trust(FakeCACreate.der)
        keychain.removeAnswer = .failed
        let outcome = await setup.run()
        #expect(outcome != .ready)
        #expect(pxs.calls.isEmpty)
        #expect(files.has(paths.caKey) && files.has(paths.caCertificate))
        #expect(String(decoding: try files.read(paths.caKey), as: UTF8.self) == "old key")
        #expect(keychain.lookup(certificateDER: FakeCACreate.der) == .trustedForSSL)
    }

    @Test func theCertificateIsFoundFromTheDERFileWhenThePEMIsGone() async throws {
        let (files, keychain, _, setup) = parts()
        files.put(paths.caKey, "key")
        try files.write(FakeCACreate.der, to: paths.caCertificateDER)
        keychain.trust(FakeCACreate.der)
        #expect(await setup.remove() == .removed)
        #expect(keychain.removals == 1)
        #expect(keychain.lookup(certificateDER: FakeCACreate.der) == .notInKeychain)
        #expect(!files.has(paths.caKey) && !files.has(paths.caCertificateDER))
    }

    /// A day before the fixture's end (2126-11-20T10:44:59Z): in date, inside the notice.
    static let dayBeforeEnd = ISO8601DateFormatter().date(from: "2126-11-19T10:44:59Z")!

    func stillValidCA() throws -> (MemoryFiles, FakeKeychain, FakeCACreate, CertificateSetup) {
        let (files, keychain, pxs, setup) = parts(now: Self.dayBeforeEnd)
        files.put(paths.caKey, "old key")
        files.put(paths.caCertificate, FakeCACreate.pem)
        try files.write(FakeCACreate.der, to: paths.caCertificateDER)
        keychain.trust(FakeCACreate.der)
        return (files, keychain, pxs, setup)
    }

    @Test func renewingACAStillInDateRemovesItsTrustThenMakesAndTrustsANewOne() async throws {
        let (files, keychain, pxs, setup) = try stillValidCA()
        #expect(setup.currentStatus() == .expiringSoon(daysLeft: 1))
        // Onboarding's own path leaves a usable CA as it is.
        #expect(await setup.run() == .ready)
        #expect(pxs.calls.isEmpty && keychain.removals == 0)

        #expect(await setup.renew() == .ready)
        #expect(keychain.removals == 1)
        #expect(pxs.calls == [["/bundle/pxs", "ca", "create", "--ca-dir", paths.caDirectory]])
        // Trusted at the end with one install after one removal: the removal came first.
        #expect(keychain.installs == 1)
        #expect(keychain.lookup(certificateDER: FakeCACreate.der) == .trustedForSSL)
        #expect(String(decoding: try files.read(paths.caKey), as: UTF8.self) == "key")
        #expect(!files.has(paths.caCertificateDER))
    }

    @Test func aRefusedRenewalKeepsTheOldCAAndMakesNothing() async throws {
        let (files, keychain, pxs, setup) = try stillValidCA()
        keychain.removeAnswer = .denied
        #expect(await setup.renew() == .oldCertificateNotRemoved("denied"))
        #expect(pxs.calls.isEmpty && keychain.installs == 0)
        #expect(String(decoding: try files.read(paths.caKey), as: UTF8.self) == "old key")
        #expect(files.has(paths.caCertificate) && files.has(paths.caCertificateDER))
        #expect(setup.currentStatus() == .expiringSoon(daysLeft: 1))
    }

    @Test func removalStaysOfferedWhileAnyCAFileIsLeft() async throws {
        let (files, _, _, setup) = parts()
        #expect(!setup.somethingToRemove())
        try files.write(FakeCACreate.der, to: paths.caCertificateDER)
        #expect(setup.somethingToRemove())
        files.remove(paths.caCertificateDER)
        files.put(paths.caKey, "key")
        #expect(setup.somethingToRemove())
    }
}

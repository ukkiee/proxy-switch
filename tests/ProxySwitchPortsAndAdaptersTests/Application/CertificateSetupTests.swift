import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import Testing

@Suite struct CertificateSetupTests {
    let paths = ControlPaths(directory: "/settings")

    func parts() -> (MemoryFiles, FakeKeychain, FakeCACreate, CertificateSetup) {
        let files = MemoryFiles()
        let keychain = FakeKeychain()
        let pxs = FakeCACreate(files: files, paths: paths)
        let setup = CertificateSetup(paths: paths, pxs: "/bundle/pxs", commands: pxs, fileSystem: files, trust: keychain,
                                     inspector: CertificateInspector(fileSystem: files, trust: keychain, paths: paths))
        return (files, keychain, pxs, setup)
    }

    @Test func aFreshMacGetsACAThenTrustAndIsReadByTheInspector() async {
        let (_, keychain, pxs, setup) = parts()
        #expect(await setup.run() == .ready)
        #expect(pxs.calls == [["/bundle/pxs", "ca", "create", "--ca-dir", "/settings/ca"]])
        #expect(keychain.installs == 1)
    }

    @Test func aRefusedPromptSaysSoAndATryAgainWorks() async {
        let (_, keychain, pxs, setup) = parts()
        keychain.installAnswer = .denied
        #expect(await setup.run() == .trustDenied)
        keychain.installAnswer = .done
        #expect(await setup.run() == .ready)
        #expect(pxs.calls.count == 1, "the CA made on the first try is kept")
    }

    @Test func aFailedCreateReportsTheExitCode() async {
        let (_, keychain, pxs, setup) = parts()
        pxs.exitCode = 23
        guard case .createFailed(let detail) = await setup.run() else {
            Issue.record("expected createFailed")
            return
        }
        #expect(detail.hasPrefix("exit 23"))
        #expect(keychain.installs == 0)
    }

    @Test func trustThatDidNotTakeIsNotCalledReady() async {
        let (_, keychain, _, setup) = parts()
        keychain.installHasNoEffect = true
        #expect(await setup.run() == .stillIncomplete([.certificateNotInKeychain, .sslTrustMissing]))
    }

    @Test func lostTrustIsSetAgainWithoutANewCA() async {
        let (files, keychain, pxs, setup) = parts()
        files.put(paths.caKey, "key")
        files.put(paths.caCertificate, FakeCACreate.pem)
        #expect(await setup.run() == .ready)
        #expect(pxs.calls.isEmpty)
        #expect(keychain.installs == 1)
    }

    @Test func aCertificateWithoutItsKeyIsClearedAndMadeAgain() async {
        let (files, keychain, pxs, setup) = parts()
        files.put(paths.caCertificate, FakeCACreate.pem)
        files.put(paths.caCertificateDER, "der")
        keychain.trust(FakeCACreate.der)
        #expect(await setup.run() == .ready)
        #expect(keychain.removals == 1)
        #expect(pxs.calls.count == 1)
    }

    @Test func anExpiredCAIsUntrustedRemovedAndMadeAgain() async {
        let files = MemoryFiles()
        let keychain = FakeKeychain()
        let pxs = FakeCACreate(files: files, paths: paths)
        // The fixture runs to 2126; reading it from 2200 makes it expired.
        let later = Date(timeIntervalSince1970: 7_258_118_400)
        let setup = CertificateSetup(paths: paths, pxs: "/bundle/pxs", commands: pxs, fileSystem: files, trust: keychain,
                                     inspector: CertificateInspector(fileSystem: files, trust: keychain, paths: paths, now: { later }))
        files.put(paths.caKey, "key")
        files.put(paths.caCertificate, FakeCACreate.pem)
        keychain.trust(FakeCACreate.der)
        #expect(await setup.run() == .stillIncomplete([.caExpired]))
        #expect(keychain.removals == 1)
        #expect(pxs.calls.count == 1)
    }

    @Test func removalTakesTrustAndFiles() async {
        let (files, keychain, _, setup) = parts()
        #expect(await setup.run() == .ready)
        files.put(paths.caCertificateDER, "der")
        #expect(await setup.remove() == .removed)
        #expect(keychain.lookup(certificateDER: FakeCACreate.der) == .notInKeychain)
        #expect(!files.has(paths.caKey) && !files.has(paths.caCertificate) && !files.has(paths.caCertificateDER))
    }
}

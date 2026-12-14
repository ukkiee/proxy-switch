import Foundation
import ProxySwitchControl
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

    @Test func onlyAReadyCertificateMovesOn() {
        #expect(OnboardingPlan.canLeaveCertificate(.ready))
        #expect(!OnboardingPlan.canLeaveCertificate(.incomplete([.sslTrustMissing])))
        #expect(!OnboardingPlan.canLeaveCertificate(.unreadable("x")))
    }
}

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
        #expect(CertificateSetupOutcome.trustDenied.message == Copy.certificateDenied)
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

@Suite struct CLIInstallTests {
    let home = "/Users/me"
    let target = "/Applications/Proxy Switch.app/Contents/MacOS/pxs"

    func installer(_ links: FakeLinks, path: String) -> CLIInstaller {
        CLIInstaller(home: home, path: path, target: target, bundleBin: "/Applications/Proxy Switch.app/Contents/Resources/bin", files: links)
    }

    @Test func theFirstCandidateOnPathAndWritableIsChosen() {
        let links = FakeLinks()
        links.writable = ["/opt/homebrew/bin", "/Users/me/.local/bin", "/Users/me/bin"]
        // ~/.local/bin is writable but not on PATH; candidate order, not PATH order, decides the rest.
        let plan = installer(links, path: "/Users/me/bin:/usr/bin:/opt/homebrew/bin/").plan()
        #expect(plan == .install(folder: "/opt/homebrew/bin", create: ["/opt/homebrew/bin/pxs", "/opt/homebrew/bin/proxy-switch"],
                                 alreadyOurs: [], taken: []))
        #expect(installer(links, path: "~/.local/bin:/usr/bin").plan()
            == .install(folder: "/Users/me/.local/bin", create: ["/Users/me/.local/bin/pxs", "/Users/me/.local/bin/proxy-switch"],
                        alreadyOurs: [], taken: []))
    }

    @Test func aFolderThatIsNotWritableIsPassedOver() {
        let links = FakeLinks()
        links.writable = ["/usr/local/bin"]
        guard case .install(let folder, _, _, _) = installer(links, path: "/opt/homebrew/bin:/usr/local/bin").plan() else {
            Issue.record("expected a folder")
            return
        }
        #expect(folder == "/usr/local/bin")
    }

    @Test func withNoFolderTheShellLineIsQuoted() {
        let links = FakeLinks()
        let plan = installer(links, path: "/usr/bin:/bin").plan()
        #expect(plan == .noFolder(shellLine: "export PATH=\"/Applications/Proxy Switch.app/Contents/Resources/bin:$PATH\""))
        let odd = CLIInstaller(home: home, path: "", target: target, bundleBin: "/tmp/a\"b$c", files: links)
        #expect(odd.shellLine == "export PATH=\"/tmp/a\\\"b\\$c:$PATH\"")
        #expect(installer(links, path: "/usr/bin").install().shellLine != nil)
        #expect(links.created.isEmpty)
    }

    @Test func somethingElseUnderOurNameIsNeverOverwritten() {
        let links = FakeLinks()
        links.writable = ["/Users/me/.local/bin"]
        links.entries["/Users/me/.local/bin/pxs"] = .other
        links.entries["/Users/me/.local/bin/proxy-switch"] = .link(to: "/usr/local/lib/other-tool")
        let result = installer(links, path: "/Users/me/.local/bin").install()
        #expect(result.linked.isEmpty)
        #expect(result.taken == ["/Users/me/.local/bin/pxs", "/Users/me/.local/bin/proxy-switch"])
        #expect(links.created.isEmpty)
        #expect(links.entries["/Users/me/.local/bin/pxs"] == .other)
    }

    @Test func aNameTakenBetweenPlanAndCreateIsLeftAlone() {
        let links = FakeLinks()
        links.writable = ["/Users/me/.local/bin"]
        links.takenAtCreation = ["/Users/me/.local/bin/pxs"]
        let result = installer(links, path: "/Users/me/.local/bin").install()
        #expect(result.linked == ["/Users/me/.local/bin/proxy-switch"])
        #expect(result.taken == ["/Users/me/.local/bin/pxs"])
    }

    // Another app may bundle its own pxs; only this app's bundle ID makes a link ours.
    @Test func anotherAppsBundledPxsIsNeitherKeptNorRemoved() {
        let links = FakeLinks()
        links.writable = ["/Users/me/.local/bin"]
        links.entries["/Users/me/.local/bin/pxs"] = .link(to: "/Applications/Other Tool.app/Contents/MacOS/pxs")
        links.bundleIDs["/Applications/Other Tool.app"] = "com.example.othertool"
        links.entries["/usr/local/bin/proxy-switch"] = .link(to: "/Applications/Unreadable.app/Contents/MacOS/pxs")
        let sut = installer(links, path: "/Users/me/.local/bin")
        #expect(sut.install().taken == ["/Users/me/.local/bin/pxs"])
        // Only the link this install made goes.
        #expect(sut.uninstall() == ["/Users/me/.local/bin/proxy-switch"])
        #expect(links.entries["/Users/me/.local/bin/pxs"] == .link(to: "/Applications/Other Tool.app/Contents/MacOS/pxs"))
        #expect(links.entries["/usr/local/bin/proxy-switch"] != nil)
    }

    @Test func ourLinksAreKeptOnInstallAndAloneRemovedOnUninstall() {
        let links = FakeLinks()
        links.writable = ["/Users/me/.local/bin"]
        links.entries["/Users/me/.local/bin/pxs"] = .link(to: "/Users/me/Downloads/Proxy Switch.app/Contents/MacOS/pxs")
        links.bundleIDs["/Users/me/Downloads/Proxy Switch.app"] = ControlConstants.appBundleID
        links.entries["/opt/homebrew/bin/proxy-switch"] = .link(to: "/opt/homebrew/Cellar/other/bin/proxy-switch")
        let sut = installer(links, path: "/Users/me/.local/bin")
        let result = sut.install()
        #expect(result.linked == ["/Users/me/.local/bin/pxs", "/Users/me/.local/bin/proxy-switch"])
        #expect(links.created == ["/Users/me/.local/bin/proxy-switch"])
        #expect(sut.installedFolder() == "/Users/me/.local/bin")
        #expect(sut.uninstall() == ["/Users/me/.local/bin/pxs", "/Users/me/.local/bin/proxy-switch"])
        #expect(links.entries["/opt/homebrew/bin/proxy-switch"] != nil)
        #expect(sut.installedFolder() == nil)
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

    @Test func turningOffForWantOfRulesAndPowerChangesAreNotPosted() {
        let quiet = situation(.off, notices: [Notice(kind: .turnedOffNoRules, services: [])])
        #expect(AlertPicker.alerts(from: situation(.on), to: quiet, removingCertificate: false).isEmpty)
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

import Foundation
import ProxySwitchApplication
import ProxySwitchPresentation
import ProxySwitchUI
import Testing

/// The settings version line's install controls: an asked answer brings them
/// until settings opens again; a running, confirming or failed install keeps
/// them, and a launch's notInstalled does not bring them.
@MainActor @Suite struct SettingsUpdateLineTests {
    private let release = LatestRelease(version: ReleaseVersion(tag: "v3.2.0")!, page: ReleaseSource.releasesPage)

    private func store(newVersion: LatestRelease?) -> PanelStore {
        let store = PanelStore(situation: AppSituation(status: ControllerStatus(power: .off, rules: []), certificate: nil))
        store.newVersion = newVersion
        store.openSettings()
        return store
    }

    @Test func anAskedAnswerBringsTheControlsUntilSettingsOpensAgain() {
        let store = store(newVersion: release)
        #expect(!store.settingsShowsUpdate, "a notice nobody asked about stays on the main screen")
        store.updateCheckShown = .answered(.newer(release.version))
        #expect(store.settingsShowsUpdate)
        store.back()
        store.openSettings()
        #expect(!store.settingsShowsUpdate)
    }

    @Test(arguments: [false, true])
    func anInstallUnderWayStaysInSettingsOpenedAgain(confirming: Bool) {
        let store = store(newVersion: release)
        store.updateCheckShown = .answered(.newer(release.version))
        if confirming { store.confirmingUpdate = true } else { store.updateStage = .downloading }
        store.back()
        store.openSettings()
        #expect(store.settingsShowsUpdate)
    }

    @Test func anInstallThatFailsAfterSettingsOpensAgainKeepsItsLine() {
        let store = store(newVersion: release)
        store.updateCheckShown = .answered(.newer(release.version))
        store.updateStage = .downloading
        store.back()
        store.openSettings()
        store.updateStage = nil
        store.updateProblem = .stopped(.verify(.signatureInvalid))
        #expect(store.settingsShowsUpdate, "the failure's reason and Download belong where the progress was")
    }

    @Test func aLaunchsNotInstalledStaysOnTheMainScreen() {
        let store = store(newVersion: release)
        store.updateProblem = .notInstalled(release.version)
        #expect(!store.settingsShowsUpdate)
    }

    @Test func noControlsWithoutARelease() {
        let store = store(newVersion: nil)
        store.updateCheckShown = .answered(.newer(release.version))
        store.updateStage = .downloading
        #expect(!store.settingsShowsUpdate)
    }
}

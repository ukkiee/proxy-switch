import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import ProxySwitchUI
import Testing

private let current = ReleaseVersion(tag: "v3.1.3")!
private let newer = ReleaseVersion(tag: "v3.2.0")!

/// A release with the signed disk image an install needs.
private var installable: LatestRelease {
    let base = "https://\(ReleaseSource.pageHost)/\(ReleaseSource.owner)/\(ReleaseSource.repository)/releases/download/v3.2.0/"
    let assets = [UpdatePackage.diskImageName(newer), UpdatePackage.signatureName(newer)].map {
        ReleaseAsset(name: $0, size: 1000, digest: "sha256:" + String(repeating: "0", count: 64), url: base + $0)
    }
    return LatestRelease(version: newer, page: ReleaseSource.releasesPage, package: try! UpdatePackage.select(assets, version: newer).get())
}

@MainActor private func store(_ release: LatestRelease?) -> PanelStore {
    let store = PanelStore(situation: AppSituation(status: ControllerStatus(power: .off, rules: []), certificate: nil))
    store.newVersion = release
    return store
}

private func words<T>(_ language: Language, _ body: () -> T) -> T {
    Language.$bound.withValue(language, operation: body)
}

/// The menu-bar badge goes with the main screen's new-version line, which the
/// app sets from the check record's notice.
@MainActor @Suite struct UpdateBadgeTests {
    private func badge(_ record: UpdateCheckRecord, running: Bool = false, at version: ReleaseVersion = current) -> Bool {
        let store = store(record.notice(current: version))
        if running { store.updateStage = .downloading }
        return store.showsUpdateBadge
    }

    @Test func aNewerReleaseShowsTheBadge() {
        #expect(badge(UpdateCheckRecord(latest: installable)))
    }

    @Test func aSkippedReleaseShowsNone() {
        var record = UpdateCheckRecord(latest: installable)
        record.skipped = newer
        #expect(!badge(record))
    }

    @Test func noReleaseShowsNone() {
        #expect(!badge(UpdateCheckRecord()))
    }

    @Test func anInstallKeepsTheBadgeUntilTheAppIsThatVersion() {
        let record = UpdateCheckRecord(latest: installable)
        #expect(badge(record, running: true))
        #expect(!badge(record, at: newer), "the relaunched app is the release")
    }

    @Test func voiceOverHearsTheBadge() {
        for (language, added) in [(Language.korean, ", 업데이트 있음"), (.english, ", update available")] {
            words(language) {
                for state in IconState.allCases {
                    #expect(IconLooks.accessibilityLabel(state, updateAvailable: true) == Copy.iconLabel(state) + added)
                    #expect(IconLooks.accessibilityLabel(state, updateAvailable: false) == Copy.iconLabel(state))
                }
            }
        }
    }
}

/// The install button names the version, on the main screen and in settings,
/// and settings' version line has one button whatever the install is doing.
@MainActor @Suite struct UpdateButtonTests {
    @Test func theMainLineIsTheButtonThatNamesTheVersion() {
        let store = store(installable)
        #expect(store.updateNoticeText == nil, "the version is said once, by the button")
        #expect(store.updateOffer == .install(newer))
        #expect(words(.korean) { store.updateOffer?.title } == "3.2.0 업데이트")
        #expect(words(.english) { store.updateOffer?.title } == "Update to 3.2.0")
    }

    @Test func aReleaseWithoutAnInstallerKeepsItsWordsBesideDownload() {
        let store = store(LatestRelease(version: newer, page: ReleaseSource.releasesPage))
        #expect(store.updateOffer == .download)
        #expect(words(.korean) { store.updateNoticeText } == "3.2.0 버전이 나왔어요")
    }

    @Test func aRunningInstallIsWordsWithoutButtons() {
        let store = store(installable)
        store.updateStage = .verifying
        #expect(store.updateOffer == nil)
        #expect(store.updateNoticeText == Copy.updateStage(.verifying, version: "3.2.0"))
    }

    @Test func settingsChecksUntilANewerReleaseIsShownThere() {
        let store = store(installable)
        store.openSettings()
        #expect(store.settingsVersionButton == SettingsVersionButton(action: .check, title: Copy.checkForUpdates, enabled: true))
        #expect(store.settingsVersionNote == nil)
        store.updateCheckShown = .checking
        #expect(store.settingsVersionButton.action == .check && !store.settingsVersionButton.enabled)
        #expect(store.settingsVersionNote == .text(Copy.updateChecking))
    }

    @Test func settingsTurnsItsButtonIntoTheInstall() {
        let store = store(installable)
        store.openSettings()
        store.updateCheckShown = .answered(.newer(newer))
        #expect(store.settingsVersionButton.action == .install && store.settingsVersionButton.enabled)
        #expect(words(.korean) { store.settingsVersionButton.title } == "3.2.0 업데이트")
        #expect(words(.english) { store.settingsVersionButton.title } == "Update to 3.2.0")
        // The asked answer gets words where "up to date" would be; the button carries the version.
        #expect(words(.korean) { store.settingsVersionNote } == .text("새 버전이 나왔어요"))
        #expect(words(.english) { store.settingsVersionNote } == .text("A new version is available"))
    }

    @Test func settingsHoldsTheInstallStillWhileItRunsOrAsks() {
        let store = store(installable)
        store.openSettings()
        store.updateCheckShown = .answered(.newer(newer))
        store.updateStage = .downloading
        #expect(store.settingsVersionButton == SettingsVersionButton(action: .install, title: Copy.updateTo("3.2.0"), enabled: false))
        #expect(store.settingsVersionNote == .progress(Copy.updateStage(.downloading, version: "3.2.0")))
        store.updateStage = nil
        store.confirmingUpdate = true
        #expect(!store.settingsVersionButton.enabled)
        #expect(store.settingsVersionNote == .confirm)
    }

    @Test func aStoppedInstallMakesTheButtonDownloadAndSaysWhyUnderIt() {
        let store = store(installable)
        store.openSettings()
        store.updateProblem = .stopped(.verify(.signatureInvalid))
        #expect(store.settingsVersionButton == SettingsVersionButton(action: .download, title: Copy.newVersionDownload, enabled: true))
        #expect(store.settingsVersionNote == .problem(Copy.updateProblem(.stopped(.verify(.signatureInvalid)))))
    }
}

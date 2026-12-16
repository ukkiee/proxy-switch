import Foundation
import ProxySwitchApplication
import Testing
@testable import ProxySwitchShell

/// The app reads the record from UserDefaults before every check and writes
/// it back after, so the backoff grows only if its count survives the trip.
@MainActor @Suite struct UpdateCheckDefaultsTests {
    private func withDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
        let suite = "UpdateCheckDefaultsTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    @Test func failuresInARowAndGitHubsWaitSurviveASaveAndLoad() {
        withDefaults { defaults in
            let store = UpdateCheckDefaults(defaults: defaults)
            let start = Date(timeIntervalSince1970: 1_800_000_000)
            var record = UpdateCheckRecord().after(.failed(.status(410)), at: start)
            record = record.after(.failed(.status(429), retry: .after(7200)), at: start.addingTimeInterval(3600))
            store.save(record)
            #expect(store.load() == record)

            store.save(record.after(.noRelease, at: start.addingTimeInterval(86_400)))
            #expect(store.load().failures == 0)
            #expect(store.load().notBefore == nil)
        }
    }

    // Install and Relaunch reads the files from the kept record after a relaunch;
    // a stored list that would no longer pass the rule reads as none.
    @Test func theInstallableFilesSurviveASaveAndLoadOnlyWhileTheyPass() throws {
        try withDefaults { defaults in
            let store = UpdateCheckDefaults(defaults: defaults)
            let version = try #require(ReleaseVersion(tag: "v3.2.0"))
            let base = "https://github.com/ukkiee/proxy-switch/releases/download/v3.2.0/"
            let zero = "sha256:" + String(repeating: "0", count: 64)
            let assets = [UpdatePackage.diskImageName(version), UpdatePackage.signatureName(version)].map {
                ReleaseAsset(name: $0, size: 10, digest: zero, url: base + $0)
            }
            let package = try UpdatePackage.select(assets, version: version).get()
            let record = UpdateCheckRecord(lastChecked: Date(timeIntervalSince1970: 1_800_000_000),
                                           latest: LatestRelease(version: version, page: URL(string: "https://github.com/ukkiee/proxy-switch/releases/tag/v3.2.0")!,
                                                                         package: package))
            store.save(record)
            #expect(store.load() == record)

            var moved = assets
            moved[0].url = "https://example.com/ProxySwitch-3.2.0.dmg"
            defaults.set(try JSONEncoder().encode(moved), forKey: "updateCheckLatestAssets")
            #expect(store.load().latest?.package == nil)
            #expect(store.load().latest?.version == version)
        }
    }

    @Test func aFailureTimeWithoutACountIsOneFailure() {
        withDefaults { defaults in
            let failed = Date(timeIntervalSince1970: 1_800_000_000)
            defaults.set(failed, forKey: "updateCheckLastFailed")
            #expect(UpdateCheckDefaults(defaults: defaults).load().failures == 1)
            defaults.set(-3, forKey: "updateCheckFailures")
            #expect(UpdateCheckDefaults(defaults: defaults).load().failures == 1)
        }
    }
}

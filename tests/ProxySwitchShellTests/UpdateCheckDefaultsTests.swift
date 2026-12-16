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

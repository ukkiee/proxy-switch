import Foundation
import ProxySwitchApplication
import Testing
@testable import ProxySwitchShell

/// The settings button and the scheduled check share one request, and a
/// press joined to a scheduled check gets its answer and its skip rule.
@MainActor @Suite struct UpdateCheckFlightTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func newer() -> Result<ReleaseReply, ReleaseFetchFailure> {
        let body = try! JSONSerialization.data(withJSONObject: ["tag_name": "v3.2.0", "html_url": "https://github.com/ukkiee/proxy-switch/releases/tag/v3.2.0"])
        return .success(ReleaseReply(status: 200, body: body))
    }

    private func withDefaults(_ body: (UpdateCheckDefaults) async throws -> Void) async rethrows {
        let suite = "UpdateCheckFlightTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        try await body(UpdateCheckDefaults(defaults: defaults))
    }

    @Test func aPressDuringAScheduledCheckSendsNoSecondRequestAndGetsItsAnswer() async {
        await withDefaults { record in
            var skipped = UpdateCheckRecord()
            skipped.skipped = ReleaseVersion(tag: "v3.2.0")
            record.save(skipped)
            let feed = HeldFeed(answer: newer())
            let current = ReleaseVersion(tag: "v3.1.3")!
            let flight = UpdateCheckFlight(checker: UpdateChecker(feed: feed, current: current), record: record, now: { self.start })

            var answers: [UpdateCheckAnswer?] = []
            await withCheckedContinuation { done in
                flight.finished = { answer in
                    answers.append(answer)
                    if answers.count == 1 { done.resume() }
                }
                flight.check(.scheduled)
                flight.check(.asked)
                flight.check(.asked)
                Task { await feed.release() }
            }
            // Time for a second request, had one gone out, to land and be counted.
            try? await Task.sleep(for: .milliseconds(100))
            #expect(await feed.sent == 1)
            #expect(answers == [.newer(ReleaseVersion(tag: "v3.2.0")!)])
            #expect(record.load().notice(current: current)?.version == ReleaseVersion(tag: "v3.2.0"))
            #expect(!flight.isRunning)
        }
    }

    @Test func aPressBeforeGitHubsTimeAnswersAtOnceWithoutARequest() async {
        await withDefaults { record in
            record.save(UpdateCheckRecord().after(.failed(.status(429), retry: .after(3600)), at: start))
            let feed = HeldFeed(answer: newer())
            let flight = UpdateCheckFlight(checker: UpdateChecker(feed: feed, current: ReleaseVersion(tag: "v3.1.3")!), record: record,
                                           now: { self.start.addingTimeInterval(1800) })
            var answers: [UpdateCheckAnswer?] = []
            flight.finished = { answers.append($0) }
            flight.check(.asked)
            #expect(answers == [.notChecked])
            #expect(!flight.isRunning)
            #expect(await feed.sent == 0)
            #expect(record.load().failures == 1)
        }
    }
}

/// Holds every fetch until released, so a second press lands while the first runs.
private actor HeldFeed: ReleaseFeed {
    let answer: Result<ReleaseReply, ReleaseFetchFailure>
    private(set) var sent = 0
    private var released = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(answer: Result<ReleaseReply, ReleaseFetchFailure>) {
        self.answer = answer
    }

    func fetch(_ request: ReleaseRequest) async -> Result<ReleaseReply, ReleaseFetchFailure> {
        sent += 1
        if !released { await withCheckedContinuation { waiting.append($0) } }
        return answer
    }

    func release() {
        released = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

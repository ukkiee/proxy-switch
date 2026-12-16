import Foundation
import Testing
@testable import ProxySwitchApplication

/// The once-a-day look for a newer release: what is sent, how the reply is
/// read, when it runs again, and what the panel is told.
@Suite struct UpdateCheckTests {
    private func version(_ text: String) -> ReleaseVersion {
        guard let version = ReleaseVersion(tag: text) else { preconditionFailure("test version \(text)") }
        return version
    }

    private func reply(_ status: Int = 200, tag: String = "v3.2.0", page: String = "https://github.com/ukkiee/proxy-switch/releases/tag/v3.2.0")
        -> Result<HTTPReply, ReleaseFetchFailure> {
        let body = try! JSONSerialization.data(withJSONObject: ["tag_name": tag, "html_url": page, "name": "Proxy Switch", "draft": false])
        return .success(HTTPReply(status: status, body: body))
    }

    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let hour: TimeInterval = 3600

    // MARK: Versions

    @Test func versionsCompareByNumberNotByText() {
        let ordered: [(String, String)] = [
            ("v3.9", "v3.10"), ("3.1.2", "v3.1.3"), ("v3", "v3.0.1"), ("v3.99.99", "v4"), ("0.1.0", "3.1.3"), ("v9", "v10"),
        ]
        for (older, newer) in ordered {
            #expect(version(older) < version(newer), "\(older) < \(newer)")
            #expect(!(version(newer) < version(older)), "\(newer) not < \(older)")
        }
        for (a, b) in [("v3.1", "3.1.0"), ("v3", "3.0.0"), ("v3.1.3", "3.1.3")] {
            #expect(version(a) == version(b), "\(a) == \(b)")
            #expect(!(version(a) < version(b)) && !(version(b) < version(a)))
        }
    }

    @Test func tagsThatAreNotPlainDottedNumbersDoNotRead() {
        for tag in ["", "v", "3.2.0-beta.1", "v3.2.0+build", "v3.1.3.1", "3..1", ".3", "3.", "V3.2", "release-3.2", " 3.2", "３.２", "v+3", "1234567890"] {
            #expect(ReleaseVersion(tag: tag) == nil, "\(tag)")
        }
        #expect(ReleaseVersion(bundleVersion: "v3.1.3") == nil)
        #expect(ReleaseVersion(bundleVersion: "3.1.3")?.description == "3.1.3")
    }

    // MARK: The request

    @Test func theRequestIsOneGetOfTheLatestReleaseWithTheAppNameAndVersionOnly() {
        let request = UpdateCheck.request(appVersion: version("3.1.3"))
        #expect(request.url.absoluteString == "https://api.github.com/repos/ukkiee/proxy-switch/releases/latest")
        #expect(request.headers == [
            ReleaseRequestHeader("Accept", "application/vnd.github+json"),
            ReleaseRequestHeader("X-GitHub-Api-Version", "2026-03-10"),
            ReleaseRequestHeader("User-Agent", "ProxySwitch/3.1.3"),
            ReleaseRequestHeader("Accept-Language", ""),
        ])
    }

    // The README is where the repository was named first; the constant must point at the same releases.
    @Test func theRepositoryIsTheOneTheReadmesLinkTo() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for readme in ["README.md", "README.ko.md"] {
            let text = try String(contentsOf: root.appendingPathComponent(readme), encoding: .utf8)
            #expect(text.contains("(\(ReleaseSource.releasesPage.absoluteString))"), "\(readme)")
        }
    }

    @Test func redirectsAreFollowedOnlyWithinGitHubsAPIOverHTTPS() {
        #expect(UpdateCheck.followsRedirect(to: URL(string: "https://api.github.com/repositories/1/releases/latest")))
        #expect(UpdateCheck.followsRedirect(to: URL(string: "https://API.GitHub.com/repos/a/b/releases/latest")))
        #expect(!UpdateCheck.followsRedirect(to: URL(string: "http://api.github.com/repos/a/b/releases/latest")))
        #expect(!UpdateCheck.followsRedirect(to: URL(string: "https://api.github.com.example.com/x")))
        #expect(!UpdateCheck.followsRedirect(to: URL(string: "https://example.com/x")))
        #expect(!UpdateCheck.followsRedirect(to: URL(string: "https://user@api.github.com/x")))
        #expect(!UpdateCheck.followsRedirect(to: URL(string: "https://api.github.com:8443/x")))
        #expect(!UpdateCheck.followsRedirect(to: nil))
    }

    // MARK: Reading the reply

    @Test func aNewerReleaseIsReadWithItsOwnPage() {
        let outcome = UpdateCheck.outcome(of: reply(), current: version("3.1.3"))
        #expect(outcome == .newer(LatestRelease(version: version("3.2.0"), page: URL(string: "https://github.com/ukkiee/proxy-switch/releases/tag/v3.2.0")!)))
    }

    @Test func theSameOrAnOlderReleaseIsCurrent() {
        guard case .current = UpdateCheck.outcome(of: reply(tag: "v3.1"), current: version("3.1.0")) else { Issue.record("same"); return }
        guard case .current = UpdateCheck.outcome(of: reply(tag: "v3.0.9"), current: version("3.1")) else { Issue.record("older"); return }
    }

    @Test func aPageElsewhereIsReplacedByThisRepositorysReleases() {
        let elsewhere = [
            "https://example.com/ukkiee/proxy-switch/releases/tag/v3.2.0",
            "https://github.com.example.com/ukkiee/proxy-switch/releases/tag/v3.2.0",
            "http://github.com/ukkiee/proxy-switch/releases/tag/v3.2.0",
            "https://github.com/someone/proxy-switch/releases/tag/v3.2.0",
            "https://github.com/ukkiee/other/releases/tag/v3.2.0",
            "https://github.com/ukkiee/proxy-switch/archive/v3.2.0.zip",
            "https://github.com/ukkiee/proxy-switch/releases/../../../acme/x",
            "https://github.com/ukkiee/proxy-switch/releases/%2e%2e/%2e%2e/acme",
            "https://user@github.com/ukkiee/proxy-switch/releases/tag/v3.2.0",
            "https://github.com/ukkiee/proxy-switch/releases/tag/v3.2.0?next=https://example.com",
            "javascript:alert(1)",
            "",
        ]
        for page in elsewhere {
            #expect(UpdateCheck.outcome(of: reply(page: page), current: version("3.1.3"))
                == .newer(LatestRelease(version: version("3.2.0"), page: ReleaseSource.releasesPage)), "\(page)")
        }
    }

    @Test func aReplyWithoutItsFieldsOrTooBigIsAFailure() {
        let missing = try! JSONSerialization.data(withJSONObject: ["html_url": "https://github.com/ukkiee/proxy-switch/releases/tag/v3.2.0"])
        #expect(UpdateCheck.outcome(of: .success(HTTPReply(status: 200, body: missing)), current: version("3.1.3")) == .failed(.malformed))
        #expect(UpdateCheck.outcome(of: .success(HTTPReply(status: 200, body: Data("[1]".utf8))), current: version("3.1.3")) == .failed(.malformed))
        #expect(UpdateCheck.outcome(of: .success(HTTPReply(status: 200, body: Data("<html>".utf8))), current: version("3.1.3")) == .failed(.malformed))
        let wrongType = try! JSONSerialization.data(withJSONObject: ["tag_name": 3, "html_url": "x"])
        #expect(UpdateCheck.outcome(of: .success(HTTPReply(status: 200, body: wrongType)), current: version("3.1.3")) == .failed(.malformed))

        var big = Data("{\"tag_name\":\"v3.2.0\",\"html_url\":\"https://github.com/ukkiee/proxy-switch/releases\",\"body\":\"".utf8)
        big.append(Data(repeating: UInt8(ascii: "a"), count: ReleaseSource.byteLimit))
        big.append(Data("\"}".utf8))
        #expect(UpdateCheck.outcome(of: .success(HTTPReply(status: 200, body: big)), current: version("3.1.3")) == .failed(.tooLarge))
        #expect(UpdateCheck.outcome(of: .failure(.tooLarge), current: version("3.1.3")) == .failed(.tooLarge))
    }

    @Test func anUnreadableTagIsUnknownNotNewer() {
        #expect(UpdateCheck.outcome(of: reply(tag: "v4.0.0-beta.1"), current: version("3.1.3")) == .unknownVersion(tag: "v4.0.0-beta.1"))
    }

    @Test func statusesOtherThanOKAreToldApart() {
        #expect(UpdateCheck.outcome(of: reply(404), current: version("3.1.3")) == .noRelease)
        for status in [301, 403, 410, 429, 500] {
            #expect(UpdateCheck.outcome(of: reply(status), current: version("3.1.3")) == .failed(.status(status)))
        }
        #expect(UpdateCheck.outcome(of: .failure(.transport("offline")), current: version("3.1.3")) == .failed(.transport("offline")))
    }

    // MARK: When it runs

    @Test func aCheckRunsOncePerDayAndSoonerAfterAFailure() {
        #expect(UpdateSchedule.isDue(UpdateCheckRecord(), now: start))

        let answered = UpdateCheckRecord().after(.noRelease, at: start)
        #expect(!UpdateSchedule.isDue(answered, now: start.addingTimeInterval(23 * hour)))
        #expect(UpdateSchedule.isDue(answered, now: start.addingTimeInterval(24 * hour)))

        let failed = answered.after(.failed(.status(429)), at: start.addingTimeInterval(30 * hour))
        #expect(failed.lastChecked == start)
        #expect(!UpdateSchedule.isDue(failed, now: start.addingTimeInterval(30.5 * hour)))
        #expect(UpdateSchedule.isDue(failed, now: start.addingTimeInterval(31 * hour)))

        let neverAnswered = UpdateCheckRecord().after(.failed(.transport("offline")), at: start)
        #expect(!UpdateSchedule.isDue(neverAnswered, now: start.addingTimeInterval(0.5 * hour)))
        #expect(UpdateSchedule.isDue(neverAnswered, now: start.addingTimeInterval(hour)))

        // An answer after a failure clears it: the next check is a day on, not an hour.
        let recovered = neverAnswered.after(.noRelease, at: start.addingTimeInterval(hour))
        #expect(recovered.lastFailed == nil)
        #expect(!UpdateSchedule.isDue(recovered, now: start.addingTimeInterval(3 * hour)))
    }

    @Test func aClockSetBackDoesNotSilenceTheCheck() {
        let answered = UpdateCheckRecord().after(.noRelease, at: start)
        #expect(UpdateSchedule.isDue(answered, now: start.addingTimeInterval(-hour)))
    }

    // MARK: What the panel is told

    @Test func aSkippedVersionIsNotToldAgainButALaterOneIs() {
        let current = version("3.1.3")
        let release = LatestRelease(version: version("3.2.0"), page: ReleaseSource.releasesPage)
        var record = UpdateCheckRecord().after(.newer(release), at: start)
        #expect(record.notice(current: current) == release)
        record.skipped = version("3.2.0")
        #expect(record.notice(current: current) == nil)

        let later = LatestRelease(version: version("3.2.1"), page: ReleaseSource.releasesPage)
        record = record.after(.newer(later), at: start.addingTimeInterval(24 * hour))
        #expect(record.notice(current: current) == later)

        record.enabled = false
        #expect(record.notice(current: current) == nil)
        // Once this app is that version, there is nothing to tell.
        record.enabled = true
        #expect(record.notice(current: version("3.2.1")) == nil)
    }

    @Test func anUnknownTagOrAFailureKeepsTheVersionSeenLast() {
        let release = LatestRelease(version: version("3.2.0"), page: ReleaseSource.releasesPage)
        let seen = UpdateCheckRecord().after(.newer(release), at: start)
        #expect(seen.after(.unknownVersion(tag: "nightly"), at: start.addingTimeInterval(24 * hour)).latest == release)
        #expect(seen.after(.failed(.malformed), at: start.addingTimeInterval(24 * hour)).latest == release)
        #expect(seen.after(.noRelease, at: start.addingTimeInterval(24 * hour)).latest == nil)
    }

    // MARK: Requests sent

    @Test func turnedOffOrNotDueSendsNothing() async {
        let feed = CountingFeed(answer: reply())
        let checker = UpdateChecker(feed: feed, current: version("3.1.3"))
        #expect(await checker.runIfDue(UpdateCheckRecord(enabled: false), now: start) == .off)
        #expect(await checker.runIfDue(UpdateCheckRecord(enabled: false, lastChecked: start.addingTimeInterval(-48 * hour)), now: start) == .off)
        #expect(await checker.runIfDue(UpdateCheckRecord().after(.noRelease, at: start), now: start.addingTimeInterval(hour)) == .notDue)
        #expect(await feed.sent.isEmpty)

        let run = await checker.runIfDue(UpdateCheckRecord(), now: start)
        guard case .ran(.newer) = run else { Issue.record("\(run)"); return }
        #expect(await feed.sent == [UpdateCheck.request(appVersion: version("3.1.3"))])
    }
}

private actor CountingFeed: ReleaseFeed {
    let answer: Result<HTTPReply, ReleaseFetchFailure>
    private(set) var sent: [ReleaseRequest] = []

    init(answer: Result<HTTPReply, ReleaseFetchFailure>) {
        self.answer = answer
    }

    func fetch(_ request: ReleaseRequest) async -> Result<HTTPReply, ReleaseFetchFailure> {
        sent.append(request)
        return answer
    }
}

import Foundation

/// Where the app looks for a newer version of itself, and the limits of that
/// one request. Owner and repository are the README's Releases link
/// (a test holds the two together).
public enum ReleaseSource {
    public static let owner = "ukkiee"
    public static let repository = "proxy-switch"
    public static let apiHost = "api.github.com"
    public static let pageHost = "github.com"
    /// Pinned so the reply's shape does not move under the reader. A version
    /// GitHub closes down answers 410, which reads as a failed check.
    public static let apiVersion = "2026-03-10"
    /// The product token in User-Agent: GitHub refuses a request without one.
    public static let productName = "ProxySwitch"
    /// A release reply is a few KiB; release notes make it grow.
    public static let byteLimit = 256 * 1024
    public static let timeout: Duration = .seconds(15)

    public static var latestURL: URL {
        url(host: apiHost, path: "/repos/\(owner)/\(repository)/releases/latest")
    }

    /// Download's address when the reply's own page address is not taken.
    public static var releasesPage: URL {
        url(host: pageHost, path: "/\(owner)/\(repository)/releases")
    }

    private static func url(host: String, path: String) -> URL {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = host
        parts.path = path
        guard let url = parts.url else { preconditionFailure("fixed address") }
        return url
    }
}

/// A version as dotted numbers: "3", "3.1", "3.1.3". Missing parts count as
/// zero, so 3.1 and 3.1.0 are the same version and 3.10 comes after 3.9.
public struct ReleaseVersion: Comparable, Sendable, CustomStringConvertible {
    public static let maxParts = 3
    /// Longer parts would not fit an Int on every platform.
    private static let maxDigits = 9

    public let numbers: [Int]

    /// A release tag: the dotted numbers, optionally after a lowercase "v".
    /// Anything else (a suffix such as "-beta", a fourth part) is nil.
    public init?(tag: String) {
        self.init(numbers: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag)
    }

    /// CFBundleShortVersionString: the dotted numbers alone.
    public init?(bundleVersion: String) {
        self.init(numbers: bundleVersion)
    }

    private init?(numbers text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...Self.maxParts).contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for part in parts {
            // ASCII digits only: Int("+3") and other scripts' digits would pass otherwise.
            guard (1...Self.maxDigits).contains(part.utf8.count), part.utf8.allSatisfy({ (0x30...0x39).contains($0) }),
                  let number = Int(part) else { return nil }
            numbers.append(number)
        }
        self.numbers = numbers
    }

    public var description: String { numbers.map(String.init).joined(separator: ".") }

    private func padded(to count: Int) -> [Int] { numbers + Array(repeating: 0, count: count - numbers.count) }

    public static func == (a: ReleaseVersion, b: ReleaseVersion) -> Bool {
        let count = max(a.numbers.count, b.numbers.count)
        return a.padded(to: count) == b.padded(to: count)
    }

    public static func < (a: ReleaseVersion, b: ReleaseVersion) -> Bool {
        let count = max(a.numbers.count, b.numbers.count)
        return a.padded(to: count).lexicographicallyPrecedes(b.padded(to: count))
    }
}

/// The latest published release as read, with a page address that passed
/// `UpdateCheck.releasePage(_:)`.
public struct LatestRelease: Equatable, Sendable {
    public let version: ReleaseVersion
    public let page: URL
    /// What "Install and Relaunch" fetches; nil when the release does not
    /// offer it as `UpdatePackage.select` requires, and the page is the way.
    public let package: UpdatePackage?

    public init(version: ReleaseVersion, page: URL, package: UpdatePackage? = nil) {
        self.version = version
        self.page = page
        self.package = package
    }
}

public enum UpdateCheckFailure: Error, Equatable, Sendable {
    case transport(String)
    case tooLarge
    /// Any answer but 200 and 404: 403 and 429 for GitHub's rate limits, a
    /// refused redirect's 3xx, 410 for a closed API version, 5xx.
    case status(Int)
    case malformed
}

/// When GitHub said to ask again, as the reply put it. Resolved against the
/// time the reply came in `UpdateSchedule.notBefore(_:at:)`.
public enum RetryHint: Equatable, Sendable {
    /// Seconds from the reply.
    case after(TimeInterval)
    case at(Date)
}

/// What one check found. Only `newer` can lead to a notice.
public enum UpdateCheckOutcome: Equatable, Sendable {
    case newer(LatestRelease)
    /// The latest release is this version or an older one.
    case current(LatestRelease)
    /// The tag is not a version this app reads: it says nothing either way.
    case unknownVersion(tag: String)
    /// The repository has no published release (404).
    case noRelease
    /// `retry`: the reply's own word on when to ask again, if it gave one.
    case failed(UpdateCheckFailure, retry: RetryHint? = nil)
}

public enum UpdateCheck {
    /// The request as sent. User-Agent names the app and its version and no
    /// more; Accept-Language is sent empty because URLSession would fill it
    /// with the Mac's preferred languages.
    public static func request(appVersion: ReleaseVersion) -> ReleaseRequest {
        ReleaseRequest(url: ReleaseSource.latestURL,
                       headers: [
                           ReleaseRequestHeader("Accept", "application/vnd.github+json"),
                           ReleaseRequestHeader("X-GitHub-Api-Version", ReleaseSource.apiVersion),
                           ReleaseRequestHeader("User-Agent", "\(ReleaseSource.productName)/\(appVersion)"),
                           ReleaseRequestHeader("Accept-Language", ""),
                       ],
                       byteLimit: ReleaseSource.byteLimit, timeout: ReleaseSource.timeout)
    }

    /// GitHub may redirect (a renamed repository); only to its API host over https.
    public static func followsRedirect(to url: URL?) -> Bool {
        guard let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return parts.scheme?.lowercased() == "https" && parts.host?.lowercased() == ReleaseSource.apiHost
            && parts.user == nil && parts.password == nil && (parts.port == nil || parts.port == 443)
    }

    /// The reply's html_url when it is this repository's release page on
    /// github.com over https, else nil: the app never opens an address a
    /// reply picked elsewhere.
    public static func releasePage(_ text: String) -> URL? {
        guard let parts = URLComponents(string: text), parts.scheme?.lowercased() == "https", parts.host?.lowercased() == ReleaseSource.pageHost,
              parts.user == nil, parts.password == nil, parts.port == nil, parts.query == nil, parts.fragment == nil
        else { return nil }
        // Owner and repository names are case-insensitive on GitHub; the path is decoded, so "%2e%2e" is caught too.
        let segments = parts.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard segments.count > 4, segments[0].isEmpty, segments[1].lowercased() == ReleaseSource.owner,
              segments[2].lowercased() == ReleaseSource.repository, segments[3] == "releases",
              segments.dropFirst(4).allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
        else { return nil }
        return parts.url
    }

    public static func outcome(of fetched: Result<ReleaseReply, ReleaseFetchFailure>, current: ReleaseVersion) -> UpdateCheckOutcome {
        let reply: ReleaseReply
        switch fetched {
        case .failure(.transport(let reason)): return .failed(.transport(reason))
        case .failure(.tooLarge): return .failed(.tooLarge)
        case .success(let got): reply = got
        }
        switch reply.status {
        case 200: break
        case 404: return .noRelease
        default: return .failed(.status(reply.status), retry: retryHint(reply))
        }
        guard reply.body.count <= ReleaseSource.byteLimit else { return .failed(.tooLarge) }
        guard let body = try? JSONDecoder().decode(ReleaseBody.self, from: reply.body) else { return .failed(.malformed) }
        guard let version = ReleaseVersion(tag: body.tagName) else { return .unknownVersion(tag: body.tagName) }
        let release = LatestRelease(version: version, page: releasePage(body.htmlURL) ?? ReleaseSource.releasesPage,
                                    package: try? UpdatePackage.select(body.assets, version: version).get())
        return version > current ? .newer(release) : .current(release)
    }

    /// GitHub's rate-limit guidance: wait retry-after seconds when it is sent;
    /// otherwise, when no requests remain, wait until x-ratelimit-reset (that
    /// header comes on every reply, so alone it says nothing).
    static func retryHint(_ reply: ReleaseReply) -> RetryHint? {
        if let text = reply.header("retry-after") {
            if let seconds = digits(text) { return .after(TimeInterval(seconds)) }
            if let date = httpDate(text) { return .at(date) }
            return nil
        }
        guard reply.header("x-ratelimit-remaining").flatMap(digits) == 0,
              let reset = reply.header("x-ratelimit-reset").flatMap(digits) else { return nil }
        return .at(Date(timeIntervalSince1970: TimeInterval(reset)))
    }

    /// ASCII digits only, short enough for an Int everywhere: Int("+3") and
    /// other scripts' digits would pass otherwise.
    private static func digits(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard (1...10).contains(trimmed.utf8.count), trimmed.utf8.allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
        return Int(trimmed)
    }

    /// The IMF-fixdate form of an HTTP date, the one senders must use.
    private static func httpDate(_ text: String) -> Date? {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "GMT")
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return format.date(from: text.trimmingCharacters(in: .whitespaces))
    }

    /// The fields read; the rest of the reply is ignored.
    private struct ReleaseBody: Decodable {
        let tagName: String
        let htmlURL: String
        let assets: [ReleaseAsset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
            case assets
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            tagName = try container.decode(String.self, forKey: .tagName)
            htmlURL = try container.decode(String.self, forKey: .htmlURL)
            // Assets that do not read cost the install button, never the notice.
            assets = (try? container.decodeIfPresent([ReleaseAsset].self, forKey: .assets)) ?? []
        }
    }
}

/// What the app keeps between checks, in its own settings (not the rules file).
public struct UpdateCheckRecord: Equatable, Sendable {
    /// The last check that got an answer.
    public var lastChecked: Date?
    /// The latest failed attempt since `lastChecked`.
    public var lastFailed: Date?
    /// Failed attempts in a row since `lastChecked`.
    public var failures: Int
    /// GitHub's own wait after the latest failure, already capped.
    public var notBefore: Date?
    public var latest: LatestRelease?
    /// Dismissed with Skip: not told again, while a later version still is.
    public var skipped: ReleaseVersion?

    public init(lastChecked: Date? = nil, lastFailed: Date? = nil, failures: Int = 0, notBefore: Date? = nil,
                latest: LatestRelease? = nil, skipped: ReleaseVersion? = nil) {
        self.lastChecked = lastChecked
        self.lastFailed = lastFailed
        self.failures = failures
        self.notBefore = notBefore
        self.latest = latest
        self.skipped = skipped
    }

    /// The record once `outcome` arrived at `now`. A failure leaves the last
    /// answer as it was; a tag that does not read keeps the last version seen.
    /// A newer release found by an asked check is told even when skipped.
    public func after(_ outcome: UpdateCheckOutcome, at now: Date, trigger: UpdateCheckTrigger = .scheduled) -> UpdateCheckRecord {
        var next = self
        if trigger == .asked, case .newer = outcome { next.skipped = nil }
        if case .failed(_, let retry) = outcome {
            next.lastFailed = now
            next.failures += 1
            next.notBefore = UpdateSchedule.notBefore(retry, at: now)
            return next
        }
        next.lastChecked = now
        next.lastFailed = nil
        next.failures = 0
        next.notBefore = nil
        switch outcome {
        case .newer(let release), .current(let release): next.latest = release
        case .noRelease: next.latest = nil
        case .unknownVersion, .failed: break
        }
        return next
    }

    /// The release to tell about: newer than this app and than a skipped
    /// version.
    public func notice(current: ReleaseVersion) -> LatestRelease? {
        guard let latest, latest.version > current else { return nil }
        if let skipped, latest.version <= skipped { return nil }
        return latest
    }
}

/// What started a check. The two differ only in `UpdateSchedule.allows`
/// and in a skipped version (`UpdateCheckRecord.after`).
public enum UpdateCheckTrigger: Equatable, Sendable {
    /// Start or opening the panel: runs when the schedule says it is due.
    case scheduled
    /// The settings button: runs now, past the daily wait and the backoff,
    /// but not before the time GitHub gave.
    case asked
}

/// When a check may run: only from moments the app already has (start,
/// opening the panel, the settings button), never on a timer of its own.
public enum UpdateSchedule {
    public static let interval: TimeInterval = 24 * 60 * 60
    /// After the first failure in a row: within GitHub's hourly rate-limit
    /// window, and soon enough that a Mac that was offline at start learns of
    /// a release the same day.
    public static let retryAfterFailure: TimeInterval = 60 * 60

    /// The wait after `failures` failed attempts in a row. One quick retry,
    /// then once a day: a closed API version or a moved repository fails
    /// every time, and should not be asked about every hour for good.
    public static func retryDelay(afterFailures failures: Int) -> TimeInterval {
        failures <= 1 ? retryAfterFailure : interval
    }

    /// GitHub's hint as a time, or nil when it names a moment already past.
    /// Never later than `interval` on: a far-off value would silence the
    /// check longer than the daily retry it backs off to.
    public static func notBefore(_ hint: RetryHint?, at now: Date) -> Date? {
        let date: Date
        switch hint {
        case nil: return nil
        case .after(let seconds): date = now.addingTimeInterval(seconds)
        case .at(let moment): date = moment
        }
        guard date > now else { return nil }
        return min(date, now.addingTimeInterval(interval))
    }

    public static func allows(_ trigger: UpdateCheckTrigger, _ record: UpdateCheckRecord, now: Date) -> Bool {
        switch trigger {
        case .scheduled: isDue(record, now: now)
        case .asked: !isHeldByGitHub(record, now: now)
        }
    }

    public static func isDue(_ record: UpdateCheckRecord, now: Date) -> Bool {
        if let failed = record.lastFailed {
            let wait = max(retryDelay(afterFailures: record.failures), gitHubWait(record, after: failed))
            if waiting(wait, since: failed, now: now) { return false }
        }
        if let checked = record.lastChecked, waiting(interval, since: checked, now: now) { return false }
        return true
    }

    /// Before the time GitHub gave after the latest failure.
    public static func isHeldByGitHub(_ record: UpdateCheckRecord, now: Date) -> Bool {
        guard let failed = record.lastFailed else { return false }
        return waiting(gitHubWait(record, after: failed), since: failed, now: now)
    }

    private static func gitHubWait(_ record: UpdateCheckRecord, after failed: Date) -> TimeInterval {
        record.notBefore.map { $0.timeIntervalSince(failed) } ?? 0
    }

    // A clock set back leaves the stored time in the future: not waiting, rather than silent until then.
    private static func waiting(_ wait: TimeInterval, since moment: Date, now: Date) -> Bool {
        (0..<wait).contains(now.timeIntervalSince(moment))
    }
}

public enum UpdateCheckRun: Equatable, Sendable {
    /// `UpdateSchedule.allows` said no: nothing was sent.
    case notDue
    case ran(UpdateCheckOutcome)
}

/// What an asked check tells the person who pressed the button.
public enum UpdateCheckAnswer: Equatable, Sendable {
    case newer(ReleaseVersion)
    /// The latest release is this version or older, or there is none.
    case upToDate
    /// Not sent (GitHub's wait), failed, or a tag that says nothing either way.
    case notChecked

    public init(_ run: UpdateCheckRun) {
        switch run {
        case .ran(.newer(let release)): self = .newer(release.version)
        case .ran(.current), .ran(.noRelease): self = .upToDate
        case .notDue, .ran(.unknownVersion), .ran(.failed): self = .notChecked
        }
    }
}

/// Sends the check when the schedule allows it, and reads the reply.
public struct UpdateChecker: Sendable {
    public let feed: any ReleaseFeed
    public let current: ReleaseVersion

    public init(feed: any ReleaseFeed, current: ReleaseVersion) {
        self.feed = feed
        self.current = current
    }

    public func run(_ record: UpdateCheckRecord, now: Date, trigger: UpdateCheckTrigger) async -> UpdateCheckRun {
        guard UpdateSchedule.allows(trigger, record, now: now) else { return .notDue }
        return .ran(UpdateCheck.outcome(of: await feed.fetch(UpdateCheck.request(appVersion: current)), current: current))
    }
}

import Foundation
import ProxySwitchApplication

/// The release check's request through a session that keeps nothing: no
/// cookies, credentials, cache or disk. Proxies follow the system settings.
public struct GitHubReleaseFeed: ReleaseFeed {
    public init() {}

    public func fetch(_ request: ReleaseRequest) async -> Result<HTTPReply, ReleaseFetchFailure> {
        let seconds = Double(request.timeout.components.seconds)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = seconds
        configuration.timeoutIntervalForResource = seconds
        let session = URLSession(configuration: configuration, delegate: RedirectGuard(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var sent = URLRequest(url: request.url)
        sent.httpMethod = "GET"
        sent.httpShouldHandleCookies = false
        for header in request.headers { sent.setValue(header.value, forHTTPHeaderField: header.name) }
        do {
            let (bytes, response) = try await session.bytes(for: sent)
            guard let http = response as? HTTPURLResponse else { return .failure(.transport("not an HTTP response")) }
            if http.expectedContentLength > Int64(request.byteLimit) { return .failure(.tooLarge) }
            var body = Data()
            for try await byte in bytes {
                guard body.count < request.byteLimit else { return .failure(.tooLarge) }
                body.append(byte)
            }
            return .success(HTTPReply(status: http.statusCode, body: body))
        } catch {
            return .failure(.transport(error.localizedDescription))
        }
    }
}

/// Declines a redirect the check does not allow; URLSession then hands back the 3xx itself.
private final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        UpdateCheck.followsRedirect(to: request.url) ? request : nil
    }
}

/// `UpdateCheckRecord` in the app's UserDefaults. Values the app would not
/// have written (an unreadable version, a page that fails
/// `UpdateCheck.releasePage`) read as absent.
@MainActor
struct UpdateCheckDefaults {
    let defaults: UserDefaults

    private enum Key {
        static let enabled = "updateCheckEnabled"
        static let lastChecked = "updateCheckLastChecked"
        static let lastFailed = "updateCheckLastFailed"
        static let latestVersion = "updateCheckLatestVersion"
        static let latestPage = "updateCheckLatestPage"
        static let skipped = "updateCheckSkippedVersion"
    }

    func load() -> UpdateCheckRecord {
        let version = defaults.string(forKey: Key.latestVersion).flatMap(ReleaseVersion.init(bundleVersion:))
        let page = defaults.string(forKey: Key.latestPage).flatMap(UpdateCheck.releasePage)
        return UpdateCheckRecord(enabled: defaults.object(forKey: Key.enabled) as? Bool ?? true,
                                 lastChecked: defaults.object(forKey: Key.lastChecked) as? Date,
                                 lastFailed: defaults.object(forKey: Key.lastFailed) as? Date,
                                 latest: version.flatMap { version in page.map { LatestRelease(version: version, page: $0) } },
                                 skipped: defaults.string(forKey: Key.skipped).flatMap(ReleaseVersion.init(bundleVersion:)))
    }

    func save(_ record: UpdateCheckRecord) {
        set(record.enabled ? nil : false, Key.enabled)
        set(record.lastChecked, Key.lastChecked)
        set(record.lastFailed, Key.lastFailed)
        set(record.latest.map { $0.version.description }, Key.latestVersion)
        set(record.latest.map { $0.page.absoluteString }, Key.latestPage)
        set(record.skipped.map { $0.description }, Key.skipped)
    }

    private func set(_ value: Any?, _ key: String) {
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
}

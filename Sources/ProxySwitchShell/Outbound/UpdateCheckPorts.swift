import Foundation
import ProxySwitchApplication

/// The release check's request through a session that keeps nothing: no
/// cookies, credentials, cache or disk. Proxies follow the system settings.
public struct GitHubReleaseFeed: ReleaseFeed {
    public init() {}

    public func fetch(_ request: ReleaseRequest) async -> Result<ReleaseReply, ReleaseFetchFailure> {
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
            var headers: [String: String] = [:]
            for case (let name as String, let value as String) in http.allHeaderFields { headers[name] = value }
            return .success(ReleaseReply(status: http.statusCode, body: body, headers: headers))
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
        static let failures = "updateCheckFailures"
        static let notBefore = "updateCheckNotBefore"
        static let latestVersion = "updateCheckLatestVersion"
        static let latestPage = "updateCheckLatestPage"
        /// The chosen two assets as JSON, read back through `UpdatePackage.select`.
        static let latestAssets = "updateCheckLatestAssets"
        static let skipped = "updateCheckSkippedVersion"
    }

    func load() -> UpdateCheckRecord {
        let version = defaults.string(forKey: Key.latestVersion).flatMap(ReleaseVersion.init(bundleVersion:))
        let page = defaults.string(forKey: Key.latestPage).flatMap(UpdateCheck.releasePage)
        let lastFailed = defaults.object(forKey: Key.lastFailed) as? Date
        // A failure time with no readable count was still one failure.
        let failures = lastFailed == nil ? 0 : max(1, defaults.object(forKey: Key.failures) as? Int ?? 1)
        return UpdateCheckRecord(enabled: defaults.object(forKey: Key.enabled) as? Bool ?? true,
                                 lastChecked: defaults.object(forKey: Key.lastChecked) as? Date,
                                 lastFailed: lastFailed,
                                 failures: failures,
                                 notBefore: lastFailed == nil ? nil : defaults.object(forKey: Key.notBefore) as? Date,
                                 latest: version.flatMap { version in page.map { LatestRelease(version: version, page: $0, package: package(for: version)) } },
                                 skipped: defaults.string(forKey: Key.skipped).flatMap(ReleaseVersion.init(bundleVersion:)))
    }

    private func package(for version: ReleaseVersion) -> UpdatePackage? {
        guard let data = defaults.data(forKey: Key.latestAssets), let assets = try? JSONDecoder().decode([ReleaseAsset].self, from: data) else { return nil }
        return try? UpdatePackage.select(assets, version: version).get()
    }

    func save(_ record: UpdateCheckRecord) {
        set(record.enabled ? nil : false, Key.enabled)
        set(record.lastChecked, Key.lastChecked)
        set(record.lastFailed, Key.lastFailed)
        set(record.failures > 0 ? record.failures : nil, Key.failures)
        set(record.notBefore, Key.notBefore)
        set(record.latest.map { $0.version.description }, Key.latestVersion)
        set(record.latest.map { $0.page.absoluteString }, Key.latestPage)
        set(record.latest?.package.flatMap { try? JSONEncoder().encode($0.assets) }, Key.latestAssets)
        set(record.skipped.map { $0.description }, Key.skipped)
    }

    private func set(_ value: Any?, _ key: String) {
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
}

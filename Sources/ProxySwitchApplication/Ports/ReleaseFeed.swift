import Foundation

/// Every header the release check sends; the adapter adds none of its own choosing.
public struct ReleaseRequestHeader: Equatable, Sendable {
    public let name: String
    public let value: String

    public init(_ name: String, _ value: String) {
        self.name = name
        self.value = value
    }
}

/// The one request the release check makes, decided in `UpdateCheck.request(appVersion:)`.
public struct ReleaseRequest: Equatable, Sendable {
    /// Always a GET with no body.
    public let url: URL
    public let headers: [ReleaseRequestHeader]
    /// A longer body is dropped unread.
    public let byteLimit: Int
    /// For the whole exchange, redirects included.
    public let timeout: Duration

    public init(url: URL, headers: [ReleaseRequestHeader], byteLimit: Int, timeout: Duration) {
        self.url = url
        self.headers = headers
        self.byteLimit = byteLimit
        self.timeout = timeout
    }
}

/// Why no reply came back to read.
public enum ReleaseFetchFailure: Error, Equatable, Sendable {
    /// Offline, timed out, TLS, a refused connection.
    case transport(String)
    /// The body passed `ReleaseRequest.byteLimit`.
    case tooLarge
}

/// Reaches GitHub for the latest release. Sends exactly `request` once: no
/// cookies, credentials or cache, redirects only where
/// `UpdateCheck.followsRedirect(to:)` allows. A refused redirect comes back
/// as its own 3xx reply.
public protocol ReleaseFeed: Sendable {
    func fetch(_ request: ReleaseRequest) async -> Result<HTTPReply, ReleaseFetchFailure>
}

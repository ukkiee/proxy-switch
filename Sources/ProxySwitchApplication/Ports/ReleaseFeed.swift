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

/// A reply as the check reads it. Header names are lowercased, so a lookup
/// does not depend on how the server spelled them.
public struct ReleaseReply: Equatable, Sendable {
    public let status: Int
    public let body: Data
    public let headers: [String: String]

    public init(status: Int, body: Data, headers: [String: String] = [:]) {
        self.status = status
        self.body = body
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
    }

    public func header(_ name: String) -> String? { headers[name.lowercased()] }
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
    func fetch(_ request: ReleaseRequest) async -> Result<ReleaseReply, ReleaseFetchFailure>
}

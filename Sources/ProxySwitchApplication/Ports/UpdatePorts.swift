import Foundation

/// Why a file of the update did not arrive whole.
public enum UpdateDownloadFailure: Error, Equatable, Sendable {
    /// Offline, timed out, TLS, a refused redirect's connection.
    case transport(String)
    /// Any final answer but 200, a refused redirect's 3xx included.
    case status(Int)
    /// More bytes than `UpdateFileRole.byteLimit`.
    case tooLarge
    /// The bytes came but could not be written.
    case file(String)
}

/// Fetches one file of an update, only when the user asked to install it.
/// The same session rules as `ReleaseFeed`: no cookies, credentials or cache.
/// Redirects only where `UpdatePackage.followsRedirect(to:)` allows.
public protocol UpdateDownloader: Sendable {
    /// Writes the body to `destination`, which must not exist yet. Stops at
    /// `file.role.byteLimit` bytes and after `file.role.timeout`.
    func download(_ file: UpdateFile, to destination: String) async -> Result<Void, UpdateDownloadFailure>
}

public struct UpdateFilesFailure: Error, Equatable, Sendable {
    public let path: String
    public let reason: String

    public init(path: String, reason: String) {
        self.path = path
        self.reason = reason
    }
}

/// The few file operations an update needs, beside `CommandRunner` for
/// hdiutil, codesign and ditto.
public protocol UpdateFiles: Sendable {
    /// The user's temporary folder, where downloads and the mount point go.
    var temporaryDirectory: String { get }
    /// A new, empty folder with a unique name in `parent`, readable by this user only.
    func makeUniqueFolder(in parent: String, prefix: String) throws(UpdateFilesFailure) -> String
    func makeFolder(_ path: String) throws(UpdateFilesFailure)
    /// The whole file; files over `limit` bytes are refused unread.
    func read(_ path: String, limit: Int) throws(UpdateFilesFailure) -> Data
    func exists(_ path: String) -> Bool
    /// access(2) W_OK as this process, asked at the moment it is needed.
    func isWritable(_ path: String) -> Bool
    /// Best effort: whatever is left is in a folder no one else reads.
    func remove(_ path: String)
}

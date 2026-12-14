import Darwin
import Foundation

public enum FileReadFailure: Error, Equatable, Sendable {
    /// The file system says nothing is there (ENOENT, ENOTDIR).
    case notFound
    /// Something is or may be there and did not read: the errno.
    case failed(code: Int32)
}

public struct FileWriteFailure: Error, Equatable, Sendable {
    public let path: String
    public let code: Int32

    public init(path: String, code: Int32) {
        self.path = path
        self.code = code
    }
}

/// The file calls `ConfigStore` makes. The app hands in `LocalFileSystem`;
/// tests hand in a fake.
public protocol FileSystem: Sendable {
    func read(_ path: String) throws(FileReadFailure) -> Data
    /// Creates or truncates the file, owner-only (0600): header values may be
    /// tokens. Flushed to disk before it returns.
    func write(_ data: Data, to path: String) throws(FileWriteFailure)
    /// rename(2): replaces `destination` in one step, and needs no read
    /// permission on the file.
    func rename(_ path: String, to destination: String) throws(FileWriteFailure)
    /// Best effort; a file left behind is only clutter.
    func remove(_ path: String)
    /// The folder and its parents, owner-only; one already there is fine.
    func createDirectory(_ path: String) throws(FileWriteFailure)
}

public struct LocalFileSystem: FileSystem {
    public init() {}

    public func read(_ path: String) throws(FileReadFailure) -> Data {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else {
            let code = errno
            throw code == ENOENT || code == ENOTDIR ? .notFound : .failed(code: code)
        }
        defer { close(fd) }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count < 0 {
                let code = errno
                if code == EINTR { continue }
                throw .failed(code: code)
            }
            if count == 0 { return data }
            data.append(contentsOf: buffer[0..<count])
        }
    }

    public func write(_ data: Data, to path: String) throws(FileWriteFailure) {
        let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { throw FileWriteFailure(path: path, code: errno) }
        defer { close(fd) }
        var failure: Int32?
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress! + offset, bytes.count - offset)
                if count < 0 {
                    if errno == EINTR { continue }
                    failure = errno
                    return
                }
                offset += count
            }
        }
        if let failure { throw FileWriteFailure(path: path, code: failure) }
        guard fsync(fd) == 0 else { throw FileWriteFailure(path: path, code: errno) }
    }

    public func rename(_ path: String, to destination: String) throws(FileWriteFailure) {
        guard Darwin.rename(path, destination) == 0 else { throw FileWriteFailure(path: path, code: errno) }
    }

    public func remove(_ path: String) {
        unlink(path)
    }

    public func createDirectory(_ path: String) throws(FileWriteFailure) {
        var built = path.hasPrefix("/") ? "" : "."
        for component in path.split(separator: "/") {
            built += "/" + component
            if mkdir(built, 0o700) != 0, errno != EEXIST {
                throw FileWriteFailure(path: built, code: errno)
            }
        }
    }
}

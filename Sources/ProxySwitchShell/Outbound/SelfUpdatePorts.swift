import Darwin
import Foundation
import ProxySwitchApplication

/// An update file through a session that keeps nothing, as the release check's.
public struct GitHubUpdateDownloader: UpdateDownloader {
    /// Silence on an open connection longer than this ends the download.
    static let idleTimeout: TimeInterval = 30
    private static let chunk = 64 * 1024

    public init() {}

    public func download(_ file: UpdateFile, to destination: String) async -> Result<Void, UpdateDownloadFailure> {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = Self.idleTimeout
        configuration.timeoutIntervalForResource = Double(file.role.timeout.components.seconds)
        let session = URLSession(configuration: configuration, delegate: DownloadRedirectGuard(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var sent = URLRequest(url: file.url)
        sent.httpMethod = "GET"
        sent.httpShouldHandleCookies = false
        let limit = file.role.byteLimit
        do {
            let (bytes, response) = try await session.bytes(for: sent)
            guard let http = response as? HTTPURLResponse else { return .failure(.transport("not an HTTP response")) }
            guard http.statusCode == 200 else { return .failure(.status(http.statusCode)) }
            if http.expectedContentLength > Int64(limit) { return .failure(.tooLarge) }
            // O_EXCL: the destination is a new name in a folder this app just made.
            let descriptor = open(destination, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { return .failure(.file("\(destination): \(String(cString: strerror(errno)))")) }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            var buffer = Data()
            buffer.reserveCapacity(Self.chunk)
            var total = 0
            for try await byte in bytes {
                total += 1
                guard total <= limit else { return .failure(.tooLarge) }
                buffer.append(byte)
                if buffer.count >= Self.chunk {
                    try handle.write(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            try handle.write(contentsOf: buffer)
            try handle.close()
            return .success(())
        } catch let error as URLError {
            return .failure(.transport(error.localizedDescription))
        } catch {
            return .failure(.file(error.localizedDescription))
        }
    }
}

/// Follows a redirect only to GitHub's release hosts; URLSession then hands back the 3xx itself.
private final class DownloadRedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        UpdatePackage.followsRedirect(to: request.url) ? request : nil
    }
}

public struct LocalUpdateFiles: UpdateFiles {
    public init() {}

    public var temporaryDirectory: String { NSTemporaryDirectory() }

    public func makeUniqueFolder(in parent: String, prefix: String) throws(UpdateFilesFailure) -> String {
        var template = Array(((parent as NSString).appendingPathComponent(prefix + "XXXXXX")).utf8CString)
        // mkdtemp makes the folder 0700 and returns a pointer into the template's
        // storage, which is valid only inside this closure; the path and errno
        // are both read before it ends.
        let made: Result<String, UpdateFilesFailure> = template.withUnsafeMutableBufferPointer { buffer in
            guard let name = mkdtemp(buffer.baseAddress!) else {
                return .failure(UpdateFilesFailure(path: parent, reason: String(cString: strerror(errno))))
            }
            return .success(String(cString: name))
        }
        return try made.get()
    }

    public func makeFolder(_ path: String) throws(UpdateFilesFailure) {
        guard mkdir(path, 0o700) == 0 else { throw UpdateFilesFailure(path: path, reason: String(cString: strerror(errno))) }
    }

    public func read(_ path: String, limit: Int) throws(UpdateFilesFailure) -> Data {
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? nil
        guard let size else { throw UpdateFilesFailure(path: path, reason: "not readable") }
        guard size <= limit else { throw UpdateFilesFailure(path: path, reason: "larger than \(limit) bytes") }
        do { return try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) } catch {
            throw UpdateFilesFailure(path: path, reason: error.localizedDescription)
        }
    }

    public func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    public func isWritable(_ path: String) -> Bool { access(path, W_OK) == 0 }

    public func remove(_ path: String) { try? FileManager.default.removeItem(atPath: path) }
}

public struct DetachedLaunchFailure: Error, Equatable, Sendable {
    public let reason: String
}

/// Starts a program that outlives this app: its own session, so the app's
/// end does not take it along, and no inherited descriptors but /dev/null
/// for 0, 1 and 2. An inherited owner.lock descriptor would keep the flock
/// held after the app quits, and the relaunched app would give up waiting.
public enum DetachedLauncher {
    public static func launch(_ executable: String, _ arguments: [String]) throws(DetachedLaunchFailure) -> pid_t {
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { throw DetachedLaunchFailure(reason: "posix_spawnattr_init") }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0 else {
            throw DetachedLaunchFailure(reason: "posix_spawnattr_setflags")
        }
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw DetachedLaunchFailure(reason: "posix_spawn_file_actions_init") }
        defer { posix_spawn_file_actions_destroy(&actions) }
        for (descriptor, mode) in [(Int32(0), O_RDONLY), (1, O_WRONLY), (2, O_WRONLY)] {
            guard posix_spawn_file_actions_addopen(&actions, descriptor, "/dev/null", mode, 0) == 0 else {
                throw DetachedLaunchFailure(reason: "posix_spawn_file_actions_addopen")
            }
        }
        let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
        defer { for pointer in argv { free(pointer) } }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, executable, &actions, &attributes, argv, environ)
        guard result == 0 else { throw DetachedLaunchFailure(reason: "\(executable): \(String(cString: strerror(result)))") }
        return pid
    }
}

/// The version an install was started for, kept across the relaunch.
@MainActor
struct UpdateInstallDefaults {
    let defaults: UserDefaults
    static let key = "updateInstallingVersion"

    /// A value the app would not have written reads as none.
    func load() -> ReleaseVersion? { defaults.string(forKey: Self.key).flatMap(ReleaseVersion.init(bundleVersion:)) }

    func save(_ version: ReleaseVersion?) {
        if let version { defaults.set(version.description, forKey: Self.key) } else { defaults.removeObject(forKey: Self.key) }
    }
}

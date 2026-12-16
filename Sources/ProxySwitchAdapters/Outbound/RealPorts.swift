import Darwin
import Foundation
import ProxySwitchApplication
import Security
import Synchronization

/// The real clock: ContinuousClock time since this value was made.
public struct SystemClock: ControlClock {
    private let origin = ContinuousClock.now

    public init() {}

    public func now() -> Duration { ContinuousClock.now - origin }

    public func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}

/// Runs a program with Foundation's Process and collects stdout and stderr.
/// Never waits with `waitUntilExit`: it turns the calling thread's run loop,
/// and the end of a task launched on another thread can be missed there,
/// leaving the wait spinning after the program is gone. The end arrives
/// through `terminationHandler` and the pipes' readability handlers instead,
/// neither of which needs any particular thread or queue to be free.
public struct ProcessCommandRunner: CommandRunner {
    /// Past the deadline: SIGTERM, this long to end, SIGKILL, this long again,
    /// then the call returns whether or not the end was seen.
    public static let stopGrace = Duration.seconds(1)

    public init() {}

    public func run(_ executable: String, _ arguments: [String], deadline: Duration) async throws(CommandFailure) -> CommandOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        let run = CommandRun()
        // Drained as data comes, so a chatty program never blocks on a full pipe.
        out.fileHandleForReading.readabilityHandler = { handle in run.read(handle, into: .stdout) }
        err.fileHandleForReading.readabilityHandler = { handle in run.read(handle, into: .stderr) }
        // Set before run(): a program that ends at once still reports here.
        process.terminationHandler = { finished in run.exited(finished.terminationStatus) }
        do { try process.run() } catch {
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            throw .launchFailed("\(executable): \(error.localizedDescription)")
        }
        let pid = process.processIdentifier
        let grace = Self.stopGrace
        let result: Result<CommandOutput, CommandFailure> = await withCheckedContinuation { continuation in
            run.onFinish { output in
                continuation.resume(returning: output.map(Result.success) ?? .failure(.timedOut(executable: executable, arguments: arguments, deadline: deadline)))
            }
            // Weak: a command that finished early must not keep its pipes and
            // output until the deadline. While it runs, this call holds them.
            let queue = DispatchQueue.global()
            queue.asyncAfter(deadline: .now() + deadline.timeInterval) { [weak run, weak out, weak err] in
                guard let run, run.expire() else { return }
                run.signal(pid, SIGTERM)
                queue.asyncAfter(deadline: .now() + grace.timeInterval) { [weak run, weak out, weak err] in
                    run?.signal(pid, SIGKILL)
                    // A child of the program may still hold a pipe open; stop reading and return.
                    queue.asyncAfter(deadline: .now() + grace.timeInterval) { [weak run, weak out, weak err] in
                        out?.fileHandleForReading.readabilityHandler = nil
                        err?.fileHandleForReading.readabilityHandler = nil
                        run?.giveUp()
                    }
                }
            }
        }
        for pipe in [out, err] {
            pipe.fileHandleForReading.readabilityHandler = nil
            try? pipe.fileHandleForReading.close()
        }
        // Kept alive until its handlers have run.
        withExtendedLifetime(process) {}
        return try result.get()
    }
}

extension Duration {
    var timeInterval: TimeInterval {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}

/// One command's progress: both pipes at end of file and the exit seen means
/// done. Calls `finish` exactly once, with nil when the deadline passed first.
private final class CommandRun: Sendable {
    enum Stream { case stdout, stderr }

    private struct State {
        var stdout = Data()
        var stderr = Data()
        var stdoutClosed = false
        var stderrClosed = false
        var exitCode: Int32?
        var expired = false
        var finish: (@Sendable (CommandOutput?) -> Void)?
        var finished = false
    }

    private let state = Mutex(State())

    func onFinish(_ body: @escaping @Sendable (CommandOutput?) -> Void) {
        let ready = state.withLock { state -> (@Sendable () -> Void)? in
            state.finish = body
            return Self.take(&state)
        }
        ready?()
    }

    func read(_ handle: FileHandle, into stream: Stream) {
        let data = handle.availableData
        // At end of file the handler would be called again and again.
        if data.isEmpty { handle.readabilityHandler = nil }
        let ready = state.withLock { state -> (@Sendable () -> Void)? in
            switch (stream, data.isEmpty) {
            case (.stdout, true): state.stdoutClosed = true
            case (.stderr, true): state.stderrClosed = true
            case (.stdout, false): state.stdout.append(data)
            case (.stderr, false): state.stderr.append(data)
            }
            return Self.take(&state)
        }
        ready?()
    }

    func exited(_ code: Int32) {
        let ready = state.withLock { state -> (@Sendable () -> Void)? in
            state.exitCode = code
            return Self.take(&state)
        }
        ready?()
    }

    /// The deadline passed. False when the command had already finished.
    func expire() -> Bool {
        state.withLock { state in
            guard !state.finished else { return false }
            state.expired = true
            return true
        }
    }

    /// Only while the exit is unseen: once seen, the pid may already belong to another process.
    func signal(_ pid: Int32, _ number: Int32) {
        state.withLock { state in
            if state.exitCode == nil { kill(pid, number) }
        }
    }

    func giveUp() {
        let ready = state.withLock { state -> (@Sendable () -> Void)? in
            guard !state.finished, let finish = state.finish else { return nil }
            state.finished = true
            state.finish = nil
            return { finish(nil) }
        }
        ready?()
    }

    private static func take(_ state: inout State) -> (@Sendable () -> Void)? {
        guard !state.finished, let finish = state.finish, state.stdoutClosed, state.stderrClosed, let code = state.exitCode else { return nil }
        state.finished = true
        state.finish = nil
        if state.expired { return { finish(nil) } }
        let output = CommandOutput(exitCode: code, stdout: String(decoding: state.stdout, as: UTF8.self),
                                   stderr: String(decoding: state.stderr, as: UTF8.self))
        state.stdout = Data()
        state.stderr = Data()
        return { finish(output) }
    }
}

public struct FoundationProcessLauncher: ProcessLauncher {
    public init() {}

    public func launch(_ executable: String, _ arguments: [String]) throws(LaunchFailure) -> any RunningProcess {
        try LaunchedProcess(executable: executable, arguments: arguments)
    }
}

final class LaunchedProcess: RunningProcess, @unchecked Sendable {
    // Process is not Sendable; it is only touched in init and terminate(), and
    // Foundation documents terminate() as callable from any thread.
    private let process = Process()
    private let lines: AsyncStream<String>
    private let lineIterator: Locked<AsyncStream<String>.Iterator?>
    private let ended = Locked<(end: ProcessEnd?, waiters: [CheckedContinuation<ProcessEnd, Never>])>((nil, []))
    private let stderrTail = Locked(Data())
    private static let stderrLimit = 8 * 1024
    let pid: Int32

    init(executable: String, arguments: [String]) throws(LaunchFailure) {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        let (stream, continuation) = AsyncStream<String>.makeStream()
        lines = stream
        lineIterator = Locked(nil)
        let pending = Locked(Data())
        out.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                let rest = pending.withLock { buffer in defer { buffer = Data() }; return buffer }
                if !rest.isEmpty { continuation.yield(String(decoding: rest, as: UTF8.self)) }
                continuation.finish()
                return
            }
            let complete: [String] = pending.withLock { buffer in
                buffer.append(data)
                var found: [String] = []
                while let newline = buffer.firstIndex(of: 0x0A) {
                    found.append(String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self))
                    buffer = Data(buffer[buffer.index(after: newline)...])
                }
                return found
            }
            for line in complete { continuation.yield(line) }
        }
        let tail = stderrTail
        err.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            tail.withLock { buffer in
                buffer.append(data)
                if buffer.count > Self.stderrLimit { buffer = Data(buffer.suffix(Self.stderrLimit)) }
            }
        }
        let ended = self.ended
        process.terminationHandler = { finished in
            let end: ProcessEnd = finished.terminationReason == .uncaughtSignal ? .signaled(finished.terminationStatus) : .exited(finished.terminationStatus)
            let waiters = ended.withLock { state in
                state.end = end
                defer { state.waiters = [] }
                return state.waiters
            }
            for waiter in waiters { waiter.resume(returning: end) }
        }
        do { try process.run() } catch { throw LaunchFailure(detail: "\(executable): \(error.localizedDescription)") }
        pid = process.processIdentifier
        lineIterator.withLock { $0 = stream.makeAsyncIterator() }
    }

    func nextLine() async -> String? {
        // One reader at a time is all the supervisor needs; the iterator is moved out while in use.
        guard var iterator = lineIterator.withLock({ value in defer { value = nil }; return value }) else { return nil }
        let line = await iterator.next()
        lineIterator.withLock { $0 = iterator }
        return line
    }

    func wait() async -> ProcessEnd {
        await withCheckedContinuation { continuation in
            let done: ProcessEnd? = ended.withLock { state in
                if let end = state.end { return end }
                state.waiters.append(continuation)
                return nil
            }
            if let done { continuation.resume(returning: done) }
        }
    }

    var hasEnded: Bool { ended.withLock { $0.end != nil } }

    func errorOutput() -> String {
        String(decoding: stderrTail.withLock { $0 }, as: UTF8.self)
    }

    func terminate() {
        guard !hasEnded else { return }
        kill(pid, SIGTERM)
    }
}

/// URLSession with a fresh session per request: a session that once went
/// straight to the real server would reuse that connection on the next try.
public struct URLSessionHTTPClient: HTTPClient {
    public init() {}

    public func send(_ request: HTTPRequest) async -> Result<HTTPReply, HTTPFailure> {
        let configuration: URLSessionConfiguration
        switch request.route {
        case .systemProxy:
            configuration = URLSessionConfiguration.default
        case .direct:
            configuration = URLSessionConfiguration.ephemeral
            configuration.connectionProxyDictionary = [:]
        }
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        let seconds = Double(request.timeout.components.seconds) + Double(request.timeout.components.attoseconds) / 1e18
        configuration.timeoutIntervalForRequest = seconds
        configuration.timeoutIntervalForResource = seconds
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        if let body = request.body {
            urlRequest.httpBody = body
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        do {
            let (data, response) = try await session.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse else { return .failure(HTTPFailure(detail: "not an HTTP response")) }
            return .success(HTTPReply(status: http.statusCode, body: data))
        } catch {
            return .failure(HTTPFailure(detail: error.localizedDescription))
        }
    }
}

/// The login keychain, named explicitly: the certificate is added to it and
/// looked up and deleted in it alone, never in another keychain of the
/// search list that may hold a copy the person keeps.
public enum LoginKeychain {
    public static var path: String { NSHomeDirectory() + "/Library/Keychains/login.keychain-db" }

    /// nil when there is no login keychain file to open.
    public static func open() -> SecKeychain? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        return (KeychainOpener() as any KeychainOpening).open(path)
    }

    /// Every certificate item in `keychain` only, as references.
    public static func certificatesQuery(in keychain: SecKeychain) -> [String: Any] {
        [
            kSecClass as String: kSecClassCertificate,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnRef as String: true,
            kSecMatchSearchList as String: [keychain],
        ]
    }

    public static func addQuery(_ certificate: SecCertificate, to keychain: SecKeychain) -> [String: Any] {
        [kSecClass as String: kSecClassCertificate, kSecValueRef as String: certificate, kSecUseKeychain as String: keychain]
    }
}

// SecKeychainOpen is deprecated with the rest of SecKeychain, yet a
// SecKeychainRef is the only value kSecUseKeychain and kSecMatchSearchList
// take. Called through a protocol so the one deprecated call does not warn.
private protocol KeychainOpening {
    func open(_ path: String) -> SecKeychain?
}

private struct KeychainOpener: KeychainOpening {
    @available(macOS, deprecated: 10.10)
    func open(_ path: String) -> SecKeychain? {
        var keychain: SecKeychain?
        guard SecKeychainOpen(path, &keychain) == errSecSuccess else { return nil }
        return keychain
    }
}

/// The login keychain, through Security. Reads only.
public struct KeychainTrustReader: TrustReader {
    public init() {}

    public func lookup(certificateDER: Data) -> TrustLookup {
        guard let wanted = SecCertificateCreateWithData(nil, certificateDER as CFData) else { return .lookupFailed("not a DER certificate") }
        guard let login = LoginKeychain.open() else { return .lookupFailed("the login keychain did not open") }
        let query = LoginKeychain.certificatesQuery(in: login)
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound { return .notInKeychain }
        guard status == errSecSuccess, let items = found as? [SecCertificate] else { return .lookupFailed("SecItemCopyMatching \(status)") }
        let bytes = SecCertificateCopyData(wanted) as Data
        guard items.contains(where: { SecCertificateCopyData($0) as Data == bytes }) else { return .notInKeychain }

        var settings: CFArray?
        let trustStatus = SecTrustSettingsCopyTrustSettings(wanted, .user, &settings)
        if trustStatus == errSecItemNotFound { return .inKeychainWithoutSSLTrust }
        guard trustStatus == errSecSuccess, let entries = settings as? [[String: Any]] else {
            return .lookupFailed("SecTrustSettingsCopyTrustSettings \(trustStatus)")
        }
        // An empty list means trusted as a root for every policy.
        if entries.isEmpty { return .trustedForSSL }
        let trusts = entries.contains { entry in
            if let result = entry[kSecTrustSettingsResult as String] as? Int,
               result != Int(SecTrustSettingsResult.trustRoot.rawValue), result != Int(SecTrustSettingsResult.trustAsRoot.rawValue) {
                return false
            }
            guard let policy = entry[kSecTrustSettingsPolicy as String] else { return true }
            guard CFGetTypeID(policy as CFTypeRef) == SecPolicyGetTypeID() else { return false }
            let properties = SecPolicyCopyProperties(policy as! SecPolicy) as? [String: Any]
            return (properties?[kSecPolicyOid as String] as? String) == (kSecPolicyAppleSSL as String)
        }
        return trusts ? .trustedForSSL : .inKeychainWithoutSSLTrust
    }
}

/// Watches the folder (an atomic save renames into it) and the file itself
/// (an editor may write in place). Callbacks come on a private queue.
public struct DispatchFileWatcher: FileWatcher {
    public init() {}

    public func watch(directory: String, file: String, onChange: @escaping @Sendable () -> Void) -> any FileWatch {
        DispatchWatch(directory: directory, file: file, onChange: onChange)
    }
}

final class DispatchWatch: FileWatch, @unchecked Sendable {
    // Sources are created and replaced only on `queue`.
    private let queue = DispatchQueue(label: "proxy-switch.settings-watch")
    private var directorySource: (any DispatchSourceFileSystemObject)?
    private var fileSource: (any DispatchSourceFileSystemObject)?
    private let file: String
    private let onChange: @Sendable () -> Void

    init(directory: String, file: String, onChange: @escaping @Sendable () -> Void) {
        self.file = file
        self.onChange = onChange
        queue.sync {
            directorySource = source(for: directory, mask: [.write, .rename, .delete]) { [weak self] in self?.changed() }
            rearmFile()
        }
    }

    private func source(for path: String, mask: DispatchSource.FileSystemEvent, handler: @escaping () -> Void) -> (any DispatchSourceFileSystemObject)? {
        let fd = open(path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: mask, queue: queue)
        source.setEventHandler(handler: handler)
        source.setCancelHandler { close(fd) }
        source.resume()
        return source
    }

    private func rearmFile() {
        fileSource?.cancel()
        fileSource = source(for: file, mask: [.write, .extend, .rename, .delete]) { [weak self] in self?.changed() }
    }

    private func changed() {
        rearmFile()
        onChange()
    }

    func cancel() {
        queue.sync {
            directorySource?.cancel()
            fileSource?.cancel()
            directorySource = nil
            fileSource = nil
        }
    }
}

/// A value behind a lock that closures can capture (Mutex cannot be copied
/// into an escaping closure).
final class Locked<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()

    init(_ value: Value) {
        self.value = value
    }

    func withLock<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }
}

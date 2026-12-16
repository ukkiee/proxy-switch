import Foundation

/// The outside world the control layer reaches through. The app and `pxs`
/// hand in the real implementations (`RealPorts.swift`); tests hand in fakes.

public struct CommandOutput: Equatable, Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

/// The program could not be started at all (missing, not executable).
public struct LaunchFailure: Error, Equatable, Sendable {
    public let detail: String
    public init(detail: String) { self.detail = detail }
}

/// Why a command gave no output to read.
public enum CommandFailure: Error, Equatable, Sendable {
    /// The program could not be started at all (missing, not executable).
    case launchFailed(String)
    /// Still running at the deadline: it was stopped and its output dropped.
    case timedOut(executable: String, arguments: [String], deadline: Duration)
}

/// Runs a program to completion and collects its output.
public protocol CommandRunner: Sendable {
    /// Returns or throws within `deadline` plus a short stop grace, whatever
    /// the program does.
    func run(_ executable: String, _ arguments: [String], deadline: Duration) async throws(CommandFailure) -> CommandOutput
}

/// Monotonic time and sleeping. Tests use a clock whose sleeps return at once
/// and move its time forward, so timeouts are checked without waiting.
public protocol ControlClock: Sendable {
    func now() -> Duration
    /// Throws CancellationError when the task is cancelled.
    func sleep(for duration: Duration) async throws
}

public enum ProcessEnd: Equatable, Sendable {
    case exited(Int32)
    case signaled(Int32)
}

/// A started child process.
public protocol RunningProcess: AnyObject, Sendable {
    var pid: Int32 { get }
    /// The next stdout line without its newline; nil once stdout is closed.
    func nextLine() async -> String?
    /// Waits for the process to end. Every caller gets the same answer.
    func wait() async -> ProcessEnd
    var hasEnded: Bool { get }
    /// What the process wrote on stderr so far, at most the last few KiB.
    func errorOutput() -> String
    /// SIGTERM.
    func terminate()
}

public protocol ProcessLauncher: Sendable {
    func launch(_ executable: String, _ arguments: [String]) throws(LaunchFailure) -> any RunningProcess
}

public enum HTTPRoute: Equatable, Sendable {
    /// Through whatever the system proxy settings say, as a browser would.
    case systemProxy
    /// Straight to the address, ignoring proxy settings.
    case direct
}

public struct HTTPRequest: Equatable, Sendable {
    public var method: String
    public var url: URL
    public var route: HTTPRoute
    public var timeout: Duration
    /// Sent as application/json when set.
    public var body: Data?

    public init(method: String = "GET", url: URL, route: HTTPRoute, timeout: Duration, body: Data? = nil) {
        self.method = method
        self.url = url
        self.route = route
        self.timeout = timeout
        self.body = body
    }
}

public struct HTTPReply: Equatable, Sendable {
    public let status: Int
    public let body: Data
    public init(status: Int, body: Data) {
        self.status = status
        self.body = body
    }
}

public struct HTTPFailure: Error, Equatable, Sendable {
    public let detail: String
    public init(detail: String) { self.detail = detail }
}

public protocol HTTPClient: Sendable {
    func send(_ request: HTTPRequest) async -> Result<HTTPReply, HTTPFailure>
}

/// What the keychain says about one certificate.
public enum TrustLookup: Equatable, Sendable {
    case notInKeychain
    case inKeychainWithoutSSLTrust
    case trustedForSSL
    /// The keychain could not be asked; the OSStatus or a reason.
    case lookupFailed(String)
}

/// Reads keychain state; never writes it.
public protocol TrustReader: Sendable {
    func lookup(certificateDER: Data) -> TrustLookup
}

/// Watches a folder and calls back after something in it changed.
public protocol FileWatcher: Sendable {
    func watch(directory: String, file: String, onChange: @escaping @Sendable () -> Void) -> any FileWatch
}

/// Tells when the network setup changed: a service came or went, or the
/// primary interface moved. Callbacks may come in bursts and on any thread.
public protocol NetworkChangeMonitor: Sendable {
    func watch(onChange: @escaping @Sendable () -> Void) -> any NetworkWatch
}

public protocol NetworkWatch: Sendable {
    func cancel()
}

public protocol FileWatch: Sendable {
    func cancel()
}

/// The router the default route goes through: its IPv4 address and its
/// hardware address as the Mac's ARP table holds it, lowercase and
/// colon-separated. Together they tell one LAN from another that hands out
/// the same addresses.
public struct LANRouter: Equatable, Sendable {
    public let address: String
    public let hardwareAddress: String

    public init(address: String, hardwareAddress: String) {
        self.address = address
        self.hardwareAddress = hardwareAddress
    }
}

/// A router that could not be read is never the same as one that was.
public enum RouterReading: Equatable, Sendable {
    case found(LANRouter)
    /// Why not: no router in the default route, or no ARP entry for it yet.
    case unreadable(String)
}

/// Where the Mac is on its LAN: its own IPv4 address and the router.
public struct LANNetwork: Equatable, Sendable {
    public let address: String
    public let router: RouterReading

    public init(address: String, router: RouterReading) {
        self.address = address
        self.router = router
    }
}

/// The interface the Mac reaches the network through.
public protocol LANAddressReader: Sendable {
    /// nil when no interface carries the default route over IPv4.
    func primaryNetwork() -> LANNetwork?
}

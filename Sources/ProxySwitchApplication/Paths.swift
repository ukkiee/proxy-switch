import Foundation

/// Values not settled yet live here and nowhere else.
public enum ControlConstants {
    /// Placeholder until the app's bundle ID is chosen. `pxs` opens the app by it.
    public static let appBundleID = "app.proxyswitch.ProxySwitch"
    /// What `pxs` passes when it opens the app: no window, no panel.
    public static let backgroundLaunchArgument = "--background"
    /// Points `pxs` at another settings folder, for tests and trials.
    public static let configDirectoryVariable = "PXS_CONFIG_DIR"
    /// How long `pxs` waits for the socket after opening the app.
    public static let appLaunchWait = Duration.seconds(10)
    public static let appLaunchPoll = Duration.milliseconds(100)
    /// How long network changes are gathered before one recheck runs.
    public static let networkSettle = Duration.seconds(2)
    /// How long quitting waits for the change in progress before it puts the
    /// system settings back itself. Longer than one `NetworkSetup.deadline`,
    /// so a single hung call still ends through the normal path.
    public static let quitWait = Duration.seconds(15)
    /// How long a starting owner waits for the owner lock. An engine whose
    /// owner died holds it while it puts its own settings back; a running
    /// owner holds it for good, and then this only delays the refusal.
    public static let ownerLockWait = Duration.seconds(3)
    /// `open` that starts the app for `pxs`.
    public static let openDeadline = Duration.seconds(10)
}

/// Where everything sits inside the settings folder.
public struct ControlPaths: Equatable, Sendable {
    public let directory: String

    public init(directory: String) {
        self.directory = directory
    }

    public static var defaultDirectory: String {
        NSHomeDirectory() + "/Library/Application Support/Proxy Switch"
    }

    /// The settings file. Only the Controller writes it.
    public var settings: String { directory + "/settings.json" }
    /// The rules the running engine reads: the settings' rules plus any
    /// project rules. Written by the Controller before every start and reload.
    public var engineRules: String { directory + "/engine-rules.json" }
    /// What the system proxy fields held before Proxy Switch wrote them.
    /// Directly in the folder: `init(recordPath:)` relies on it.
    public var systemProxyRecord: String { directory + "/system-proxy.json" }

    /// The folder a `systemProxyRecord` path sits in, for the engine, which
    /// is given only the record path.
    public init(recordPath: String) {
        self.init(directory: (recordPath as NSString).deletingLastPathComponent)
    }
    public var socket: String { directory + "/control.sock" }
    /// Held with flock(2) by the running owner.
    public var ownerLock: String { directory + "/owner.lock" }
    public var caDirectory: String { directory + "/ca" }
    public var caKey: String { caDirectory + "/ca-key.pem" }
    public var caCertificate: String { caDirectory + "/ca-cert.pem" }
    /// Written by `pxs ca create` beside the PEM; removed with the CA.
    public var caCertificateDER: String { caDirectory + "/ca-cert.der" }
}

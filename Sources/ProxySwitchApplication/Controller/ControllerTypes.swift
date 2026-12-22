import Foundation
import ProxySwitchCore

/// Everything the Controller reaches the outside world through.
public struct ControllerEnvironment: Sendable {
    public var paths: ControlPaths
    public var fileSystem: any FileSystem
    /// Runs networksetup.
    public var commands: any CommandRunner
    public var launcher: any ProcessLauncher
    /// The `pxs` executable that runs `pxs engine`.
    public var engineExecutable: String
    public var http: any HTTPClient
    public var clock: any ControlClock
    public var trust: any TrustReader
    public var watcher: (any FileWatcher)?
    /// Passed as --parent-pid, so the engine ends when its owner does.
    public var parentPID: Int32
    public var newID: @Sendable () -> String
    public var reachLabel: @Sendable () -> String
    /// While on, a change rewrites the system proxy settings and checks again.
    public var networkMonitor: (any NetworkChangeMonitor)?
    /// Where the phone listener opens; nil leaves the phone connection unavailable.
    public var lanAddress: (any LANAddressReader)?
    /// Tells whether another process already listens on the phone port.
    public var listeningPorts: (any ListeningPorts)?
    /// A pairing token: `PhoneLink.tokenBytes` random bytes in hex.
    public var pairingToken: @Sendable () -> String

    public init(paths: ControlPaths, fileSystem: any FileSystem, commands: any CommandRunner, launcher: any ProcessLauncher,
                engineExecutable: String, http: any HTTPClient, clock: any ControlClock, trust: any TrustReader,
                watcher: (any FileWatcher)?, parentPID: Int32,
                newID: @escaping @Sendable () -> String = { "r-" + UUID().uuidString.lowercased().prefix(8) },
                reachLabel: @escaping @Sendable () -> String = { ReachCheck.defaultLabel() },
                networkMonitor: (any NetworkChangeMonitor)? = nil, lanAddress: (any LANAddressReader)? = nil,
                listeningPorts: (any ListeningPorts)? = nil, pairingToken: @escaping @Sendable () -> String = { PhoneLink.randomToken() }) {
        self.paths = paths
        self.fileSystem = fileSystem
        self.commands = commands
        self.launcher = launcher
        self.engineExecutable = engineExecutable
        self.http = http
        self.clock = clock
        self.trust = trust
        self.watcher = watcher
        self.parentPID = parentPID
        self.newID = newID
        self.reachLabel = reachLabel
        self.networkMonitor = networkMonitor
        self.lanAddress = lanAddress
        self.listeningPorts = listeningPorts
        self.pairingToken = pairingToken
    }
}

public enum PowerState: String, Codable, Sendable {
    case off, turningOn, on, problem
}

/// Why the state is "problem". Also what the app shows and notifies about.
public struct Problem: Equatable, Sendable, Codable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// The engine ended on its own; the system settings were put back.
        case engineExited
        case engineStartFailed
        case reachCheckFailed
        case systemProxyFailed
        /// While on, something else changed the services' proxy settings and
        /// requests no longer reach the engine; those services are left as found.
        case systemProxyChanged
        /// Turning off could not put every service back.
        case restoreIncomplete
    }

    public let kind: Kind
    public let message: String
    public let detail: JSONValue?
    /// The restore that came with it, when routing ended: what was put back
    /// and what still holds Proxy Switch settings.
    public let restore: RestoreSummary?

    public init(_ kind: Kind, _ message: String, detail: JSONValue? = nil, restore: RestoreSummary? = nil) {
        self.kind = kind
        self.message = message
        self.detail = detail
        self.restore = restore
    }
}

/// The settings file as last read, when it is not plainly fine.
public struct ConfigIssue: Equatable, Sendable, Codable {
    private enum CodingKeys: String, CodingKey { case kind, detail, movedTo, rejected }

    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// At startup the file did not read; it was moved to settings.json.bad.
        case setAside
        /// At startup the file did not read and could not be moved: changes are not saved.
        case couldNotSetAside
        /// An outside edit did not read or pass the checks; the previous rules stay.
        case rejectedEdit
        /// The file disappeared; the rules in memory stay.
        case fileMissing
    }

    public let kind: Kind
    public let detail: String
    /// Where the unreadable file was moved, for `setAside`.
    public var movedTo: String?
    /// Each rule the checks refused, "id: reason", for the CLI.
    public var rejected: [String] = []
    /// The same refusals, typed, for the app's words. Not sent on the socket.
    public var ruleProblems: [RuleProblem] = []
    /// Why the file did not read as a settings file, when it read at all.
    public var fileError: ConfigFileError?

    public init(kind: Kind, detail: String, movedTo: String? = nil, read: ConfigRead? = nil) {
        self.kind = kind
        self.detail = detail
        self.movedTo = movedTo
        if case .invalid(let error)? = read {
            if case .invalidRules(let problems) = error {
                ruleProblems = problems
                rejected = problems.map { "\($0.id): \($0.reason)" }
            } else {
                fileError = error
            }
        }
    }
}

/// Things that happened which the app tells the person once.
public struct Notice: Equatable, Sendable, Codable {
    public enum Kind: String, Codable, Sendable {
        /// An earlier run left services on a Proxy Switch URL; `services` were
        /// put back, `remaining` could not be.
        case leftoverRestored
    }

    public let kind: Kind
    public let services: [String]
    public let remaining: [String]

    public init(kind: Kind, services: [String], remaining: [String] = []) {
        self.kind = kind
        self.services = services
        self.remaining = remaining
    }
}

/// Read-only rules from `pxs on --config`, held until routing turns off.
public struct ProjectRules: Equatable, Sendable {
    public let path: String
    public let rules: [Rule]

    public init(path: String, rules: [Rule]) {
        self.path = path
        self.rules = rules
    }

    /// The same file with rules equal down to their bytes (`ConfigFile.isIdentical`).
    static func isSame(_ one: ProjectRules?, _ other: ProjectRules?) -> Bool {
        one?.path == other?.path && ConfigFile(rules: one?.rules ?? []).isIdentical(to: ConfigFile(rules: other?.rules ?? []))
    }

    /// The list the engine runs: the saved rules first, then the project's.
    public static func effective(_ config: ConfigFile, _ project: ProjectRules?) -> ConfigFile {
        config.replacing(rules: config.rules + (project?.rules ?? []))
    }
}

public struct EngineInfo: Equatable, Sendable, Codable {
    public let pid: Int32
    public let port: Int
    public let pacURL: String
    public let engineID: String
    public let hosts: [String]
    /// The enabled rules this engine runs, saved and project ones, as last
    /// confirmed by a reach check or a reload.
    public let ruleIDs: [String]
    public let checkedURL: String
    public let appliedServices: [String]
    public let failedServices: [String]

    public init(pid: Int32, port: Int, pacURL: String, engineID: String, hosts: [String], ruleIDs: [String], checkedURL: String,
                appliedServices: [String], failedServices: [String]) {
        self.pid = pid
        self.port = port
        self.pacURL = pacURL
        self.engineID = engineID
        self.hosts = hosts
        self.ruleIDs = ruleIDs
        self.checkedURL = checkedURL
        self.appliedServices = appliedServices
        self.failedServices = failedServices
    }
}

public struct ControllerStatus: Equatable, Sendable {
    public var power: PowerState
    public var problem: Problem?
    public var engine: EngineInfo?
    public var rules: [Rule]
    public var projectRules: ProjectRules?
    public var configIssue: ConfigIssue?
    public var notices: [Notice]
    /// Goes up with every change to the saved rules; an import confirmed
    /// against an older one is not applied.
    public var revision: Int
    /// Set only by `Controller.currentStatus()`, which answers without waiting:
    /// true while a change (turning on, a rule edit) is still running, so
    /// the rest is the last known state. nil elsewhere.
    public var changeInProgress: Bool?
    /// The phone connection while it is on.
    public var phone: PhoneStatus?
    /// Why the phone connection closed on its own, until it is turned on or off again.
    public var phoneEnded: PhoneEnd?
    /// The settings file's language. The app follows it; pxs prints English.
    public var language: LanguageChoice

    public init(power: PowerState, problem: Problem? = nil, engine: EngineInfo? = nil, rules: [Rule], projectRules: ProjectRules? = nil,
                configIssue: ConfigIssue? = nil, notices: [Notice] = [], revision: Int = 0, phone: PhoneStatus? = nil, phoneEnded: PhoneEnd? = nil,
                language: LanguageChoice = .system) {
        self.language = language
        self.phone = phone
        self.phoneEnded = phoneEnded
        self.revision = revision
        self.power = power
        self.problem = problem
        self.engine = engine
        self.rules = rules
        self.projectRules = projectRules
        self.configIssue = configIssue
        self.notices = notices
    }

    public var json: JSONValue {
        var object: [String: JSONValue] = [
            "power": .string(power.rawValue),
            "rules": .array(rules.map { JSONValue(encoding: $0) }),
            "notices": .array(notices.map { JSONValue(encoding: $0) }),
            "revision": .int(revision),
        ]
        object["problem"] = problem.map { JSONValue(encoding: $0) } ?? .null
        object["engine"] = engine.map { JSONValue(encoding: $0) } ?? .null
        object["configIssue"] = configIssue.map { JSONValue(encoding: $0) } ?? .null
        if let changeInProgress { object["changeInProgress"] = .bool(changeInProgress) }
        object["phone"] = phone?.json ?? .null
        object["phoneEnded"] = phoneEnded.map { .string($0.rawValue) } ?? .null
        object["projectRules"] = projectRules.map {
            .object(["path": .string($0.path), "rules": .array($0.rules.map { JSONValue(encoding: $0) })])
        } ?? .null
        return .object(object)
    }
}

/// A partial edit of one rule; nil leaves the field as it is.
public struct RuleUpdate: Equatable, Sendable {
    public var target: String?
    /// .some(nil) removes the name.
    public var name: String??
    /// .some(nil) removes the note.
    public var note: String??
    public var strip: Bool?
    public var keepHost: Bool?
    public var rewriteOrigin: Bool?
    /// Replaces every header.
    public var headers: [HeaderSetting]?
    public var cors: Bool?
    public var cacheOff: Bool?
    /// Replaces every response header.
    public var responseHeaders: [ResponseHeader]?
    public var keepResponseAddresses: Bool?
    /// .some(nil) removes the delay.
    public var delayMilliseconds: Int??
    /// .some(nil) removes the forced status, and with it the forced body,
    /// which has no use without one.
    public var forcedStatus: Int??
    /// .some(nil) removes the forced body.
    public var forcedBody: String??
    /// .some(nil) takes the rule out of its group.
    public var group: String??
    /// .some(nil) takes every method again.
    public var methods: Set<RuleMethod>??
    /// .some(nil) takes every request again, GraphQL or not.
    public var graphQLOperations: Set<String>??
    /// Each replaces its whole list; an empty list clears it.
    public var dropHeaders: [String]?
    public var dropResponseHeaders: [String]?
    public var cookies: [CookieSetting]?
    public var dropCookies: [String]?
    public var responseCookies: [String]?
    public var dropResponseCookies: [String]?
    /// .some(nil) sends the browser's own body again.
    public var replaceRequestBody: String??
    /// .some(nil) passes the target's body through again.
    public var replaceResponseBody: String??

    public init() {}
}

/// What `Controller.ruleHits()` found. Off is its own answer, apart from a
/// count of zero: nothing is counted while routing is off.
public enum RuleHitsReading: Equatable, Sendable {
    case off
    /// By rule id; a rule with no request this on period has no entry.
    case counting([String: RuleHit])
}

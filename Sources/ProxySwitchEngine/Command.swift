import Darwin
import Dispatch
import Foundation

/// What `pxs` was asked to do. User commands (map, on, off...) are not here yet.
public enum PXSCommand: Equatable, Sendable {
    /// `pxs engine --config <file> --ca-dir <folder> [--parent-pid <pid> [--proxy-record <file>]]`.
    /// With a record, an engine whose parent exits puts the system proxy
    /// settings back from it before it stops.
    case engine(config: String, caDirectory: String, parentPID: pid_t?, proxyRecord: String?)
    /// `pxs ca create --ca-dir <folder>`: the onboarding step, without trust.
    case createCA(caDirectory: String)

    public struct UsageError: Error, Equatable, Sendable {
        public let message: String
    }

    public static let usage = """
    usage: pxs engine --config <settings.json> --ca-dir <folder> [--parent-pid <pid> [--proxy-record <system-proxy.json>]]
           pxs ca create --ca-dir <folder>
    """

    public static func parse(_ arguments: [String]) throws(UsageError) -> PXSCommand {
        switch arguments.first {
        case "engine":
            let flags = try flagValues(Array(arguments.dropFirst()), allowed: ["--config", "--ca-dir", "--parent-pid", "--proxy-record"])
            guard let config = flags["--config"], let directory = flags["--ca-dir"] else {
                throw UsageError(message: "engine needs --config and --ca-dir")
            }
            var parent: pid_t?
            if let text = flags["--parent-pid"] {
                guard let value = pid_t(text), value > 1 else { throw UsageError(message: "--parent-pid must be a process id above 1") }
                parent = value
            }
            let record = flags["--proxy-record"]
            if record != nil, parent == nil { throw UsageError(message: "--proxy-record is used when the parent exits, so it needs --parent-pid") }
            return .engine(config: config, caDirectory: directory, parentPID: parent, proxyRecord: record)
        case "ca":
            guard arguments.count > 1, arguments[1] == "create" else { throw UsageError(message: "ca takes one subcommand: create") }
            let flags = try flagValues(Array(arguments.dropFirst(2)), allowed: ["--ca-dir"])
            guard let directory = flags["--ca-dir"] else { throw UsageError(message: "ca create needs --ca-dir") }
            return .createCA(caDirectory: directory)
        default:
            throw UsageError(message: "unknown command")
        }
    }

    private static func flagValues(_ arguments: [String], allowed: Set<String>) throws(UsageError) -> [String: String] {
        var values: [String: String] = [:]
        var index = 0
        while index < arguments.count {
            let flag = arguments[index]
            guard allowed.contains(flag) else { throw UsageError(message: "unknown argument: \(flag)") }
            guard index + 1 < arguments.count, !arguments[index + 1].isEmpty else { throw UsageError(message: "\(flag) needs a value") }
            guard values[flag] == nil else { throw UsageError(message: "\(flag) given twice") }
            values[flag] = arguments[index + 1]
            index += 2
        }
        return values
    }
}

/// Exit codes of `pxs engine` and `pxs ca create`. Each failure the caller
/// acts on differently has its own code.
public enum ExitStatus: Int32, Sendable, CaseIterable {
    /// SIGTERM or SIGINT, a finished `ca create`.
    case ok = 0
    case usage = 2
    case configMissing = 10
    case configUnreadable = 11
    case configInvalid = 12
    case caMissing = 20
    case caUnreadable = 21
    case caInvalid = 22
    case caExists = 23
    case caWriteFailed = 24
    /// The CA key is not a plain file private to this user.
    case caKeyExposed = 25
    case listenFailed = 30
    /// The --parent-pid process was gone at start or has exited since.
    case parentGone = 31

    static func of(_ failure: ConfigLoadFailure) -> ExitStatus {
        switch failure {
        case .missing: .configMissing
        case .unreadable: .configUnreadable
        case .invalid, .ruleProblems: .configInvalid
        }
    }
}

/// Puts back the system proxy settings an owner that is gone wrote, from the
/// record at `recordPath`, where this engine's `pacURL` still stands. Blocks
/// until done. The `pxs` executable supplies it from the control layer, which
/// this library does not depend on.
public typealias OwnerGoneRestore = (_ recordPath: String, _ pacURL: String) -> Void

/// Why a running engine stops.
enum EngineEnd: Equatable {
    /// SIGTERM or SIGINT: the owner is stopping it and puts the settings back itself.
    case signal
    /// The --parent-pid process exited: nobody else will put them back.
    case ownerGone
}

/// The order of the last steps. Restoring comes first, while the engine
/// still serves: until the settings are back, the browser still sends here.
struct EngineShutdown {
    let restore: (() -> Void)?
    let stopEngine: () -> Void

    func run(_ end: EngineEnd) -> ExitStatus {
        switch end {
        case .signal:
            stopEngine()
            return .ok
        case .ownerGone:
            restore?()
            stopEngine()
            return .parentGone
        }
    }
}

public enum PXSMain {
    /// Runs the command. For a started engine it does not return: the process
    /// ends from a signal or parent handler with the matching exit code.
    public static func run(_ arguments: [String], onOwnerGone: OwnerGoneRestore? = nil) -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        let command: PXSCommand
        do {
            command = try PXSCommand.parse(arguments)
        } catch {
            writeError(FailureBody(kind: "usage", path: "", detail: error.message))
            FileHandle.standardError.write(Data((PXSCommand.usage + "\n").utf8))
            return ExitStatus.usage.rawValue
        }
        switch command {
        case .createCA(let directory):
            return createCA(in: directory).rawValue
        case .engine(let config, let directory, let parent, let record):
            return runEngine(config: config, caDirectory: directory, parent: parent, record: record, onOwnerGone: onOwnerGone).rawValue
        }
    }

    private static func createCA(in directory: String) -> ExitStatus {
        do {
            _ = try CertificateAuthority.create(in: directory)
            print(AdminJSON.line(["event": "created", "certificate": CertificateAuthority.certificatePath(in: directory)]))
            return .ok
        } catch {
            switch error {
            case .alreadyExists(let path):
                writeError(FailureBody(kind: "caExists", path: path, detail: "a CA file is already there; nothing was written"))
                return .caExists
            case .writeFailed(let path, let code):
                writeError(FailureBody(kind: "caWriteFailed", path: path, detail: String(cString: strerror(code))))
                return .caWriteFailed
            case .signingFailed(let detail):
                writeError(FailureBody(kind: "caWriteFailed", path: directory, detail: detail))
                return .caWriteFailed
            }
        }
    }

    private static var keepAlive: [any DispatchSourceProtocol] = []

    private static func runEngine(config: String, caDirectory: String, parent: pid_t?, record: String?,
                                  onOwnerGone: OwnerGoneRestore?) -> ExitStatus {
        if let parent, !processExists(parent) {
            writeError(FailureBody(kind: "parentGone", path: "", detail: "process \(parent) is not running"))
            return .parentGone
        }
        let authority: CertificateAuthority
        do {
            authority = try CertificateAuthority.load(from: caDirectory)
        } catch {
            switch error {
            case .missing(let path):
                writeError(FailureBody(kind: "caMissing", path: path, detail: "no CA file here; run onboarding to create one"))
                return .caMissing
            case .unreadable(let path, let code):
                writeError(FailureBody(kind: "caUnreadable", path: path, detail: String(cString: strerror(code))))
                return .caUnreadable
            case .invalid(let path, let reason):
                writeError(FailureBody(kind: "caInvalid", path: path, detail: reason.rawValue))
                return .caInvalid
            case .keyExposed(let path, let reason):
                writeError(FailureBody(kind: "caKeyExposed", path: path, detail: reason.rawValue))
                return .caKeyExposed
            }
        }
        let engine: Engine
        do {
            engine = try Engine.startBlocking(configPath: config, authority: authority)
        } catch {
            switch error {
            case .config(let failure):
                writeError(FailureBody(failure))
                return ExitStatus.of(failure)
            case .tls(let detail), .listen(let detail):
                writeError(FailureBody(kind: "listenFailed", path: "", detail: detail))
                return .listenFailed
            }
        }
        print(engine.readyLine)
        fflush(stdout)

        let pacURL = engine.pacURL
        let restore: (() -> Void)? = record.flatMap { path in onOwnerGone.map { action in { action(path, pacURL) } } }
        let shutdown = EngineShutdown(restore: restore, stopEngine: { engine.stopBlocking() })
        func stop(_ end: EngineEnd) -> Never {
            exit(shutdown.run(end).rawValue)
        }
        for number in [SIGTERM, SIGINT, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler {
                guard number == SIGHUP else { stop(.signal) }
                switch engine.reload() {
                case .success(let book):
                    FileHandle.standardError.write(Data((String(decoding: AdminJSON.reloaded(ruleCount: book.config.rules.count), as: UTF8.self) + "\n").utf8))
                case .failure(let failure):
                    FileHandle.standardError.write(Data((String(decoding: AdminJSON.reloadFailed(failure), as: UTF8.self) + "\n").utf8))
                }
            }
            source.resume()
            keepAlive.append(source)
        }
        if let parent {
            let source = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .main)
            source.setEventHandler { stop(.ownerGone) }
            source.resume()
            keepAlive.append(source)
            // The parent may have exited before the watch was in place.
            if !processExists(parent) { stop(.ownerGone) }
        }
        dispatchMain()
    }

    private static func processExists(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    private static func writeError(_ body: FailureBody) {
        struct Line: Encodable { let error: FailureBody }
        FileHandle.standardError.write(Data((AdminJSON.line(Line(error: body)) + "\n").utf8))
    }
}

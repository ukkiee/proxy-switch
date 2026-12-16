import Foundation

/// The engine's exit codes (`ExitStatus` in ProxySwitchEngine). Kept here
/// because this target does not link NIO; a test fails when the two differ.
public enum EngineExitCode: Int32, CaseIterable, Sendable {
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
    case caKeyExposed = 25
    case listenFailed = 30
    case parentGone = 31
}

/// How an engine run ended, by meaning.
public enum EngineExit: Equatable, Sendable {
    case code(EngineExitCode)
    case unknownCode(Int32)
    case signal(Int32)

    public init(_ end: ProcessEnd) {
        switch end {
        case .exited(let status): self = EngineExitCode(rawValue: status).map(EngineExit.code) ?? .unknownCode(status)
        case .signaled(let number): self = .signal(number)
        }
    }

    /// The CA files are missing or broken: onboarding has to run again.
    public var needsOnboarding: Bool {
        switch self {
        case .code(.caMissing), .code(.caUnreadable), .code(.caInvalid): true
        default: false
        }
    }

    public var name: String {
        switch self {
        case .code(let code): "\(code)"
        case .unknownCode(let status): "exit \(status)"
        case .signal(let number): "signal \(number)"
        }
    }
}

/// The engine's ready line (see the engine's `ReadyLine`).
public struct EngineReady: Codable, Equatable, Sendable {
    public let event: String
    public let pid: Int32
    public let port: Int
    public let pacURL: String
    public let engineID: String
    public let verifyPath: String
    public let requestsURL: String
    public let reloadURL: String
    /// The phone listener's admin path; `PhoneLink` names what sits under it.
    public let phoneURL: String
    /// GET the requests per rule since that engine started (`RuleHits`).
    public let ruleHitsURL: String

    public init(pid: Int32, port: Int, pacURL: String, engineID: String, verifyPath: String, requestsURL: String, reloadURL: String,
                phoneURL: String, ruleHitsURL: String) {
        self.event = "ready"
        self.pid = pid
        self.port = port
        self.pacURL = pacURL
        self.engineID = engineID
        self.verifyPath = verifyPath
        self.requestsURL = requestsURL
        self.reloadURL = reloadURL
        self.phoneURL = phoneURL
        self.ruleHitsURL = ruleHitsURL
    }

    static func parse(_ line: String) -> EngineReady? {
        guard let ready = try? JSONDecoder().decode(EngineReady.self, from: Data(line.utf8)), ready.event == "ready",
              (1...65535).contains(ready.port), OwnedPACURL.matches(ready.pacURL)
        else { return nil }
        return ready
    }
}

public enum EngineStartFailure: Error, Equatable, Sendable {
    case launchFailed(String)
    /// It ended before printing its ready line; `detail` is its stderr.
    case exitedBeforeReady(EngineExit, detail: String)
    case badReadyLine(String)
    case readyTimeout
}

/// Starts `pxs engine` and reads its ready line.
public struct EngineSupervisor: Sendable {
    public static let readyTimeout = Duration.seconds(10)
    public static let stopTimeout = Duration.seconds(3)

    let executable: String
    let launcher: any ProcessLauncher
    let clock: any ControlClock

    public init(executable: String, launcher: any ProcessLauncher, clock: any ControlClock) {
        self.executable = executable
        self.launcher = launcher
        self.clock = clock
    }

    /// `proxyRecord` is the system proxy record, which the engine puts the
    /// settings back from if `parentPID` exits without stopping it.
    public static func arguments(config: String, caDirectory: String, parentPID: Int32, proxyRecord: String) -> [String] {
        ["engine", "--config", config, "--ca-dir", caDirectory, "--parent-pid", String(parentPID), "--proxy-record", proxyRecord]
    }

    public func start(config: String, caDirectory: String, parentPID: Int32,
                      proxyRecord: String) async throws(EngineStartFailure) -> (any RunningProcess, EngineReady) {
        let process: any RunningProcess
        do {
            process = try launcher.launch(executable, Self.arguments(config: config, caDirectory: caDirectory, parentPID: parentPID,
                                                                     proxyRecord: proxyRecord))
        } catch {
            throw .launchFailed(error.detail)
        }
        let clock = self.clock
        let first = await firstOf(
            { FirstLine.line(await process.nextLine()) },
            {
                try? await clock.sleep(for: Self.readyTimeout)
                return FirstLine.timedOut
            }
        )
        guard case .line(let line) = first else {
            process.terminate()
            _ = await process.wait()
            throw .readyTimeout
        }
        guard let line else {
            let end = await process.wait()
            throw .exitedBeforeReady(EngineExit(end), detail: process.errorOutput())
        }
        guard let ready = EngineReady.parse(line) else {
            process.terminate()
            _ = await process.wait()
            throw .badReadyLine(line)
        }
        return (process, ready)
    }

    /// SIGTERM, then waits up to `stopTimeout`. Returns whether it ended.
    @discardableResult
    public func stop(_ process: any RunningProcess) async -> Bool {
        process.terminate()
        let clock = self.clock
        return await firstOf(
            { _ = await process.wait(); return true },
            {
                try? await clock.sleep(for: Self.stopTimeout)
                return process.hasEnded
            }
        )
    }
}

private enum FirstLine: Sendable {
    case line(String?)
    case timedOut
}

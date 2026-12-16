import Foundation
import ProxySwitchCore

/// Off, turning on, on, problem. The one writer of the settings file, the
/// owner of the engine process and of the system proxy fields. Every public
/// call runs to the end before the next starts, so a reach check is never
/// interleaved with another change. Calls that arrive before `start()` wait
/// for it; changes that arrive after `shutdown()` began are refused.
public actor Controller {
    let env: ControllerEnvironment
    let settings: ConfigStore
    let engineRules: ConfigStore
    let systemProxy: SystemProxy
    let supervisor: EngineSupervisor
    let reach: ReachCheck
    let certificates: CertificateInspector

    // The state below that is not private is internal only so the
    // Controller+*.swift extensions can reach it; nothing outside them uses it.
    var config = ConfigFile() {
        didSet { if config != oldValue { revision += 1 } }
    }
    var revision = 0
    var project: ProjectRules?
    var power: PowerState = .off
    private var problem: Problem?
    var running: EngineRun?
    var generation = 0
    var saveBlocked = false
    /// Whether a settings file has been read or written by this run. Before
    /// the first rule is saved there is none, and that is not a file gone missing.
    var settingsFileSeen = false
    var configIssue: ConfigIssue?
    var notices: [Notice] = []
    private var subscribers: [UUID: AsyncStream<ControllerStatus>.Continuation] = [:]
    var watch: (any FileWatch)?
    var networkWatch: (any NetworkWatch)?
    var networkChanges: ChangeCoalescer?
    /// Held from creation until `start()` has run, so a request that came
    /// in first (the socket opens before the settings are read) waits behind it.
    private var busy = true
    private var waiters: [CheckedContinuation<Void, Never>] = []
    var startCalled = false
    var started = false
    var stopping = false
    /// Marks the values this run writes, so its restore tells them from
    /// another run's.
    let runID = "run-" + UUID().uuidString.lowercased()
    /// Every PAC URL this run wrote; its restore puts back only these.
    var writtenURLs: Set<String> = []
    /// Services someone else changed while routing was on: left alone until off.
    var leftToUser: Set<String> = []
    /// The CA is being removed or replaced: turning on is refused meanwhile.
    var certificateChanging = false
    /// The timer of this on period. Only while on or turning on: `setPower`
    /// drops it on any other state, so no timer outlives its period.
    var autoOff: AutoOffTimer?
    var autoOffCount = 0
    /// What turning on from off starts the timer with, unless the request names its own.
    var autoOffDefault: AutoOffSetting = .never
    /// The last change of power was the timer turning routing off.
    var turnedOffByTimer = false
    /// The phone connection of this on period. Only while on: `setPower`
    /// drops it on any other state, as it does the timer.
    var phone: PhoneSession?
    var phoneEnded: PhoneEnd?
    /// Requests per rule taken by the engines of this on period that have
    /// stopped; the running engine counts its own. Only while on: `setPower`
    /// drops them on any other state, as it does the timer.
    var ruleHitsCarried: [String: RuleHit] = [:]

    struct EngineRun {
        let process: any RunningProcess
        let ready: EngineReady
        let generation: Int
        let hosts: [HostPattern]
        var ruleIDs: [String]
        var applied: ApplyReport
        var checkedURL: URL
    }

    struct AutoOffTimer {
        /// Tells this timer from a later one when its task comes due.
        let id: Int
        let length: AutoOffLength
        let deadline: Duration
        let task: Task<Void, Never>
    }

    public init(environment: ControllerEnvironment) {
        env = environment
        settings = ConfigStore(fileSystem: environment.fileSystem, path: environment.paths.settings)
        engineRules = ConfigStore(fileSystem: environment.fileSystem, path: environment.paths.engineRules)
        systemProxy = SystemProxy(networkSetup: NetworkSetup(runner: environment.commands), fileSystem: environment.fileSystem,
                                  recordPath: environment.paths.systemProxyRecord)
        supervisor = EngineSupervisor(executable: environment.engineExecutable, launcher: environment.launcher, clock: environment.clock)
        reach = ReachCheck(http: environment.http, clock: environment.clock, randomLabel: environment.reachLabel)
        certificates = CertificateInspector(fileSystem: environment.fileSystem, trust: environment.trust, paths: environment.paths)
    }

    // MARK: Serial execution

    private func acquire() async {
        guard busy else {
            busy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    func serial<T: Sendable>(_ body: () async -> T) async -> T {
        await acquire()
        let value = await body()
        release()
        publish()
        return value
    }

    /// A change: refused once shutdown has begun, also when it was already
    /// waiting its turn then.
    func change<T: Sendable>(_ body: () async -> Result<T, ControlError>) async -> Result<T, ControlError> {
        guard !stopping else { return .failure(Self.stoppingError) }
        return await serial {
            guard !stopping else { return .failure(Self.stoppingError) }
            return await body()
        }
    }

    static let stoppingError = ControlError(.shuttingDown, "Proxy Switch is quitting and takes no new changes")

    // MARK: Status

    public func status() async -> ControllerStatus {
        await serial { snapshot() }
    }

    /// For readers over the socket (`pxs status`): does not wait for a change
    /// in progress once `start()` has run, but answers the last known state,
    /// with `changeInProgress` saying whether one runs.
    public func currentStatus() async -> ControllerStatus {
        guard started else { return await serial { snapshot() } }
        var now = snapshot()
        now.changeInProgress = busy
        return now
    }

    /// The current status first, then every change.
    public func updates() -> AsyncStream<ControllerStatus> {
        let (stream, continuation) = AsyncStream<ControllerStatus>.makeStream(bufferingPolicy: .bufferingNewest(16))
        let id = UUID()
        subscribers[id] = continuation
        continuation.onTermination = { _ in Task { await self.unsubscribe(id) } }
        continuation.yield(snapshot())
        return stream
    }

    private func unsubscribe(_ id: UUID) {
        subscribers[id] = nil
    }

    private var lastPublished: ControllerStatus?

    func publish() {
        let now = snapshot()
        guard now != lastPublished else { return }
        lastPublished = now
        for continuation in subscribers.values { continuation.yield(now) }
    }

    func snapshot() -> ControllerStatus {
        let engine = running.map { run in
            EngineInfo(pid: run.process.pid, port: run.ready.port, pacURL: run.ready.pacURL, engineID: run.ready.engineID,
                       hosts: run.hosts.map(\.text), ruleIDs: run.ruleIDs, checkedURL: run.checkedURL.absoluteString,
                       appliedServices: run.applied.appliedServices, failedServices: run.applied.failedServices.map(\.service))
        }
        let now = env.clock.now()
        let timer = autoOff.map { AutoOffStatus(length: $0.length, deadline: $0.deadline, remaining: max(.zero, $0.deadline - now)) }
        return ControllerStatus(power: power, problem: problem, engine: engine, rules: config.rules, projectRules: project,
                                configIssue: configIssue, notices: notices, revision: revision, autoOff: timer, turnedOffByTimer: turnedOffByTimer,
                                phone: phoneStatus(), phoneEnded: phoneEnded, language: config.language)
    }

    func setPower(_ state: PowerState, problem: Problem? = nil) {
        power = state
        self.problem = problem
        turnedOffByTimer = false
        if state == .off || state == .problem {
            armAutoOff(.never)
            phone = nil
            ruleHitsCarried = [:]
        }
        publish()
    }
}

func applyJSON(_ report: ApplyReport) -> JSONValue {
    .array(report.results.map { .object(["service": .string($0.service), "outcome": .string("\($0.outcome)")]) })
}

func restoreJSON(_ report: RestoreReport) -> JSONValue {
    .object([
        "nothingRecorded": .bool(report.nothingRecorded),
        "services": .array(report.results.map { .object(["service": .string($0.service), "outcome": .string("\($0.outcome)")]) }),
    ])
}

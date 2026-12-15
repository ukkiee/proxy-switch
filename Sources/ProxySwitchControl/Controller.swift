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

    private(set) var config = ConfigFile() {
        didSet { if config != oldValue { revision += 1 } }
    }
    private var revision = 0
    private var project: ProjectRules?
    private var power: PowerState = .off
    private var problem: Problem?
    private var running: EngineRun?
    private var generation = 0
    private var saveBlocked = false
    /// Whether a settings file has been read or written by this run. Before
    /// the first rule is saved there is none, and that is not a file gone missing.
    private var settingsFileSeen = false
    private var configIssue: ConfigIssue?
    private var notices: [Notice] = []
    private var subscribers: [UUID: AsyncStream<ControllerStatus>.Continuation] = [:]
    private var watch: (any FileWatch)?
    private var networkWatch: (any NetworkWatch)?
    private var networkChanges: ChangeCoalescer?
    /// Held from creation until `start()` has run, so a request that came
    /// in first (the socket opens before the settings are read) waits behind it.
    private var busy = true
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var startCalled = false
    private var started = false
    private var stopping = false
    /// Marks the values this run writes, so its restore tells them from
    /// another run's.
    private let runID = "run-" + UUID().uuidString.lowercased()
    /// Every PAC URL this run wrote; its restore puts back only these.
    private var writtenURLs: Set<String> = []
    /// Services someone else changed while routing was on: left alone until off.
    private var leftToUser: Set<String> = []
    /// The CA is being removed or replaced: turning on is refused meanwhile.
    private var certificateChanging = false

    struct EngineRun {
        let process: any RunningProcess
        let ready: EngineReady
        let generation: Int
        let hosts: [HostPattern]
        var ruleIDs: [String]
        var applied: ApplyReport
        var checkedURL: URL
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

    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    private func serial<T: Sendable>(_ body: () async -> T) async -> T {
        await acquire()
        let value = await body()
        release()
        publish()
        return value
    }

    /// A change: refused once shutdown has begun, also when it was already
    /// waiting its turn then.
    private func change<T: Sendable>(_ body: () async -> Result<T, ControlError>) async -> Result<T, ControlError> {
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

    private func publish() {
        let now = snapshot()
        guard now != lastPublished else { return }
        lastPublished = now
        for continuation in subscribers.values { continuation.yield(now) }
    }

    private func snapshot() -> ControllerStatus {
        let engine = running.map { run in
            EngineInfo(pid: run.process.pid, port: run.ready.port, pacURL: run.ready.pacURL, engineID: run.ready.engineID,
                       hosts: run.hosts.map(\.text), ruleIDs: run.ruleIDs, checkedURL: run.checkedURL.absoluteString,
                       appliedServices: run.applied.appliedServices, failedServices: run.applied.failedServices.map(\.service))
        }
        return ControllerStatus(power: power, problem: problem, engine: engine, rules: config.rules, projectRules: project,
                                configIssue: configIssue, notices: notices, revision: revision)
    }

    private func setPower(_ state: PowerState, problem: Problem? = nil) {
        power = state
        self.problem = problem
        publish()
    }

    // MARK: Startup and shutdown

    /// Reads the settings, puts back what an earlier run left in the system
    /// proxy fields, and starts watching the settings file.
    public func start() async -> ControllerStatus {
        guard !startCalled else { return await serial { snapshot() } }
        startCalled = true
        let value = await startNow()
        started = true
        release()
        publish()
        return value
    }

    private func startNow() async -> ControllerStatus {
        do {
            let startup = settings.loadOrSetAside()
            config = startup.config
            switch startup.outcome {
            case .loaded:
                settingsFileSeen = true
            case .missing:
                break
            case .setAside(let read, let movedTo):
                configIssue = ConfigIssue(kind: .setAside, detail: String(describing: read), movedTo: movedTo, read: read)
            case .couldNotSetAside(let read, let failure):
                configIssue = ConfigIssue(kind: .couldNotSetAside, detail: "\(read); move failed: \(failure)")
                saveBlocked = true
            }
            var owned: [String] = []
            let summary: RestoreSummary
            do throws(SystemProxyError) {
                owned = try await systemProxy.leftover()
                summary = RestoreSummary(.success(try await systemProxy.restore(.leftover, writer: runID)))
            } catch {
                summary = RestoreSummary(.failure(error))
            }
            let restored = summary.restored.filter(owned.contains)
            let remaining = summary.remaining.filter(owned.contains)
            if !restored.isEmpty || !remaining.isEmpty {
                notices.append(Notice(kind: .leftoverRestored, services: restored, remaining: remaining))
            }
            if summary.outcome == .unavailable {
                setPower(.problem, problem: Problem(.restoreIncomplete, "the earlier run's system proxy record could not be checked",
                                                    detail: summary.json, restore: summary))
            } else if !summary.isComplete {
                setPower(.problem, problem: Problem(.restoreIncomplete, "an earlier run's system proxy settings could not all be put back",
                                                    detail: summary.json, restore: summary))
            }
            if let watcher = env.watcher {
                watch = watcher.watch(directory: env.paths.directory, file: env.paths.settings) { [weak self] in
                    guard let self else { return }
                    Task { await self.settingsFileChanged() }
                }
            }
            if let monitor = env.networkMonitor, networkWatch == nil {
                let changes = ChangeCoalescer(settle: ControlConstants.networkSettle, clock: env.clock) { [weak self] in
                    _ = await self?.recheck()
                }
                networkChanges = changes
                networkWatch = monitor.watch { Task { await changes.signal() } }
            }
            return snapshot()
        }
    }

    /// Turns routing off and stops watching. For app quit and host shutdown:
    /// from the call on, changes are refused, those already waiting included.
    /// The caller keeps the owner lock until this returns.
    public func shutdown() async -> RestoreSummary {
        stopping = true
        // A change in progress writes no further PAC URL from here on.
        systemProxy.writes.close()
        return await serial {
            watch?.cancel()
            watch = nil
            networkWatch?.cancel()
            networkWatch = nil
            return await turnOffNow()
        }
    }

    /// `shutdown()`, but waiting at most `wait` for the change in progress.
    /// Past that, the system settings are put back from here, beside the
    /// stuck change, so quitting always ends. The caller must hold the owner
    /// lock, as for `shutdown()`.
    public nonisolated func shutdown(within wait: Duration) async -> RestoreSummary {
        let clock = env.clock
        return await firstOf({ await self.shutdown() }, {
            // Cancelled once shutdown() won: its value is ignored then, and no restore may run.
            guard (try? await clock.sleep(for: wait)) != nil else { return RestoreSummary(.success(.empty)) }
            return await self.restoreWithoutWaiting()
        })
    }

    /// Everything Proxy Switch left switched on, put back without taking a
    /// turn: for quitting past a change that does not end. A service that
    /// change is still writing stays recorded and remaining, for the engine's
    /// owner-gone restore or the next start.
    nonisolated func restoreWithoutWaiting() async -> RestoreSummary {
        systemProxy.writes.close()
        do throws(SystemProxyError) {
            return RestoreSummary(.success(try await systemProxy.restore(.leftover, writer: runID, holdBusy: true)))
        } catch {
            return RestoreSummary(.failure(error))
        }
    }

    // MARK: On and off

    public func turnOn(project source: ProjectRules? = nil) async -> Result<ControllerStatus, ControlError> {
        await change {
            let wanted = source ?? project
            if power == .on {
                guard wanted != project else { return .success(snapshot()) }
                let previous = project
                project = wanted
                if case .failure(let error) = await rulesChanged() {
                    // A failed new engine has turned routing off, project and all.
                    if power == .on { project = previous }
                    return .failure(error)
                }
                return .success(snapshot())
            }
            switch await turnOnNow(project: wanted) {
            case .success: return .success(snapshot())
            case .failure(let error): return .failure(error)
            }
        }
    }

    public func turnOff() async -> Result<RestoreSummary, ControlError> {
        await change { .success(await turnOffNow()) }
    }

    /// `pxs restore` through the owner: routing off and this run's settings
    /// put back, then what earlier runs left, which only the lock holder may
    /// touch.
    public func restore() async -> Result<RestoreSummary, ControlError> {
        await change {
            let own = await turnOffNow()
            let leftover: RestoreSummary
            do throws(SystemProxyError) {
                leftover = RestoreSummary(.success(try await systemProxy.restore(.leftover, writer: runID)))
            } catch {
                leftover = RestoreSummary(.failure(error))
            }
            let summary = own.then(leftover)
            settle(after: summary)
            return .success(summary)
        }
    }

    /// Before the CA files or their trust change: routing off, and only when
    /// every service is back does the change go ahead. Until
    /// `endCertificateChange()`, turning on is refused, so no engine starts
    /// with the old CA.
    public func beginCertificateChange() async -> Result<RestoreSummary, ControlError> {
        await change {
            let summary = await turnOffNow()
            guard summary.isComplete else { return .failure(ControlService.restoreFailure(summary)) }
            certificateChanging = true
            return .success(summary)
        }
    }

    public func endCertificateChange() async {
        await serial { certificateChanging = false }
    }

    private func restoreOwn() async -> RestoreSummary {
        do throws(SystemProxyError) {
            return RestoreSummary(.success(try await systemProxy.restore(.run(urls: writtenURLs), writer: runID)))
        } catch {
            return RestoreSummary(.failure(error))
        }
    }

    /// Off when everything is back, else the problem that says what is not.
    private func settle(after summary: RestoreSummary) {
        if summary.outcome == .unavailable {
            setPower(.problem, problem: Problem(.restoreIncomplete, "the system proxy settings could not be put back", detail: summary.json,
                                                restore: summary))
        } else if !summary.isComplete {
            setPower(.problem, problem: Problem(.restoreIncomplete, "some services could not be put back", detail: summary.json, restore: summary))
        } else {
            setPower(.off)
        }
    }

    /// On with no rule that sends anywhere is on with nothing routed: no
    /// engine runs and the system settings stay as they are until a rule
    /// that sends somewhere arrives (`rulesChanged`).
    private func turnOnNow(project wanted: ProjectRules?) async -> Result<Void, ControlError> {
        if certificateChanging { return .failure(Self.certificateChangingError) }
        let effective = ConfigFile(rules: config.rules + (wanted?.rules ?? []))
        let book: RuleBook
        do { book = try RuleBook(effective) } catch {
            return .failure(ControlError(.ruleConflict, "the project rules clash with the saved rules",
                                         detail: .array(error.problems.map { .string("\($0.id): \($0.reason)") })))
        }
        if let refusal = certificateRefusal() { return .failure(refusal) }
        project = wanted
        let hosts = book.routedHostPatterns
        guard !hosts.isEmpty else {
            setPower(.on)
            return .success(())
        }
        return await startEngine(effective, hosts: hosts)
    }

    private static let certificateChangingError = ControlError(.certificateChanging,
                                                               "the certificate is being removed or replaced; turn on when that is done")

    /// Why no engine may start now, when one may not.
    private func certificateRefusal() -> ControlError? {
        if certificateChanging { return Self.certificateChangingError }
        switch certificates.status() {
        case .ready:
            return nil
        case .incomplete(let gaps):
            return ControlError(.onboardingIncomplete, "certificate onboarding is not finished",
                                detail: .object(["gaps": .array(gaps.map { .string($0.rawValue) })]))
        case .unreadable(let reason):
            return ControlError(.onboardingIncomplete, "the certificate state could not be read", detail: .string(reason))
        }
    }

    /// The first engine of an on period: from off, or from on with nothing routed.
    private func startEngine(_ effective: ConfigFile, hosts: [HostPattern]) async -> Result<Void, ControlError> {
        setPower(.turningOn)
        switch await launch(effective, hosts: hosts, again: false) {
        case .success(let run):
            running = run
            setPower(.on)
            return .success(())
        case .failure(let failure):
            project = nil
            leftToUser = []
            setPower(.problem, problem: failure.problem)
            return .failure(failure.error)
        }
    }

    private struct LaunchFailed: Error {
        let problem: Problem
        let error: ControlError
    }

    /// Engine up, system settings written, reach check passed. On any failure
    /// the system settings are put back and the new engine is stopped.
    /// `again`: routing is already on (a rule change), so a service someone
    /// else changed meanwhile is left alone.
    private func launch(_ effective: ConfigFile, hosts: [HostPattern], again: Bool) async -> Result<EngineRun, LaunchFailed> {
        do throws(ConfigSaveError) {
            try engineRules.save(effective)
        } catch {
            let message = "the engine's rule file could not be written"
            return .failure(LaunchFailed(problem: Problem(.engineStartFailed, message, detail: .string("\(error)")),
                                         error: ControlError(.engineFailed, message, detail: .string("\(error)"))))
        }
        let process: any RunningProcess
        let ready: EngineReady
        do {
            (process, ready) = try await supervisor.start(config: env.paths.engineRules, caDirectory: env.paths.caDirectory, parentPID: env.parentPID,
                                                          proxyRecord: env.paths.systemProxyRecord)
        } catch {
            let detail = JSONValue.string("\(error)")
            if case .exitedBeforeReady(let exit, _) = error, exit.needsOnboarding {
                return .failure(LaunchFailed(problem: Problem(.engineStartFailed, "the engine found no usable CA", detail: detail),
                                             error: ControlError(.onboardingIncomplete, "the engine found no usable CA", detail: detail)))
            }
            return .failure(LaunchFailed(problem: Problem(.engineStartFailed, "the engine did not start", detail: detail),
                                         error: ControlError(.engineFailed, "the engine did not start", detail: detail)))
        }
        generation += 1
        let mine = generation
        Task { [weak self] in
            let end = await process.wait()
            await self?.engineEnded(generation: mine, end: end)
        }

        let applied: ApplyReport
        writtenURLs.insert(ready.pacURL)
        do {
            applied = try await systemProxy.apply(pacURL: ready.pacURL, writer: runID, again: again, skipping: leftToUser)
            leftToUser.formUnion(applied.userChangedServices)
        } catch {
            if case .writeTimedOut(let cause) = error {
                // Services before the hung call hold this run's URL.
                let restored = await restoreOwn()
                await supervisor.stop(process)
                return .failure(Self.timedOut(cause: .string("\(cause)"), restored: restored))
            }
            if case .writesClosed = error {
                let restored = await restoreOwn()
                await supervisor.stop(process)
                let detail = JSONValue.object(["restore": restored.json])
                return .failure(LaunchFailed(problem: Problem(.systemProxyFailed, Self.stoppingError.message, detail: detail, restore: restored),
                                             error: ControlError(.shuttingDown, Self.stoppingError.message, detail: detail)))
            }
            await supervisor.stop(process)
            let detail = JSONValue.string("\(error)")
            return .failure(LaunchFailed(problem: Problem(.systemProxyFailed, "the system proxy settings could not be written", detail: detail),
                                         error: ControlError(.systemProxyFailed, "the system proxy settings could not be written", detail: detail)))
        }
        guard !applied.appliedServices.isEmpty else {
            _ = await restoreOwn()
            await supervisor.stop(process)
            let detail = applyJSON(applied)
            return .failure(LaunchFailed(problem: Problem(.systemProxyFailed, "no network service took the PAC URL", detail: detail),
                                         error: ControlError(.systemProxyFailed, "no network service took the PAC URL", detail: detail)))
        }

        switch await reach.run(hosts: hosts, ready: ready, engine: process) {
        case .success(let url):
            return .success(EngineRun(process: process, ready: ready, generation: mine, hosts: hosts, ruleIDs: Self.runningIDs(effective),
                                      applied: applied, checkedURL: url))
        case .failure(let failure):
            let restored = await restoreOwn()
            await supervisor.stop(process)
            var detail: [String: JSONValue] = ["reach": .string("\(failure)"), "applied": applyJSON(applied)]
            detail["restore"] = restored.json
            if failure == .engineEnded {
                let message = "the engine ended during the reach check"
                return .failure(LaunchFailed(problem: Problem(.engineExited, message, detail: .object(detail)),
                                             error: ControlError(.engineFailed, message, detail: .object(detail))))
            }
            let message = "requests did not reach the engine through the system proxy settings"
            return .failure(LaunchFailed(problem: Problem(.reachCheckFailed, message, detail: .object(detail)),
                                         error: ControlError(.reachCheckFailed, message, detail: .object(detail))))
        }
    }

    /// The words follow the restore that came after the hung call, so a
    /// service left behind is never reported as put back.
    private static func timedOut(cause: JSONValue, restored: RestoreSummary) -> LaunchFailed {
        let message = restored.isComplete
            ? "networksetup did not finish within \(NetworkSetup.deadline); this run's settings were put back"
            : "networksetup did not finish within \(NetworkSetup.deadline); some of this run's settings could not be put back"
        let detail = JSONValue.object(["networksetup": cause, "restore": restored.json])
        return LaunchFailed(problem: Problem(.systemProxyFailed, message, detail: detail, restore: restored),
                            error: ControlError(.systemProxyTimedOut, message, detail: detail))
    }

    private static func runningIDs(_ effective: ConfigFile) -> [String] {
        effective.rules.filter(\.enabled).map(\.id)
    }

    private func turnOffNow() async -> RestoreSummary {
        let run = running
        running = nil
        project = nil
        leftToUser = []
        let summary = await restoreOwn()
        if let run { await supervisor.stop(run.process) }
        settle(after: summary)
        return summary
    }

    private func engineEnded(generation ended: Int, end: ProcessEnd) async {
        await serial {
            guard let run = running, run.generation == ended else { return }
            running = nil
            project = nil
            leftToUser = []
            let restored = await restoreOwn()
            let exit = EngineExit(end)
            var detail: [String: JSONValue] = ["exit": .string(exit.name), "stderr": .string(run.process.errorOutput())]
            detail["restore"] = restored.json
            let message = restored.isComplete ? "the engine stopped (\(exit.name)); system proxy settings were put back"
                : "the engine stopped (\(exit.name)); some system proxy settings could not be put back"
            setPower(.problem, problem: Problem(.engineExited, message, detail: .object(detail), restore: restored))
        }
    }

    // MARK: Network changes

    /// While on: writes the PAC URL to every service again, new ones included,
    /// and runs the reach check again on the same engine. A failure turns
    /// routing off, as a failed `turnOn` does. Runs on network changes; the
    /// app also calls it after waking from sleep.
    public func recheck() async -> ControllerStatus {
        await serial {
            guard !stopping, power == .on, var run = running else { return snapshot() }
            let applied: ApplyReport
            do {
                applied = try await systemProxy.apply(pacURL: run.ready.pacURL, writer: runID, again: true, skipping: leftToUser)
                leftToUser.formUnion(applied.userChangedServices)
            } catch {
                await recheckFailed(run, Problem(.systemProxyFailed, "the system proxy settings could not be written again after a network change",
                                                 detail: .string("\(error)")))
                return snapshot()
            }
            guard !applied.appliedServices.isEmpty else {
                let changed = applied.failedServices.isEmpty && !applied.userChangedServices.isEmpty
                await recheckFailed(run, changed
                    ? Problem(.systemProxyChanged, "every network service's proxy settings were changed by something else", detail: applyJSON(applied))
                    : Problem(.systemProxyFailed, "no network service took the PAC URL after a network change", detail: applyJSON(applied)))
                return snapshot()
            }
            switch await reach.run(hosts: run.hosts, ready: run.ready, engine: run.process) {
            case .success(let url):
                run.applied = applied
                run.checkedURL = url
                running = run
            case .failure(let failure):
                let detail = JSONValue.object(["reach": .string("\(failure)"), "applied": applyJSON(applied)])
                await recheckFailed(run, leftToUser.isEmpty
                    ? Problem(.reachCheckFailed, "requests stopped reaching the engine after a network change", detail: detail)
                    : Problem(.systemProxyChanged, "requests stopped reaching the engine after something else changed a service's proxy settings", detail: detail))
            }
            return snapshot()
        }
    }

    private func recheckFailed(_ run: EngineRun, _ problem: Problem) async {
        running = nil
        project = nil
        leftToUser = []
        let restored = await restoreOwn()
        await supervisor.stop(run.process)
        setPower(.problem, problem: Problem(problem.kind, problem.message, detail: problem.detail, restore: restored))
    }

    // MARK: Rule changes

    /// Saves the new rules, then brings routing in line while on: the same
    /// routed hosts reload in place; other hosts need a new PAC URL, so a new
    /// engine, new system settings and a new reach check; no hosts stops the
    /// engine and stays on with nothing routed.
    private func commit(_ fresh: ConfigFile, save: Bool) async -> Result<Void, ControlError> {
        if save {
            guard !saveBlocked else {
                return .failure(ControlError(.settingsUnavailable, "the settings file could not be read or moved aside; changes are not saved",
                                             detail: configIssue.map { .string($0.detail) }))
            }
            if let project {
                if case .failure(let error) = check(ConfigFile(rules: fresh.rules + project.rules)) { return .failure(error) }
            }
            do throws(ConfigSaveError) {
                try settings.save(fresh)
            } catch {
                switch error {
                case .invalidRules(let problems):
                    return .failure(ControlError(.invalidRule, "the rules do not pass the checks",
                                                 detail: .array(problems.map { .string("\($0.id): \($0.reason)") })))
                case .writeFailed(let failure):
                    return .failure(ControlError(.settingsWriteFailed, "the settings file could not be written", detail: .string("\(failure)")))
                }
            }
            settingsFileSeen = true
        }
        config = fresh
        publish()
        return await rulesChanged()
    }

    private func check(_ effective: ConfigFile) -> Result<RuleBook, ControlError> {
        do { return .success(try RuleBook(effective)) } catch {
            return .failure(ControlError(.ruleConflict, "the rules clash with the project rules",
                                         detail: .array(error.problems.map { .string("\($0.id): \($0.reason)") })))
        }
    }

    private func rulesChanged() async -> Result<Void, ControlError> {
        guard power == .on else { return .success(()) }
        let effective = ConfigFile(rules: config.rules + (project?.rules ?? []))
        let book: RuleBook
        switch check(effective) {
        case .success(let checked): book = checked
        case .failure(let error): return .failure(error)
        }
        let hosts = book.routedHostPatterns
        guard let run = running else {
            guard !hosts.isEmpty else { return .success(()) }
            if let refusal = certificateRefusal() {
                project = nil
                setPower(.problem, problem: Problem(.engineStartFailed, refusal.message, detail: refusal.detail))
                return .failure(refusal)
            }
            return await startEngine(effective, hosts: hosts)
        }
        if hosts.isEmpty {
            standBy(after: await stopEngine(run))
            return .success(())
        }
        if Set(hosts) == Set(run.hosts), await reload(run, effective) {
            running?.ruleIDs = Self.runningIDs(effective)
            return .success(())
        }
        // Until the new engine passes its reach check, the rules it would run
        // are not confirmed: the state says so.
        setPower(.turningOn)
        switch await launch(effective, hosts: hosts, again: true) {
        case .success(let fresh):
            running = fresh
            await supervisor.stop(run.process)
            setPower(.on)
            return .success(())
        case .failure(let failure):
            running = nil
            project = nil
            leftToUser = []
            let restored = await restoreOwn()
            await supervisor.stop(run.process)
            // This second restore covers every URL of this run, so its result is the last word.
            let final = failure.error.kind == .systemProxyTimedOut
                ? Self.timedOut(cause: failure.error.detail?["networksetup"] ?? .null, restored: restored) : failure
            setPower(.problem, problem: Problem(final.problem.kind, final.problem.message, detail: final.problem.detail, restore: restored))
            return .failure(final.error)
        }
    }

    /// The engine stopped and this run's system settings put back, as off
    /// does, while routing stays on.
    private func stopEngine(_ run: EngineRun) async -> RestoreSummary {
        running = nil
        leftToUser = []
        let summary = await restoreOwn()
        await supervisor.stop(run.process)
        return summary
    }

    /// On with nothing routed once everything is back; a restore that left
    /// services behind is the problem state, as for off.
    private func standBy(after summary: RestoreSummary) {
        guard summary.isComplete else {
            project = nil
            settle(after: summary)
            return
        }
        setPower(.on)
    }

    private func reload(_ run: EngineRun, _ effective: ConfigFile) async -> Bool {
        do throws(ConfigSaveError) { try engineRules.save(effective) } catch { return false }
        guard let url = URL(string: run.ready.reloadURL) else { return false }
        let reply = await env.http.send(HTTPRequest(method: "POST", url: url, route: .direct, timeout: .seconds(3)))
        guard case .success(let answer) = reply, answer.status == 200 else { return false }
        return true
    }

    public func map(_ request: MapRequest) async -> Result<(Rule, MapOutcome, ControllerStatus), ControlError> {
        await change {
            let edited: (ConfigFile, Rule, MapOutcome)
            do throws(ControlError) { edited = try RuleEdits.map(request, into: config, newID: env.newID) } catch { return .failure(error) }
            if case .failure(let error) = await commit(edited.0, save: true) { return .failure(error) }
            if power != .on {
                if case .failure(let error) = await turnOnNow(project: project) { return .failure(error) }
            }
            return .success((edited.1, edited.2, snapshot()))
        }
    }

    /// The panel's "추가": appends the rule as written, through the same checks
    /// as every save. Unlike `map`, routing stays as it is.
    public func add(_ rule: Rule) async -> Result<Rule, ControlError> {
        await change {
            if case .failure(let error) = await commit(ConfigFile(rules: config.rules + [rule]), save: true) { return .failure(error) }
            return .success(rule)
        }
    }

    /// The panel's edit screen: the rule with this id becomes `rule`, in place.
    public func replace(id: String, with rule: Rule) async -> Result<Rule, ControlError> {
        await change {
            var rules = config.rules
            guard let index = rules.firstIndex(where: { $0.id == id }) else {
                return .failure(ControlError(.notFound, "no rule has this id", detail: .string(id)))
            }
            rules[index] = rule
            if case .failure(let error) = await commit(ConfigFile(rules: rules), save: true) { return .failure(error) }
            return .success(rule)
        }
    }

    public func unmap(_ reference: String) async -> Result<Rule, ControlError> {
        await change {
            var rules = config.rules
            let index: Int
            do throws(ControlError) { index = try RuleEdits.find(reference, in: rules) } catch { return .failure(error) }
            let removed = rules.remove(at: index)
            if case .failure(let error) = await commit(ConfigFile(rules: rules), save: true) { return .failure(error) }
            return .success(removed)
        }
    }

    public func setEnabled(_ reference: String, _ enabled: Bool) async -> Result<Rule, ControlError> {
        await editRule(reference) { rule throws(ControlError) in rule.enabled = enabled }
    }

    public func update(_ reference: String, _ change: RuleUpdate) async -> Result<Rule, ControlError> {
        await editRule(reference) { rule throws(ControlError) in
            if let target = change.target { rule.target = try RuleEdits.target(target) }
            if let name = change.name { rule.name = name }
            if let note = change.note { rule.note = RuleBook.normalizedNote(note) }
            if let strip = change.strip {
                guard case .pattern(let text, _) = rule.match else { throw ControlError(.usage, "--strip is for pattern rules") }
                rule.match = .pattern(text, stripPath: strip)
            }
            if let keepHost = change.keepHost { rule.keepHost = keepHost }
            if let rewriteOrigin = change.rewriteOrigin { rule.rewriteOrigin = rewriteOrigin }
            if let headers = change.headers { rule.headers = headers }
        }
    }

    private func editRule(_ reference: String, _ edit: (inout Rule) throws(ControlError) -> Void) async -> Result<Rule, ControlError> {
        await change {
            var rules = config.rules
            do throws(ControlError) {
                let index = try RuleEdits.find(reference, in: rules)
                try edit(&rules[index])
                if case .failure(let error) = await commit(ConfigFile(rules: rules), save: true) { return .failure(error) }
                return .success(rules[index])
            } catch {
                return .failure(error)
            }
        }
    }

    /// `position` counts from 1, as the list shows it.
    public func move(_ reference: String, to position: Int) async -> Result<[Rule], ControlError> {
        await change {
            var rules = config.rules
            let index: Int
            do throws(ControlError) { index = try RuleEdits.find(reference, in: rules) } catch { return .failure(error) }
            guard (1...rules.count).contains(position) else {
                return .failure(ControlError(.usage, "position must be between 1 and \(rules.count)"))
            }
            let rule = rules.remove(at: index)
            rules.insert(rule, at: position - 1)
            if case .failure(let error) = await commit(ConfigFile(rules: rules), save: true) { return .failure(error) }
            return .success(rules)
        }
    }

    /// `apply` false only plans: what the import would add, skip and hold
    /// back, with nothing saved. `previewedAt`: the `revision` the person's
    /// preview was made from; when the rules changed since, nothing is applied.
    public func importRules(_ data: Data, replace: Bool, apply: Bool = true, previewedAt: Int? = nil) async -> Result<ImportPlan, ControlError> {
        let body = { () async -> Result<ImportPlan, ControlError> in
            if apply, let previewedAt, previewedAt != self.revision {
                return .failure(ControlError(.changedSincePreview, "the rules changed after the preview; preview again",
                                             detail: .object(["previewed": .int(previewedAt), "now": .int(self.revision)])))
            }
            let plan: ImportPlan
            do {
                plan = try ImportPlan.make(importing: data, into: self.config.rules, mode: replace ? .replace : .append, newID: self.env.newID)
            } catch {
                return .failure(ControlError(.invalidRule, "the file is not a rules file that passes the checks", detail: .string("\(error)")))
            }
            guard apply else { return .success(plan) }
            if case .failure(let error) = await self.commit(ConfigFile(rules: plan.result), save: true) { return .failure(error) }
            return .success(plan)
        }
        return apply ? await change(body) : await serial(body)
    }

    public func exportRules(omitHeaderValues: Bool) async -> (Data, carriesHeaderValues: Bool) {
        await serial {
            (RuleExport.export(config.rules, headerValues: omitHeaderValues ? .omit : .include), RuleExport.carriesHeaderValues(config.rules))
        }
    }

    /// The engine's recent requests, oldest first; empty while it is not running.
    /// Like `status()`, does not wait for a change in progress once started.
    public func recentRequests() async -> Result<JSONValue, ControlError> {
        guard started else { return await serial { await requestsNow() } }
        return await requestsNow()
    }

    private func requestsNow() async -> Result<JSONValue, ControlError> {
        do {
            guard let run = running, let url = URL(string: run.ready.requestsURL) else { return .success(.array([])) }
            switch await env.http.send(HTTPRequest(url: url, route: .direct, timeout: .seconds(3))) {
            case .success(let reply) where reply.status == 200:
                guard let body = try? JSONDecoder().decode(JSONValue.self, from: reply.body), let requests = body["requests"] else {
                    return .failure(ControlError(.engineFailed, "the engine's request log did not read"))
                }
                return .success(requests)
            case .success(let reply):
                return .failure(ControlError(.engineFailed, "the engine answered HTTP \(reply.status) for its request log"))
            case .failure(let failure):
                return .failure(ControlError(.engineFailed, "the engine's request log could not be fetched", detail: .string(failure.detail)))
            }
        }
    }

    /// Certificates, the settings file, and whether each rule's target answers.
    public func doctor() async -> JSONValue {
        await serial {
            var report: [String: JSONValue] = [:]
            switch certificates.status() {
            case .ready: report["certificates"] = .object(["ready": .bool(true)])
            case .incomplete(let gaps): report["certificates"] = .object(["ready": .bool(false), "gaps": .array(gaps.map { .string($0.rawValue) })])
            case .unreadable(let reason): report["certificates"] = .object(["ready": .bool(false), "error": .string(reason)])
            }
            report["settings"] = configIssue.map { JSONValue(encoding: $0) } ?? .object(["ok": .bool(true)])
            report["power"] = .string(power.rawValue)
            var targets: [JSONValue] = []
            for rule in config.rules + (project?.rules ?? []) where rule.enabled {
                let address: String
                switch rule.target {
                case .local(let port): address = "http://localhost:\(port)/"
                case .remote(let origin): address = origin
                case .passthrough: continue
                }
                guard let url = URL(string: address) else { continue }
                var entry: [String: JSONValue] = ["rule": .string(rule.name ?? rule.id), "target": .string(address)]
                switch await env.http.send(HTTPRequest(url: url, route: .direct, timeout: .seconds(2))) {
                case .success(let reply): entry["answers"] = .bool(true); entry["status"] = .int(reply.status)
                case .failure(let failure): entry["answers"] = .bool(false); entry["error"] = .string(failure.detail)
                }
                targets.append(.object(entry))
            }
            report["targets"] = .array(targets)
            return .object(report)
        }
    }

    // MARK: The settings file changed on disk

    func settingsFileChanged() async {
        await serial {
            guard !stopping else { return }
            switch settings.load() {
            case .loaded(let fresh):
                settingsFileSeen = true
                saveBlocked = false
                configIssue = nil
                guard fresh != config else { return }
                if let project, case .failure(let error) = check(ConfigFile(rules: fresh.rules + project.rules)) {
                    configIssue = ConfigIssue(kind: .rejectedEdit, detail: error.message)
                    return
                }
                _ = await commit(fresh, save: false)
            case .missing:
                guard settingsFileSeen else { return }
                configIssue = ConfigIssue(kind: .fileMissing, detail: env.paths.settings)
            case .unreadable(let failure):
                configIssue = ConfigIssue(kind: .rejectedEdit, detail: "\(failure)")
            case .invalid(let error):
                configIssue = ConfigIssue(kind: .rejectedEdit, detail: "\(error)", read: .invalid(error))
            }
        }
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

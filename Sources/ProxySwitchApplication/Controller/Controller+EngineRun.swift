import Foundation
import ProxySwitchCore

extension Controller {
    /// The first engine of an on period: from off, or from on with nothing routed.
    func startEngine(_ effective: ConfigFile, hosts: [HostPattern]) async -> Result<Void, ControlError> {
        setPower(.turningOn)
        switch await launch(effective, hosts: hosts, again: false) {
        case .success(let run):
            running = run
            await phoneMoved(to: run)
            setPower(.on)
            return .success(())
        case .failure(let failure):
            project = nil
            leftToUser = []
            setPower(.problem, problem: failure.problem)
            return .failure(failure.error)
        }
    }

    struct LaunchFailed: Error {
        let problem: Problem
        let error: ControlError
    }

    /// Engine up, system settings written, reach check passed. On any failure
    /// the system settings are put back and the new engine is stopped.
    /// `again`: routing is already on (a rule change), so a service someone
    /// else changed meanwhile is left alone.
    func launch(_ effective: ConfigFile, hosts: [HostPattern], again: Bool) async -> Result<EngineRun, LaunchFailed> {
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
    static func timedOut(cause: JSONValue, restored: RestoreSummary) -> LaunchFailed {
        let message = restored.isComplete
            ? "networksetup did not finish within \(NetworkSetup.deadline); this run's settings were put back"
            : "networksetup did not finish within \(NetworkSetup.deadline); some of this run's settings could not be put back"
        let detail = JSONValue.object(["networksetup": cause, "restore": restored.json])
        return LaunchFailed(problem: Problem(.systemProxyFailed, message, detail: detail, restore: restored),
                            error: ControlError(.systemProxyTimedOut, message, detail: detail))
    }

    static func runningIDs(_ effective: ConfigFile) -> [String] {
        effective.rules.filter(\.enabled).map(\.id)
    }

    func turnOffNow() async -> RestoreSummary {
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
}

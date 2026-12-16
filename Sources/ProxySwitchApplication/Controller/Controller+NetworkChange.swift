import Foundation
import ProxySwitchCore

extension Controller {
    // MARK: Network changes

    /// While on: writes the PAC URL to every service again, new ones included,
    /// and runs the reach check again on the same engine. A failure turns
    /// routing off, as a failed `turnOn` does. Runs on network changes; the
    /// app also calls it after waking from sleep, so an auto-off deadline
    /// that passed during sleep turns routing off here first.
    public func recheck() async -> ControllerStatus {
        await serial {
            guard !stopping else { return snapshot() }
            // Ahead of the engine check: on with nothing routed has no engine
            // and still has its timer.
            if autoOffOverdue {
                await turnOffByTimer()
                return snapshot()
            }
            await phoneCheckNetwork()
            guard power == .on, var run = running else { return snapshot() }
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
}

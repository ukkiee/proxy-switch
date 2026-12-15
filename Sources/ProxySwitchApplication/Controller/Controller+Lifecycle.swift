import Foundation
import ProxySwitchCore

extension Controller {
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
}

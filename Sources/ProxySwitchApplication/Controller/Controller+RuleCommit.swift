import Foundation
import ProxySwitchCore

extension Controller {
    // MARK: Rule changes

    /// Saves the new rules, then brings routing in line while on: the same
    /// routed hosts reload in place; other hosts need a new PAC URL, so a new
    /// engine, new system settings and a new reach check; no hosts stops the
    /// engine and stays on with nothing routed.
    func commit(_ fresh: ConfigFile, save: Bool) async -> Result<Void, ControlError> {
        if save {
            guard !saveBlocked else {
                return .failure(ControlError(.settingsUnavailable, "the settings file could not be read or moved aside; changes are not saved",
                                             detail: configIssue.map { .string($0.detail) }))
            }
            if let project {
                // The list's own faults first, as a save without a project
                // names them: what is left is what the two lists do together.
                let own = RuleBook.saveProblems(in: fresh)
                guard own.isEmpty else { return .failure(Self.saveError(own)) }
                if case .failure(let error) = check(ProjectRules.effective(fresh, project)) { return .failure(error) }
                if let error = Self.totalError(fresh.rules + project.rules, withProject: true) { return .failure(error) }
            }
            do throws(ConfigSaveError) {
                try settings.save(fresh)
            } catch {
                switch error {
                case .invalidRules(let problems):
                    return .failure(Self.saveError(problems))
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

    /// Why the saved list itself (`RuleBook.saveProblems`) is refused.
    private static func saveError(_ problems: [RuleProblem]) -> ControlError {
        totalError(problems, withProject: false)
            ?? ControlError(.invalidRule, "the rules do not pass the checks", detail: reasons(problems))
    }

    /// Each problem as the detail of an error: "id: reason".
    static func reasons(_ problems: [RuleProblem]) -> JSONValue { .array(problems.map { .string("\($0.id): \($0.reason)") }) }

    /// The sum of the forced bodies over `RuleBook.forcedBodyTotalLimit`, as
    /// its own message: each body may be within its limit, so the rule-by-rule
    /// reasons would point at no fault. `.invalidRule`, with the detail
    /// naming the reason, `forcedBodiesTooLarge`, apart from a single body's
    /// `forcedBody(tooLarge)`.
    static func totalError(_ rules: [Rule], withProject: Bool) -> ControlError? {
        totalError(RuleBook.totalProblems(rules), withProject: withProject)
    }

    static func totalError(_ problems: [RuleProblem], withProject: Bool) -> ControlError? {
        guard problems.contains(where: { $0.reason == .forcedBodiesTooLarge }) else { return nil }
        let whose = withProject ? "the saved and project rules" : "the rules"
        return ControlError(.invalidRule, "the forced, request and response bodies of \(whose) add up to more than \(RuleBook.forcedBodyTotalLimit) bytes",
                            detail: .array(problems.map { .string("\($0.id): \($0.reason)") }),
                            bodyTotal: withProject ? .withProject : .savedRules)
    }

    func check(_ effective: ConfigFile) -> Result<RuleBook, ControlError> {
        do { return .success(try RuleBook(effective)) } catch {
            return .failure(ControlError(.ruleConflict, "the rules clash with the project rules",
                                         detail: .array(error.problems.map { .string("\($0.id): \($0.reason)") })))
        }
    }

    func rulesChanged() async -> Result<Void, ControlError> {
        guard power == .on else { return .success(()) }
        let effective = ProjectRules.effective(config, project)
        let book: RuleBook
        switch check(effective) {
        case .success(let checked): book = checked
        case .failure(let error): return .failure(error)
        }
        let hosts = book.routedHostPatterns
        let ruleIDs = Set(effective.rules.map(\.id))
        ruleHitsCarried = ruleHitsCarried.filter { ruleIDs.contains($0.key) }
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
            await ruleHitsCapture(run, keeping: ruleIDs)
            // The old engine holds the phone port until it stops, so the
            // phone listener moves only after that.
            await phoneCapture(run)
            await supervisor.stop(run.process)
            await phoneMoved(to: fresh)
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
        await ruleHitsCapture(run, keeping: Set((config.rules + (project?.rules ?? [])).map(\.id)))
        await phoneCapture(run)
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
}

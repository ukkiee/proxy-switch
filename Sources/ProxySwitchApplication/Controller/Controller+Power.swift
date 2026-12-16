import Foundation
import ProxySwitchCore

extension Controller {
    // MARK: On and off

    /// `autoOff`: the timer to run, replacing the current one when already
    /// on; nil starts the default from off and leaves a running timer alone.
    public func turnOn(project source: ProjectRules? = nil, autoOff requested: AutoOffSetting? = nil) async -> Result<ControllerStatus, ControlError> {
        await change {
            let wanted = source ?? project
            if power == .on {
                if wanted != project {
                    let previous = project
                    project = wanted
                    if case .failure(let error) = await rulesChanged() {
                        // A failed new engine has turned routing off, project and all.
                        if power == .on { project = previous }
                        return .failure(error)
                    }
                }
                if let requested { armAutoOff(requested) }
                return .success(snapshot())
            }
            switch await turnOnNow(project: wanted, autoOff: requested) {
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
            guard summary.isComplete else { return .failure(RestoreSummary.restoreFailure(summary)) }
            certificateChanging = true
            return .success(summary)
        }
    }

    public func endCertificateChange() async {
        await serial { certificateChanging = false }
    }

    func restoreOwn() async -> RestoreSummary {
        do throws(SystemProxyError) {
            return RestoreSummary(.success(try await systemProxy.restore(.run(urls: writtenURLs), writer: runID)))
        } catch {
            return RestoreSummary(.failure(error))
        }
    }

    /// Off when everything is back, else the problem that says what is not.
    func settle(after summary: RestoreSummary) {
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
    /// A success starts the timer `requested` names, else the default.
    func turnOnNow(project wanted: ProjectRules?, autoOff requested: AutoOffSetting? = nil) async -> Result<Void, ControlError> {
        if certificateChanging { return .failure(Self.certificateChangingError) }
        let effective = config.replacing(rules: config.rules + (wanted?.rules ?? []))
        let book: RuleBook
        do { book = try RuleBook(effective) } catch {
            return .failure(ControlError(.ruleConflict, "the project rules clash with the saved rules",
                                         detail: .array(error.problems.map { .string("\($0.id): \($0.reason)") })))
        }
        // Only with project rules: the saved rules alone passed this at their save.
        if wanted != nil, let error = Self.totalError(effective.rules, withProject: true) { return .failure(error) }
        if let refusal = certificateRefusal() { return .failure(refusal) }
        project = wanted
        let hosts = book.routedHostPatterns
        guard !hosts.isEmpty else {
            setPower(.on)
            armAutoOff(requested ?? autoOffDefault)
            return .success(())
        }
        let started = await startEngine(effective, hosts: hosts)
        if case .success = started { armAutoOff(requested ?? autoOffDefault) }
        return started
    }

    private static let certificateChangingError = ControlError(.certificateChanging,
                                                               "the certificate is being removed or replaced; turn on when that is done")

    /// Why no engine may start now, when one may not.
    func certificateRefusal() -> ControlError? {
        if certificateChanging { return Self.certificateChangingError }
        switch certificates.status() {
        case .ready, .expiringSoon:
            return nil
        case .incomplete(let gaps):
            return ControlError(.onboardingIncomplete, "certificate onboarding is not finished",
                                detail: .object(["gaps": .array(gaps.map { .string($0.rawValue) })]))
        case .unreadable(let reason):
            return ControlError(.onboardingIncomplete, "the certificate state could not be read", detail: .string(reason))
        }
    }
}

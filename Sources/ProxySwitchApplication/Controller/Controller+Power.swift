import Foundation
import ProxySwitchCore

extension Controller {
    // MARK: On and off

    public func turnOn(project source: ProjectRules? = nil) async -> Result<ControllerStatus, ControlError> {
        await change {
            let wanted = source ?? project
            if power == .on {
                // A project given is checked before it is compared with the one in force:
                // rules equal by value can still differ in bytes (Unicode-equal text), so
                // "the same project" may not skip the total. A refusal leaves routing as it was.
                if source != nil, case .failure(let error) = Self.checkProject(config, wanted) { return .failure(error) }
                if wanted != project {
                    let previous = project
                    project = wanted
                    if case .failure(let error) = await rulesChanged() {
                        // A failed new engine has turned routing off, project and all.
                        if power == .on { project = previous }
                        return .failure(error)
                    }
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
    func turnOnNow(project wanted: ProjectRules?) async -> Result<Void, ControlError> {
        if certificateChanging { return .failure(Self.certificateChangingError) }
        let effective: ConfigFile
        let book: RuleBook
        switch Self.checkProject(config, wanted) {
        case .success(let checked): (effective, book) = checked
        case .failure(let error): return .failure(error)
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

    /// The checks a project goes through before it is put in force, on and
    /// off alike: its rules with the saved ones must build a `RuleBook`
    /// (`ruleConflict`), and their bodies must fit the total (`totalError`).
    static func checkProject(_ config: ConfigFile, _ wanted: ProjectRules?) -> Result<(ConfigFile, RuleBook), ControlError> {
        let effective = ProjectRules.effective(config, wanted)
        let book: RuleBook
        do { book = try RuleBook(effective) } catch {
            return .failure(ControlError(.ruleConflict, "the project rules clash with the saved rules",
                                         detail: .array(error.problems.map { .string("\($0.id): \($0.reason)") })))
        }
        // Only with project rules: the saved rules alone passed this at their save.
        if wanted != nil, let error = totalError(effective.rules, withProject: true) { return .failure(error) }
        return .success((effective, book))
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

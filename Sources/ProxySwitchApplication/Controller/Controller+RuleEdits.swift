import Foundation
import ProxySwitchCore

extension Controller {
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

    /// The panel's "추가": puts the rule in as written, where `map` would
    /// (`RuleBook.position`), through the same checks as every save. Unlike `map`, routing stays as it is. `duplicate`: the
    /// rule is the panel's copy of another, held to `copy`'s match judgment
    /// (`RuleEdits.checkClash`) against the rules as they are at the save, as
    /// another save may have come in since the form judged it.
    public func add(_ rule: Rule, duplicate: Bool = false) async -> Result<Rule, ControlError> {
        await change {
            let rules = RuleBook.adding(rule, to: config.rules)
            if duplicate {
                do throws(ControlError) { try RuleEdits.checkClash(rule, in: rules) } catch { return .failure(error) }
            }
            if case .failure(let error) = await commit(config.replacing(rules: rules), save: true) { return .failure(error) }
            return .success(rule)
        }
    }

    /// The panel's edit screen: the rule with this id becomes `edited`, in place.
    /// `opened`: the rule as the screen read it. Its name, switch and source,
    /// which the screen has no field for, stay as they are saved now.
    /// Everything else is one: when any of it changed since, nothing is saved
    /// (`ControlError.staleEdit`), as a rule made of both sides is one nobody
    /// has seen. `told` is the saved rule that refusal told of; while it is
    /// still that, the screen's rule goes over it whole. Any other is told
    /// too, the one `opened` included: the person decided over `told`.
    ///
    /// A change of methods, GraphQL names or group is held to the same match
    /// judgment as `update` (`RuleEdits.holdsToClash`); an edit that keeps all
    /// three is not, as the panel's "추가" is not. They count as changed against
    /// `opened` as well as against the rule saved now, since `pxs` may have set
    /// the saved one's to the form's meanwhile. A rule gone meanwhile is
    /// notFound, never a new one.
    public func replace(id: String, with edited: Rule, opened: Rule? = nil, told: Rule? = nil) async -> Result<Rule, ControlError> {
        await change {
            var rules = config.rules
            guard let index = rules.firstIndex(where: { $0.id == id }) else {
                return .failure(ControlError(.notFound, "no rule has this id", detail: .string(id)))
            }
            let now = rules[index]
            var rule = edited
            var isSwitched = false
            if let opened {
                let known = told ?? opened
                guard now.isSameToEdit(as: known) else {
                    return .failure(ControlError(.ruleConflict, "the rule changed after the edit was opened", staleEdit: StaleEdit(opened: known, now: now)))
                }
                rule = edited.savedOver(now)
                isSwitched = now.enabled != opened.enabled
            }
            let before = [now] + (opened.map { [$0] } ?? [])
            rules[index] = rule
            if RuleEdits.holdsToClash(rule, from: before, isSwitched: isSwitched) {
                do throws(ControlError) { try RuleEdits.checkClash(rule, in: rules) } catch { return .failure(error) }
            }
            if case .failure(let error) = await commit(config.replacing(rules: rules), save: true) { return .failure(error) }
            return .success(rule)
        }
    }

    /// `pxs rules copy`: the copy goes through the same checks as every
    /// save, and routing stays as it is, as for the panel's "추가".
    /// `methods` and `graphQLOperations`: the copy's, nil to keep the original's.
    public func copy(_ reference: String, pattern: String, name: String?, methods: Set<RuleMethod>? = nil,
                     graphQLOperations: Set<String>? = nil) async -> Result<Rule, ControlError> {
        await change {
            let copied: (ConfigFile, Rule)
            do throws(ControlError) {
                copied = try RuleEdits.copy(reference, pattern: pattern, name: name, methods: methods, graphQLOperations: graphQLOperations,
                                            into: config, newID: env.newID)
            } catch {
                return .failure(error)
            }
            if case .failure(let error) = await commit(copied.0, save: true) { return .failure(error) }
            return .success(copied.1)
        }
    }

    public func unmap(_ reference: String) async -> Result<Rule, ControlError> {
        await change {
            var rules = config.rules
            let index: Int
            do throws(ControlError) { index = try RuleEdits.find(reference, in: rules) } catch { return .failure(error) }
            let removed = rules.remove(at: index)
            if case .failure(let error) = await commit(config.replacing(rules: rules), save: true) { return .failure(error) }
            return .success(removed)
        }
    }

    public func setEnabled(_ reference: String, _ enabled: Bool) async -> Result<Rule, ControlError> {
        await editRule(reference) { rule throws(ControlError) in rule.enabled = enabled }
    }

    /// A change of methods or GraphQL names is held to the same match judgment
    /// as `copy`: it may not leave the rule sharing requests with another on its match.
    public func update(_ reference: String, _ change: RuleUpdate) async -> Result<Rule, ControlError> {
        var check: ((Rule, [Rule]) throws(ControlError) -> Void)?
        if change.methods != nil || change.graphQLOperations != nil { check = { rule, rules throws(ControlError) in try RuleEdits.checkClash(rule, in: rules) } }
        return await editRule(reference, check: check) { rule throws(ControlError) in
            let before = rule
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
            if let cors = change.cors { rule.cors = cors }
            if let cacheOff = change.cacheOff { rule.cacheOff = cacheOff }
            if let responseHeaders = change.responseHeaders { rule.responseHeaders = responseHeaders }
            if let keep = change.keepResponseAddresses { rule.keepResponseAddresses = keep }
            if let delay = change.delayMilliseconds { rule.delayMilliseconds = delay }
            if let status = change.forcedStatus {
                rule.forcedStatus = status
                // A body set in the same change stays, so Core refuses it as a body without a status.
                if status == nil, change.forcedBody == nil { rule.forcedBody = nil }
            }
            if let body = change.forcedBody { rule.forcedBody = body }
            if let group = change.group { rule.group = group.map(RuleGroups.normalizedName) }
            if let methods = change.methods { rule.methods = methods }
            if let names = change.graphQLOperations { rule.graphQLOperations = names }
            if let names = change.dropHeaders { rule.dropHeaders = names }
            if let names = change.dropResponseHeaders { rule.dropResponseHeaders = names }
            if let cookies = change.cookies { rule.cookies = cookies }
            if let names = change.dropCookies { rule.dropCookies = names }
            if let lines = change.responseCookies { rule.responseCookies = lines }
            if let names = change.dropResponseCookies { rule.dropResponseCookies = names }
            if let body = change.replaceRequestBody { rule.replaceRequestBody = body.map { RequestBodySetting(text: $0) } }
            if let body = change.replaceResponseBody { rule.replaceResponseBody = body }
            // Core's refusal names only its reason; this says what else to give.
            let problems = RuleBook.problems(in: ConfigFile(rules: [rule]))
            if problems.contains(where: { $0.reason == .responseOptionsOnPassthrough }) {
                let given = (change.cors == true, change.cacheOff == true, change.keepResponseAddresses == true)
                throw ControlError(.invalidRule, RuleEdits.passthroughOptionsRefused(rule, before: before, given: given, clearsStatus: change.forcedStatus == .some(nil)),
                                   detail: Self.reasons(problems))
            }
        }
    }

    /// `pxs group use`: the group's rules on and every other group's off, in
    /// one save, so the engine reloads or restarts once. Routing stays on or
    /// off as it is, as for a rule's own switch.
    public func useGroup(_ name: String) async -> Result<RuleGroups.Group, ControlError> {
        await switchGroup(name) { rules throws(RuleGroups.SwitchError) in try RuleGroups.use(name, in: rules) }
    }

    /// The panel's group menu: the group's rules on; every other rule as it is.
    public func groupOn(_ name: String) async -> Result<RuleGroups.Group, ControlError> {
        await switchGroup(name) { rules throws(RuleGroups.SwitchError) in try RuleGroups.turnOn(name, in: rules) }
    }

    /// `pxs group off` and the panel's group menu: the group's rules off; every
    /// other rule as it is.
    public func groupOff(_ name: String) async -> Result<RuleGroups.Group, ControlError> {
        await switchGroup(name) { rules throws(RuleGroups.SwitchError) in try RuleGroups.off(name, in: rules) }
    }

    private func switchGroup(_ name: String, _ switched: ([Rule]) throws(RuleGroups.SwitchError) -> [Rule]) async -> Result<RuleGroups.Group, ControlError> {
        await change {
            let rules: [Rule]
            do throws(RuleGroups.SwitchError) { rules = try switched(config.rules) } catch {
                return .failure(Self.groupError(error))
            }
            if rules != config.rules, case .failure(let error) = await commit(config.replacing(rules: rules), save: true) { return .failure(error) }
            guard let group = RuleGroups.groups(config.rules).first(where: { $0.name == name }) else {
                return .failure(ControlError(.notFound, "no rule is in this group", detail: .string(name)))
            }
            return .success(group)
        }
    }

    static func groupError(_ error: RuleGroups.SwitchError) -> ControlError {
        switch error {
        case .noSuchGroup(let name):
            ControlError(.notFound, "no rule is in this group", detail: .string(name))
        case .needsRequestValues(let missing):
            ControlError(.invalidRule, "some rules in the group are missing \(RuleScopeText.missingValuesText(missing.flatMap(\.values))) and cannot be on; nothing was switched",
                         detail: .array(missing.map { .string($0.id) }))
        }
    }

    private func editRule(_ reference: String, check: ((Rule, [Rule]) throws(ControlError) -> Void)? = nil,
                          _ edit: (inout Rule) throws(ControlError) -> Void) async -> Result<Rule, ControlError> {
        await change {
            var rules = config.rules
            do throws(ControlError) {
                let index = try RuleEdits.find(reference, in: rules)
                try edit(&rules[index])
                try check?(rules[index], rules)
                if case .failure(let error) = await commit(config.replacing(rules: rules), save: true) { return .failure(error) }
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
            if case .failure(let error) = await commit(config.replacing(rules: rules), save: true) { return .failure(error) }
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
            if case .failure(let error) = await self.commit(self.config.replacing(rules: plan.result), save: true) { return .failure(error) }
            return .success(plan)
        }
        return apply ? await change(body) : await serial(body)
    }

    public func exportRules(omitHeaderValues: Bool) async -> (Data, carriesHeaderValues: Bool) {
        await serial {
            (RuleExport.export(config.rules, headerValues: omitHeaderValues ? .omit : .include), RuleExport.carriesHeaderValues(config.rules))
        }
    }
}

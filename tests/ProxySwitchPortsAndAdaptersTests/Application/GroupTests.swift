import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchApplication

/// The Controller's group switches and `map` into a group. One switch is
/// one save, so a running engine reloads or restarts once, not once a rule.
@Suite struct GroupTests {
    func grouped(_ id: String, _ pattern: String, _ target: RuleTarget, group: String?, enabled: Bool = true) -> Rule {
        Rule(id: id, enabled: enabled, match: .pattern(pattern, stripPath: false), target: target, group: group)
    }

    /// Two sites, each sent to this Mac in "local" and to staging in
    /// "staging", and a rule in no group.
    var sameHosts: [Rule] { [
        grouped("l-app", "app.example.com", .local(port: 3000), group: "local"),
        grouped("l-api", "api.example.com", .local(port: 4000), group: "local"),
        grouped("s-app", "app.example.com", .remote("https://staging.example.com"), group: "staging", enabled: false),
        grouped("s-api", "api.example.com", .remote("https://staging.example.com"), group: "staging", enabled: false),
        grouped("free", "docs.example.com", .local(port: 5000), group: nil),
    ] }

    func saved(_ rig: Rig) throws -> [Rule] {
        try ConfigFile.parse(try rig.fs.read(rig.paths.settings)).rules
    }

    @Test func useSwitchesEveryRuleInOneSaveAndOneReload() async throws {
        let rig = Rig(rules: sameHosts)
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn().get()
        let launches = rig.launcher.count
        let reloads = rig.http.reloads

        let group = try await rig.controller.useGroup("staging").get()
        #expect(group == RuleGroups.Group(name: "staging", ruleCount: 2, enabledCount: 2))
        #expect(try saved(rig).map(\.enabled) == [false, false, true, true, true])
        // The routed hosts did not change: one reload in place, no new engine.
        #expect(rig.http.reloads == reloads + 1)
        #expect(rig.launcher.count == launches)
        #expect(await rig.controller.status().power == .on)
    }

    @Test func useWithOtherHostsRestartsTheEngineOnce() async throws {
        let rules = [
            grouped("a", "app.example.com", .local(port: 3000), group: "one"),
            grouped("b", "beta.example.com", .local(port: 3001), group: "two", enabled: false),
            grouped("c", "cms.example.com", .local(port: 3002), group: "two", enabled: false),
        ]
        let rig = Rig(rules: rules)
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn().get()
        let launches = rig.launcher.count
        _ = try await rig.controller.useGroup("two").get()
        #expect(rig.launcher.count == launches + 1)
        #expect(try #require(rig.launcher.last?.ready).pacURL == rig.pacURLsInSystem.first)
    }

    @Test func offTurnsOnlyThatGroupOffAndLeavesRoutingAsItIs() async throws {
        let rig = Rig(rules: sameHosts)
        _ = await rig.controller.start()
        let group = try await rig.controller.groupOff("local").get()
        #expect(group.state == .off)
        #expect(try saved(rig).map(\.enabled) == [false, false, false, false, true])
        #expect(await rig.controller.status().power == .off)
        #expect(rig.launcher.count == 0)
    }

    @Test func turningAGroupOnLeavesEveryOtherRuleInOneSave() async throws {
        let rig = Rig(rules: sameHosts)
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn().get()
        let reloads = rig.http.reloads
        let group = try await rig.controller.groupOn("staging").get()
        #expect(group.state == .on)
        #expect(try saved(rig).map(\.enabled) == [true, true, true, true, true])
        #expect(rig.http.reloads == reloads + 1)
    }

    @Test func aRuleWithoutItsHeaderValuesStopsTurningItsGroupOn() async throws {
        var rules = sameHosts
        rules[3].headers = [HeaderSetting(name: "Authorization", value: nil)]
        let rig = Rig(rules: rules)
        _ = await rig.controller.start()
        guard case .failure(let error) = await rig.controller.groupOn("staging") else { Issue.record("switched"); return }
        #expect(error.kind == .invalidRule)
        #expect(await rig.controller.status().rules == rules)
    }

    @Test func aGroupNoRuleIsInIsNotFound() async throws {
        let rig = Rig(rules: sameHosts)
        _ = await rig.controller.start()
        guard case .failure(let error) = await rig.controller.useGroup("qa") else { Issue.record("switched"); return }
        #expect(error.kind == .notFound)
        guard case .failure(let offError) = await rig.controller.groupOff("qa") else { Issue.record("switched"); return }
        #expect(offError.kind == .notFound)
    }

    @Test func aRuleWithoutItsHeaderValuesStopsTheWholeSwitch() async throws {
        var rules = sameHosts
        rules[3].headers = [HeaderSetting(name: "Authorization", value: nil)]
        let rig = Rig(rules: rules)
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn().get()
        let reloads = rig.http.reloads
        guard case .failure(let error) = await rig.controller.useGroup("staging") else { Issue.record("switched"); return }
        #expect(error.kind == .invalidRule)
        #expect(error.detail == .array([.string("s-api")]))
        #expect(await rig.controller.status().rules == rules)
        #expect(rig.http.reloads == reloads)
    }

    func groupedMap(_ pattern: String, _ target: String, group: String?) -> MapRequest {
        var request = mapRequest(pattern, target)
        request.group = group
        return request
    }

    @Test func mapIntoAGroupIsRefusedWhileAnotherGroupsRuleIsOnForThePattern() async throws {
        let rig = Rig(rules: [grouped("l-app", "app.example.com", .local(port: 3000), group: "local")])
        _ = await rig.controller.start()
        let result = await rig.controller.map(groupedMap("app.example.com", "https://staging.example.com", group: "staging"))
        guard case .failure(let error) = result else { Issue.record("mapped"); return }
        #expect(error.kind == .ruleConflict)
        #expect(error.message.contains("pxs group off local"))
        #expect(try saved(rig).map(\.id) == ["l-app"])
    }

    @Test func mapIntoAGroupAddsBesideAnotherGroupsRuleThatIsOff() async throws {
        let rig = Rig(rules: [grouped("l-app", "app.example.com", .local(port: 3000), group: "local", enabled: false)])
        _ = await rig.controller.start()
        let (rule, outcome, _) = try await rig.controller.map(groupedMap("app.example.com", "https://staging.example.com", group: " staging ")).get()
        #expect(outcome == .added)
        #expect(rule.group == "staging")
        #expect(try saved(rig).map(\.group) == ["local", "staging"])
        // Switching back is one group command, not a refusal.
        _ = try await rig.controller.useGroup("local").get()
        #expect(try saved(rig).map(\.enabled) == [true, false])
    }

    @Test func theHintSwitchesToTheWantedGroupWhenItHasRules() async throws {
        let rig = Rig(rules: [
            grouped("l-app", "app.example.com", .local(port: 3000), group: "local"),
            grouped("s-api", "api.example.com", .remote("https://staging.example.com"), group: "staging", enabled: false),
        ])
        _ = await rig.controller.start()
        let result = await rig.controller.map(groupedMap("app.example.com", "https://staging.example.com", group: "staging"))
        guard case .failure(let error) = result else { Issue.record("mapped"); return }
        #expect(error.message.contains("pxs group use staging"))
    }

    @Test func mapWithoutAGroupIsRefusedWhileAGroupsRuleIsOnForThePattern() async throws {
        let rig = Rig(rules: [grouped("l-app", "app.example.com", .local(port: 3000), group: "local")])
        _ = await rig.controller.start()
        guard case .failure(let error) = await rig.controller.map(mapRequest("app.example.com", "4000")) else { Issue.record("mapped"); return }
        #expect(error.kind == .ruleConflict)
    }

    @Test func mapIntoTheSameGroupKeepsTheUsualConflict() async throws {
        let rig = Rig(rules: [grouped("l-app", "app.example.com", .local(port: 3000), group: "local")])
        _ = await rig.controller.start()
        guard case .failure(let error) = await rig.controller.map(groupedMap("app.example.com", "3001", group: "local")) else {
            Issue.record("mapped"); return
        }
        #expect(error.kind == .ruleConflict)
        let (_, outcome, _) = try await rig.controller.map(groupedMap("app.example.com", "3000", group: "local")).get()
        #expect(outcome == .alreadyPresent)
    }

    @Test func aBadGroupNameIsARuleProblem() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        guard case .failure(let error) = await rig.controller.map(groupedMap("app.example.com", "3000", group: "   ")) else {
            Issue.record("mapped"); return
        }
        #expect(error.kind == .invalidRule)
    }

    @Test func updateSetsAndClearsTheGroup() async throws {
        let rig = Rig(rules: [grouped("free", "docs.example.com", .local(port: 5000), group: nil)])
        _ = await rig.controller.start()
        var change = RuleUpdate()
        change.group = .some("  qa ")
        #expect(try await rig.controller.update("free", change).get().group == "qa")
        change.group = .some(nil)
        #expect(try await rig.controller.update("free", change).get().group == nil)
        #expect(!String(decoding: try rig.fs.read(rig.paths.settings), as: UTF8.self).contains("group"))
    }
}

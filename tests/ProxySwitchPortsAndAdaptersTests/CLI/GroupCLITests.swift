import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication
@testable import ProxySwitchCLI

extension CLIParserTests {
    @Test func groupCommandsAndFlagsReachTheSocket() throws {
        #expect(try CLIParser.parse(["group", "list"]).command == .request(ControlRequest(command: "groups.list")))
        #expect(try CLIParser.parse(["group", "use", "staging"]).command
            == .request(ControlRequest(command: "groups.use", arguments: ["group": .string("staging")])))
        #expect(try CLIParser.parse(["group", "off", "local"]).command
            == .request(ControlRequest(command: "groups.off", arguments: ["group": .string("local")])))
        #expect(try CLIParser.parse(["map", "app.example.com", "3000", "--group", "local"]).command
            == .request(ControlRequest(command: "map", arguments: [
                "pattern": .string("app.example.com"), "target": .string("3000"), "group": .string("local"),
            ])))
        #expect(try CLIParser.parse(["rules", "set", "app", "--group", "qa"]).command
            == .request(ControlRequest(command: "rules.set", arguments: ["rule": .string("app"), "group": .string("qa")])))
        #expect(try CLIParser.parse(["rules", "set", "app", "--no-group"]).command
            == .request(ControlRequest(command: "rules.set", arguments: ["rule": .string("app"), "clearGroup": .bool(true)])))
        for word in ["--group", "--no-group", "pxs group list | use <group> | off <group>"] { #expect(CLIParser.usage.contains(word)) }
    }

    @Test(arguments: [
        ["group"],
        ["group", "switch", "local"],
        ["group", "use"],
        ["group", "use", "a", "b"],
        ["group", "list", "extra"],
        ["rules", "set", "a", "--group", "x", "--no-group"],
        ["map", "a.example.com", "3000", "--no-group"],
    ])
    func groupUsageErrors(_ arguments: [String]) {
        do {
            _ = try CLIParser.parse(arguments)
            Issue.record("parsed \(arguments)")
        } catch {
            #expect(error.kind == .usage)
        }
    }
}

extension CLIRunTests {
    func groupRig() async -> Rig {
        let rig = Rig(rules: [
            Rule(id: "l-app", name: "app-local", match: .pattern("app.example.com", stripPath: false), target: .local(port: 3000), group: "local"),
            Rule(id: "s-app", enabled: false, match: .pattern("app.example.com", stripPath: false), target: .remote("https://staging.example.com"),
                 group: "staging"),
            Rule(id: "free", match: .pattern("docs.example.com", stripPath: false), target: .local(port: 5000)),
        ])
        _ = await rig.controller.start()
        return rig
    }

    @Test func groupUseListAndRulesListShowTheGroups() async throws {
        let rig = await groupRig()
        let used = Output()
        #expect(await PXSCLI.run(["group", "use", "staging"], environment: environment(rig, output: used)) == 0)
        #expect(used.out.get.joined() == """
            staging · on · 1 rule
            1. app.example.com → localhost:3000 (off) [app-local] · group local
            2. app.example.com → https://staging.example.com (on) · group staging
            """)

        let listed = Output()
        #expect(await PXSCLI.run(["group", "list"], environment: environment(rig, output: listed)) == 0)
        #expect(listed.out.get.joined() == "local · off · 1 rule\nstaging · on · 1 rule")

        let rules = Output()
        #expect(await PXSCLI.run(["rules", "list"], environment: environment(rig, output: rules)) == 0)
        #expect(rules.out.get.joined().hasSuffix("3. docs.example.com → localhost:5000 (on)"))

        let status = Output()
        #expect(await PXSCLI.run(["status"], environment: environment(rig, output: status)) == 0)
        #expect(status.out.get.joined().contains("groups: local (off), staging (on)"))

        let json = Output()
        #expect(await PXSCLI.run(["status", "--json"], environment: environment(rig, output: json)) == 0)
        #expect(json.out.get.joined().contains(#""group" : "staging""#))
    }

    @Test func anUnknownGroupIsNotFound() async throws {
        let rig = await groupRig()
        #expect(await PXSCLI.run(["group", "use", "qa"], environment: environment(rig, output: Output())) == 45)
        #expect(await PXSCLI.run(["group", "off", "qa"], environment: environment(rig, output: Output())) == 45)
    }

    @Test func mapIntoAGroupWhileAnotherIsOnIsAConflict() async throws {
        let rig = await groupRig()
        let output = Output()
        #expect(await PXSCLI.run(["map", "app.example.com", "4000", "--group", "qa"], environment: environment(rig, output: output)) == 43)
        #expect(output.err.get.joined().contains("pxs group off local"))
        #expect(await rig.controller.status().rules.count == 3)
    }

    @Test func noGroupsSaysHowToMakeOne() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let output = Output()
        #expect(await PXSCLI.run(["group", "list"], environment: environment(rig, output: output)) == 0)
        #expect(output.out.get.joined().hasPrefix("no groups"))
    }

    @Test func rulesSetPutsARuleInAGroupAndTakesItOut() async throws {
        let rig = await groupRig()
        #expect(await PXSCLI.run(["rules", "set", "docs.example.com", "--group", "local"], environment: environment(rig, output: Output())) == 0)
        #expect(try savedRule(rig, "free").group == "local")
        #expect(await PXSCLI.run(["rules", "set", "docs.example.com", "--no-group"], environment: environment(rig, output: Output())) == 0)
        #expect(try savedRule(rig, "free").group == nil)
        let tooLong = String(repeating: "g", count: RuleGroups.nameLimit + 1)
        #expect(await PXSCLI.run(["rules", "set", "docs.example.com", "--group", tooLong], environment: environment(rig, output: Output())) == 40)
    }

    @Test func importShowsTheGroupOfEachRule() {
        let scope = RuleScopeText.json(Rule(id: "a", match: .pattern("app.example.com", stripPath: false), target: .local(port: 3000), group: "local"))
        #expect(RuleScopeText.line(scope).contains("· group local ·"))
    }
}

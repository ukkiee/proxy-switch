import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication
@testable import ProxySwitchCLI

extension CLIParserTests {
    @Test func mapAndSetCarryKeepAddresses() throws {
        #expect(try CLIParser.parse(["map", "app.example.com", "3000", "--keep-addresses"]).command
            == .request(ControlRequest(command: "map", arguments: [
                "pattern": .string("app.example.com"), "target": .string("3000"), "keepResponseAddresses": .bool(true),
            ])))
        #expect(try CLIParser.parse(["rules", "set", "app", "--keep-addresses"]).command
            == .request(ControlRequest(command: "rules.set", arguments: ["rule": .string("app"), "keepResponseAddresses": .bool(true)])))
        #expect(try CLIParser.parse(["rules", "set", "app", "--no-keep-addresses"]).command
            == .request(ControlRequest(command: "rules.set", arguments: ["rule": .string("app"), "keepResponseAddresses": .bool(false)])))
        for flag in ["--keep-addresses", "--no-keep-addresses"] { #expect(CLIParser.usage.contains(flag)) }
    }

    @Test(arguments: [
        ["rules", "set", "a", "--keep-addresses", "--no-keep-addresses"],
        ["map", "a.example.com", "3000", "--no-keep-addresses"],
    ])
    func keepAddressesUsageErrors(_ arguments: [String]) {
        do {
            _ = try CLIParser.parse(arguments)
            Issue.record("parsed \(arguments)")
        } catch {
            #expect(error.kind == .usage)
        }
    }
}

extension CLIRunTests {
    @Test func mapKeepsAddressesAndRulesSetTurnsTheFixesBackOn() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        #expect(await PXSCLI.run(["map", "app.example.com", "3000", "--name", "app", "--keep-addresses"],
                                 environment: environment(rig, output: Output())) == 0)
        #expect(try savedRule(rig).keepResponseAddresses)

        let listed = Output()
        #expect(await PXSCLI.run(["rules", "list"], environment: environment(rig, output: listed)) == 0)
        #expect(listed.out.get.joined() == "1. app.example.com → localhost:3000 (on) [app] · keeps response addresses · no hits yet")

        #expect(await PXSCLI.run(["rules", "set", "app", "--no-keep-addresses"], environment: environment(rig, output: Output())) == 0)
        #expect(!(try savedRule(rig).keepResponseAddresses))
        // Back at the default, the settings file says nothing about it.
        #expect(!String(decoding: try rig.fs.read(rig.paths.settings), as: UTF8.self).contains("keepResponseAddresses"))
    }

    @Test func aPassthroughRuleCannotKeepAddresses() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        #expect(await PXSCLI.run(["map", "app.example.com", "passthrough", "--keep-addresses"], environment: environment(rig, output: Output())) == 40)
        #expect(await rig.controller.status().rules.isEmpty)
    }

    // Fixing addresses only narrows toward the request's own host, so a
    // project file needs no allowance either way.
    @Test func projectRulesThatKeepAddressesNeedNoAllowance() async throws {
        var kept = localRule("p1", "app.example.com", port: 3000)
        kept.keepResponseAddresses = true
        let files = ["kept.json": String(decoding: ConfigFile(rules: [kept]).encoded(), as: UTF8.self)]
        let rig = Rig()
        _ = await rig.controller.start()
        let output = Output()
        #expect(await PXSCLI.run(["on", "--config", "kept.json"], environment: environment(rig, output: output, files: files)) == 0)
        #expect(output.out.get.joined(separator: "\n").contains("keeps response addresses"))
    }
}

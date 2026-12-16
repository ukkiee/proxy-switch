import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication
@testable import ProxySwitchCLI

extension CLIParserTests {
    @Test func mapAndSetCarryDelayAndStatus() throws {
        #expect(try CLIParser.parse(["map", "app.example.com", "3000", "--delay", "1500", "--status", "503"]).command
            == .request(ControlRequest(command: "map", arguments: [
                "pattern": .string("app.example.com"), "target": .string("3000"),
                "delayMilliseconds": .int(1500), "forcedStatus": .int(503),
            ])))
        #expect(try CLIParser.parse(["rules", "set", "app", "--delay", "200", "--no-status"]).command
            == .request(ControlRequest(command: "rules.set", arguments: [
                "rule": .string("app"), "delayMilliseconds": .int(200), "clearForcedStatus": .bool(true),
            ])))
        #expect(try CLIParser.parse(["rules", "set", "app", "--no-delay", "--status", "404"]).command
            == .request(ControlRequest(command: "rules.set", arguments: [
                "rule": .string("app"), "clearDelay": .bool(true), "forcedStatus": .int(404),
            ])))
        for flag in ["--delay", "--no-delay", "--status", "--no-status"] { #expect(CLIParser.usage.contains(flag)) }
    }

    @Test(arguments: [
        ["rules", "set", "a", "--delay", "100", "--no-delay"],
        ["rules", "set", "a", "--status", "503", "--no-status"],
        ["map", "a.example.com", "3000", "--no-delay"],
        ["map", "a.example.com", "3000", "--no-status"],
        ["map", "a.example.com", "3000", "--delay", "1.5s"],
        ["map", "a.example.com", "3000", "--status", "teapot"],
    ])
    func delayAndStatusUsageErrors(_ arguments: [String]) {
        do {
            _ = try CLIParser.parse(arguments)
            Issue.record("parsed \(arguments)")
        } catch {
            #expect(error.kind == .usage)
        }
    }
}

extension CLIRunTests {
    @Test func mapSetsBothAndRulesSetClearsThem() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        #expect(await PXSCLI.run(["map", "app.example.com", "3000", "--name", "app", "--delay", "1500", "--status", "503"],
                                 environment: environment(rig, output: Output())) == 0)
        #expect(try savedRule(rig).delayMilliseconds == 1500)
        #expect(try savedRule(rig).forcedStatus == 503)

        let listed = Output()
        #expect(await PXSCLI.run(["rules", "list"], environment: environment(rig, output: listed)) == 0)
        #expect(listed.out.get.joined() == "1. app.example.com → localhost:3000 (on) [app] · waits 1500ms · answers 503 without the target · no hits yet")

        #expect(await PXSCLI.run(["rules", "set", "app", "--no-delay", "--no-status"], environment: environment(rig, output: Output())) == 0)
        #expect(try savedRule(rig).delayMilliseconds == nil)
        #expect(try savedRule(rig).forcedStatus == nil)
        let saved = String(decoding: try rig.fs.read(rig.paths.settings), as: UTF8.self)
        #expect(!saved.contains("delayMilliseconds") && !saved.contains("forcedStatus"))
    }

    @Test(arguments: [
        ["map", "app.example.com", "passthrough", "--delay", "100"],
        ["map", "app.example.com", "passthrough", "--status", "503"],
        ["map", "app.example.com", "3000", "--delay", "60001"],
        ["map", "app.example.com", "3000", "--status", "302"],
        ["map", "app.example.com", "3000", "--status", "401"],
    ])
    func aRuleCoreRefusesIsAUsageFailure(_ arguments: [String]) async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        #expect(await PXSCLI.run(arguments, environment: environment(rig, output: Output())) == 40)
        #expect(await rig.controller.status().rules.isEmpty)
    }

    @Test func a401WithItsChallengeHeaderIsSaved() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        #expect(await PXSCLI.run(["map", "app.example.com", "3000", "--status", "401", "--response-header", "WWW-Authenticate=Bearer"],
                                 environment: environment(rig, output: Output())) == 0)
        #expect(try savedRule(rig).forcedStatus == 401)
    }

    // A delay or a forced status sends nothing anywhere, so a project file
    // needs no allowance for them; the listing still names both.
    @Test func projectRulesWithDelayAndStatusNeedNoAllowance() async throws {
        var stood = localRule("p1", "app.example.com", port: 3000)
        stood.delayMilliseconds = 250
        stood.forcedStatus = 503
        let files = ["stood.json": String(decoding: ConfigFile(rules: [stood]).encoded(), as: UTF8.self)]
        let rig = Rig()
        _ = await rig.controller.start()
        let output = Output()
        #expect(await PXSCLI.run(["on", "--config", "stood.json"], environment: environment(rig, output: output, files: files)) == 0)
        let text = output.out.get.joined(separator: "\n")
        #expect(text.contains("waits 250ms") && text.contains("answers 503 without the target"))
    }
}

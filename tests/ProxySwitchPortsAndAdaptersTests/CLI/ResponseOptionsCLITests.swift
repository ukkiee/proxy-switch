import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication
@testable import ProxySwitchCLI

extension CLIParserTests {
    @Test func mapAndSetCarryTheResponseOptions() throws {
        let map = try CLIParser.parse(["map", "api.example.com", "8080", "--cors", "--cache-off", "--response-header", "X-A=1", "--response-header", "X-B=2=3"])
        #expect(map.command == .request(ControlRequest(command: "map", arguments: [
            "pattern": .string("api.example.com"), "target": .string("8080"), "cors": .bool(true), "cacheOff": .bool(true),
            "responseHeaders": .array([.string("X-A=1"), .string("X-B=2=3")]),
        ])))
        #expect(try CLIParser.parse(["rules", "set", "api", "--cors", "--no-cache-off", "--response-header", "X-A=1"]).command
            == .request(ControlRequest(command: "rules.set", arguments: [
                "rule": .string("api"), "cors": .bool(true), "cacheOff": .bool(false), "responseHeaders": .array([.string("X-A=1")]),
            ])))
        #expect(try CLIParser.parse(["rules", "set", "api", "--no-cors", "--cache-off", "--no-response-headers"]).command
            == .request(ControlRequest(command: "rules.set", arguments: [
                "rule": .string("api"), "cors": .bool(false), "cacheOff": .bool(true), "clearResponseHeaders": .bool(true),
            ])))
        for flag in ["--cors", "--cache-off", "--response-header", "--no-cors", "--no-cache-off", "--no-response-headers"] {
            #expect(CLIParser.usage.contains(flag))
        }
    }

    @Test(arguments: [
        ["rules", "set", "a", "--cors", "--no-cors"],
        ["rules", "set", "a", "--cache-off", "--no-cache-off"],
        ["rules", "set", "a", "--response-header", "X-A=1", "--no-response-headers"],
        ["map", "a.example.com", "3000", "--no-cors"],
        ["map", "a.example.com", "3000", "--cors", "--cors"],
    ])
    func responseOptionUsageErrors(_ arguments: [String]) {
        do {
            _ = try CLIParser.parse(arguments)
            Issue.record("parsed \(arguments)")
        } catch {
            #expect(error.kind == .usage)
        }
    }
}

extension CLIRunTests {
    func savedRule(_ rig: Rig, _ id: String? = nil) throws -> Rule {
        let rules = try ConfigFile.parse(try rig.fs.read(rig.paths.settings)).rules
        return try #require(id.map { id in rules.first { $0.id == id } } ?? rules.first)
    }

    @Test func mapSetsTheResponseOptionsAndRulesSetClearsThem() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let mapped = Output()
        #expect(await PXSCLI.run(["map", "api.example.com", "8080", "--name", "api", "--cors", "--cache-off", "--response-header", "X-Served-By=dev"],
                                 environment: environment(rig, output: mapped)) == 0)
        var rule = try savedRule(rig)
        #expect(rule.cors)
        #expect(rule.cacheOff)
        #expect(rule.responseHeaders == [ResponseHeader(name: "X-Served-By", value: "dev")])

        let listed = Output()
        #expect(await PXSCLI.run(["rules", "list"], environment: environment(rig, output: listed)) == 0)
        #expect(listed.out.get.joined() == "1. api.example.com → localhost:8080 (on) [api] · cors · cache off · response headers X-Served-By · no hits yet")

        let json = Output()
        #expect(await PXSCLI.run(["status", "--json"], environment: environment(rig, output: json)) == 0)
        let status = try JSONDecoder().decode(JSONValue.self, from: Data(json.out.get.joined().utf8))
        let first = try #require(status["rules"]?.array?.first)
        #expect(first["cors"] == .bool(true))
        #expect(first["cacheOff"] == .bool(true))
        #expect(first["responseHeaders"] == .array([.object(["name": .string("X-Served-By"), "value": .string("dev")])]))

        #expect(await PXSCLI.run(["rules", "set", "api", "--no-cors", "--no-cache-off", "--no-response-headers"],
                                 environment: environment(rig, output: Output())) == 0)
        rule = try savedRule(rig)
        #expect(!rule.cors)
        #expect(!rule.cacheOff)
        #expect(rule.responseHeaders.isEmpty)
    }

    @Test func aPassthroughOrAForbiddenNameIsRefusedAsAUsageError() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        for arguments in [["map", "api.example.com", "passthrough", "--cors"],
                          ["map", "api.example.com", "8080", "--response-header", "Access-Control-Allow-Origin=*"],
                          ["map", "api.example.com", "8080", "--cache-off", "--response-header", "Cache-Control=max-age=60"]] {
            let output = Output()
            #expect(await PXSCLI.run(arguments, environment: environment(rig, output: output)) == 40)
        }
        #expect(await rig.controller.status().rules.isEmpty)
    }

    // Response headers change what the browser is told, so a project file
    // needs --allow-headers for them; CORS and cache off open only to the
    // rule hosts and loopback and need nothing.
    @Test func projectResponseHeadersNeedAllowHeaders() async throws {
        var headed = localRule("p1", "api.example.com", port: 8080)
        headed.responseHeaders = [ResponseHeader(name: "X-Served-By", value: "dev")]
        var opened = localRule("p2", "app.example.com", port: 3000)
        opened.cors = true
        opened.cacheOff = true
        let files = [
            "headed.json": String(decoding: ConfigFile(rules: [headed]).encoded(), as: UTF8.self),
            "opened.json": String(decoding: ConfigFile(rules: [opened]).encoded(), as: UTF8.self),
        ]
        let rig = Rig()
        _ = await rig.controller.start()
        let refused = Output()
        #expect(await PXSCLI.run(["on", "--config", "headed.json"], environment: environment(rig, output: refused, files: files)) == 47)
        let said = refused.err.get.joined(separator: "\n")
        #expect(said.contains("--allow-headers"))
        #expect(said.contains("sets response headers X-Served-By"))
        #expect(await rig.controller.status().power == .off)
        #expect(await PXSCLI.run(["on", "--config", "headed.json", "--allow-headers"], environment: environment(rig, output: Output(), files: files)) == 0)
        _ = await rig.controller.turnOff()

        let other = Rig()
        _ = await other.controller.start()
        let allowed = Output()
        #expect(await PXSCLI.run(["on", "--config", "opened.json"], environment: environment(other, output: allowed, files: files)) == 0)
        #expect(allowed.out.get.joined(separator: "\n").contains("answers CORS for rule hosts and localhost · cache off"))
    }

    @Test func exportKeepsResponseHeaderValuesAndImportNamesTheOptions() async throws {
        var rule = localRule("a", "api.example.com", port: 8080)
        rule.cors = true
        rule.headers = [HeaderSetting(name: "Authorization", value: "Bearer s3cret")]
        rule.responseHeaders = [ResponseHeader(name: "X-Served-By", value: "dev")]
        let rig = Rig(rules: [rule])
        _ = await rig.controller.start()
        let exported = Output()
        #expect(await PXSCLI.run(["export", "--omit-header-values"], environment: environment(rig, output: exported)) == 0)
        let file = exported.out.get.joined()
        #expect(!file.contains("s3cret"))
        #expect(try ConfigFile.parse(Data(file.utf8)).rules.first?.responseHeaders == rule.responseHeaders)

        let fresh = Rig()
        _ = await fresh.controller.start()
        let preview = Output()
        #expect(await PXSCLI.run(["import", "in.json"], environment: environment(fresh, output: preview, files: ["in.json": file])) == 0)
        let printed = preview.out.get.joined(separator: "\n")
        #expect(printed.contains("sets response headers X-Served-By"))
        #expect(printed.contains("answers CORS for rule hosts and localhost"))
    }
}

import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication
@testable import ProxySwitchCLI

extension CLIParserTests {
    @Test func mapAndSetCarryTheResponseBody() throws {
        #expect(try CLIParser.parse(["map", "api.example.com", "3000", "--status", "503", "--response-body", "down"]).command
            == .request(ControlRequest(command: "map", arguments: [
                "pattern": .string("api.example.com"), "target": .string("3000"), "forcedStatus": .int(503), "forcedBody": .string("down"),
            ])))
        #expect(try CLIParser.parse(["map", "api.example.com", "3000", "--status", "503", "--response-body-file", "b.json"]).command
            == .requestWithBodyFile(ControlRequest(command: "map", arguments: [
                "pattern": .string("api.example.com"), "target": .string("3000"), "forcedStatus": .int(503),
            ]), file: "b.json"))
        #expect(try CLIParser.parse(["rules", "set", "api", "--no-response-body"]).command
            == .request(ControlRequest(command: "rules.set", arguments: ["rule": .string("api"), "clearForcedBody": .bool(true)])))
        #expect(try CLIParser.parse(["on", "--config", "p.json", "--allow-body"]).command
            == .on(projectFile: "p.json", allowRemote: false, allowHeaders: false, allowBody: true))
        for flag in ["--response-body", "--response-body-file", "--no-response-body", "--allow-body"] { #expect(CLIParser.usage.contains(flag)) }
    }

    @Test(arguments: [
        ["map", "a.example.com", "3000", "--response-body", "x"],
        ["map", "a.example.com", "3000", "--response-body-file", "b.json"],
        ["map", "a.example.com", "3000", "--status", "503", "--response-body", "x", "--response-body-file", "b.json"],
        ["map", "a.example.com", "3000", "--status", "503", "--no-response-body"],
        ["rules", "set", "a", "--response-body", "x", "--no-response-body"],
        ["rules", "set", "a", "--response-body-file", "b.json", "--no-response-body"],
        ["on", "--allow-body"],
    ])
    func responseBodyUsageErrors(_ arguments: [String]) {
        do {
            _ = try CLIParser.parse(arguments)
            Issue.record("parsed \(arguments)")
        } catch {
            #expect(error.kind == .usage)
        }
    }
}

extension CLIRunTests {
    static let body = #"{"error":"maintenance"}"#

    func bodied(_ id: String = "p1", body: String = CLIRunTests.body) -> Rule {
        var one = localRule(id, "api.example.com", port: 3000)
        one.forcedStatus = 503
        one.forcedBody = body
        return one
    }

    @Test func mapReadsTheBodyFileAndListsShowIt() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let files = ["b.json": Self.body]
        #expect(await PXSCLI.run(["map", "api.example.com", "3000", "--name", "api", "--status", "503", "--response-body-file", "b.json"],
                                 environment: environment(rig, output: Output(), files: files)) == 0)
        #expect(try savedRule(rig).forcedBody == Self.body)
        let listed = Output()
        #expect(await PXSCLI.run(["rules", "list"], environment: environment(rig, output: listed)) == 0)
        #expect(listed.out.get.joined().hasSuffix("answers 503 without the target · with a set body of \(Self.body.utf8.count) bytes · no hits yet"))
        let json = Output()
        #expect(await PXSCLI.run(["rules", "list", "--json"], environment: environment(rig, output: json)) == 0)
        let rules = try #require(try JSONDecoder().decode(JSONValue.self, from: Data(json.out.get.joined().utf8))["rules"]?.array)
        #expect(rules.first?["forcedBody"]?.string == Self.body)
    }

    // The body has no use without a status, so taking the status off takes it too:
    // no value stays behind in the file that nothing reads.
    @Test func noStatusTakesTheBodyOffAndNoResponseBodyKeepsTheStatus() async throws {
        let rig = Rig(rules: [bodied(), bodied("p2")])
        _ = await rig.controller.start()
        #expect(await PXSCLI.run(["rules", "set", "p1", "--no-status"], environment: environment(rig, output: Output())) == 0)
        #expect(try savedRule(rig, "p1").forcedStatus == nil)
        #expect(try savedRule(rig, "p1").forcedBody == nil)
        #expect(await PXSCLI.run(["rules", "set", "p2", "--no-response-body"], environment: environment(rig, output: Output())) == 0)
        #expect(try savedRule(rig, "p2").forcedStatus == 503)
        #expect(try savedRule(rig, "p2").forcedBody == nil)
        #expect(!String(decoding: try rig.fs.read(rig.paths.settings), as: UTF8.self).contains("forcedBody"))
    }

    @Test(arguments: [
        ["rules", "set", "plain", "--response-body", "x"],
        ["rules", "set", "p1", "--no-status", "--response-body", "x"],
        ["rules", "set", "p1", "--status", "204"],
        ["rules", "set", "p1", "--response-body", ""],
        ["rules", "set", "p1", "--target", "passthrough"],
    ])
    func aBodyCoreRefusesLeavesTheRuleAsItWas(_ arguments: [String]) async throws {
        let rig = Rig(rules: [bodied(), localRule("plain", "web.example.com")])
        _ = await rig.controller.start()
        let before = try ConfigFile.parse(try rig.fs.read(rig.paths.settings)).rules
        #expect(await PXSCLI.run(arguments, environment: environment(rig, output: Output())) == 40)
        #expect(try ConfigFile.parse(try rig.fs.read(rig.paths.settings)).rules == before)
    }

    @Test func aBodyFileThatIsTooLargeOrNotUTF8IsRefusedBeforeTheAppIsAsked() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let files: [String: Data] = [
            "big.txt": Data(repeating: UInt8(ascii: "a"), count: RuleBook.forcedBodyLimit + 1),
            "latin1.txt": Data([0x63, 0x61, 0x66, 0xE9]),
            "edge.txt": Data(repeating: UInt8(ascii: "a"), count: RuleBook.forcedBodyLimit),
        ]
        for (file, code) in [("big.txt", 40), ("latin1.txt", 40), ("missing.txt", 40), ("edge.txt", 0)] as [(String, Int32)] {
            let asked = Shared<[String]>([])
            var env = environment(rig, output: Output())
            let send = env.send
            env.send = { request in
                asked.with { $0.append(request.command) }
                return send(request)
            }
            env.readFile = { path in files[path].map { .success($0) } ?? .failure(ControlError(.usage, "no such file")) }
            #expect(await PXSCLI.run(["map", "api.example.com", "3000", "--name", "api", "--status", "503", "--response-body-file", file],
                                     environment: env) == code, "\(file)")
            #expect(asked.get == (code == 0 ? ["map"] : []), "\(file)")
        }
        #expect(try savedRule(rig).forcedBody?.utf8.count == RuleBook.forcedBodyLimit)
    }

    // A body from a repository answers on a real site's origin, so a project
    // file holding one needs --allow-body, whatever else is allowed.
    @Test func projectRulesWithABodyNeedAllowBody() async throws {
        let files = ["bodied.json": String(decoding: ConfigFile(rules: [bodied()]).encoded(), as: UTF8.self)]
        let rig = Rig()
        _ = await rig.controller.start()
        let refused = Output()
        #expect(await PXSCLI.run(["on", "--config", "bodied.json", "--allow-remote", "--allow-headers"],
                                 environment: environment(rig, output: refused, files: files)) == 47)
        let said = refused.err.get.joined(separator: "\n")
        #expect(said.contains("--allow-body") && said.contains("answers with a set body"))
        #expect(await rig.controller.status().projectRules == nil)
        let allowed = Output()
        #expect(await PXSCLI.run(["on", "--config", "bodied.json", "--allow-body"], environment: environment(rig, output: allowed, files: files)) == 0)
        #expect(allowed.out.get.joined(separator: "\n").contains("with a set body of \(Self.body.utf8.count) bytes"))
        #expect(await rig.controller.status().projectRules?.rules.first?.forcedBody == Self.body)
    }

    @Test func exportCarriesTheBodyAndImportBringsItBack() async throws {
        let source = Rig(rules: [bodied()])
        _ = await source.controller.start()
        let exported = Output()
        #expect(await PXSCLI.run(["export"], environment: environment(source, output: exported)) == 0)
        let file = exported.out.get.joined()
        #expect(try ConfigFile.parse(Data(file.utf8)).rules.first?.forcedBody == Self.body)

        let rig = Rig()
        _ = await rig.controller.start()
        let preview = Output()
        #expect(await PXSCLI.run(["import", "in.json"], environment: environment(rig, output: preview, files: ["in.json": file])) == 0)
        #expect(preview.out.get.joined().contains("with a set body of \(Self.body.utf8.count) bytes"))
        #expect(await PXSCLI.run(["import", "in.json", "--yes"], environment: environment(rig, output: Output(), files: ["in.json": file])) == 0)
        #expect(try savedRule(rig).forcedBody == Self.body)
    }
}

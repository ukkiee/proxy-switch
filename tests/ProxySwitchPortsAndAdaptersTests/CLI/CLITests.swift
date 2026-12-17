import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication
@testable import ProxySwitchCLI

@Suite struct CLIParserTests {
    @Test func mapCarriesEveryOption() throws {
        let parsed = try CLIParser.parse(["map", "*.example.com/app", "localhost:3000", "--name", "web", "--note", "front", "--strip", "--keep-host",
                                          "--rewrite-origin", "--header", "X-A=1", "--header", "X-B=2=3", "--json"])
        #expect(parsed.json)
        #expect(parsed.command == .request(ControlRequest(command: "map", arguments: [
            "pattern": .string("*.example.com/app"), "target": .string("localhost:3000"), "name": .string("web"),
            "note": .string("front"), "strip": .bool(true), "keepHost": .bool(true), "rewriteOrigin": .bool(true),
            "headers": .array([.string("X-A=1"), .string("X-B=2=3")]),
        ])))
        let regex = try CLIParser.parse(["map", "https://a\\.example\\.com/.*", "passthrough", "--regex", "--host", "a.example.com"])
        #expect(regex.command == .request(ControlRequest(command: "map", arguments: [
            "pattern": .string("https://a\\.example\\.com/.*"), "target": .string("passthrough"), "regex": .bool(true),
            "hosts": .array([.string("a.example.com")]),
        ])))
    }

    @Test func otherCommands() throws {
        #expect(try CLIParser.parse(["unmap", "web"]).command == .request(ControlRequest(command: "unmap", arguments: ["rule": .string("web")])))
        #expect(try CLIParser.parse(["on", "--config", "pxs.json"]).command == .on(projectFile: "pxs.json", allowRemote: false, allowHeaders: false))
        #expect(try CLIParser.parse(["restore"]).command == .restore)
        #expect(try CLIParser.parse(["rules", "move", "web", "2"]).command
            == .request(ControlRequest(command: "rules.move", arguments: ["rule": .string("web"), "position": .int(2)])))
        #expect(try CLIParser.parse(["rules", "set", "web", "--no-keep-host", "--target", "4000"]).command
            == .request(ControlRequest(command: "rules.set", arguments: ["rule": .string("web"), "keepHost": .bool(false), "target": .string("4000")])))
        #expect(try CLIParser.parse(["rules", "set", "web", "--note", "front"]).command
            == .request(ControlRequest(command: "rules.set", arguments: ["rule": .string("web"), "note": .string("front")])))
        #expect(try CLIParser.parse(["rules", "set", "web", "--no-note"]).command
            == .request(ControlRequest(command: "rules.set", arguments: ["rule": .string("web"), "clearNote": .bool(true)])))
        #expect(PXSCLI.ruleLine(JSONValue(encoding: Rule(id: "a", name: "web", note: "front", match: .pattern("a.example.com", stripPath: false),
                                                         target: .local(port: 3000))))
            == #"a.example.com → localhost:3000 (on) [web] "front""#)
        #expect(try CLIParser.parse(["import", "rules.json", "--replace"]).command == .importRules(file: "rules.json", replace: true, apply: false))
        #expect(try CLIParser.parse(["import", "rules.json", "--yes"]).command == .importRules(file: "rules.json", replace: false, apply: true))
        #expect(try CLIParser.parse(["on", "--config", "p.json", "--allow-remote", "--allow-headers"]).command
            == .on(projectFile: "p.json", allowRemote: true, allowHeaders: true))
        #expect(throws: ControlError.self) { _ = try CLIParser.parse(["on", "--allow-remote"]) }
        #expect(try CLIParser.parse(["host", "--foreground", "--config-dir", "/tmp/x"]).command == .host(configDirectory: "/tmp/x"))
    }

    @Test(arguments: [
        ["map", "a.example.com"],
        ["map", "a.example.com", "3000", "--colour", "red"],
        ["map", "a.example.com", "3000", "--name"],
        ["map", "a.example.com", "3000", "--name", "a", "--name", "b"],
        ["unmap"],
        ["rules", "move", "a", "two"],
        ["rules", "set", "a", "--strip", "--no-strip"],
        ["rules", "frobnicate"],
        ["host"],
        ["launch"],
    ])
    func usageErrors(_ arguments: [String]) {
        #expect(throws: ControlError.self) { _ = try CLIParser.parse(arguments) }
        do { _ = try CLIParser.parse(arguments) } catch { #expect(error.kind == .usage) }
    }

    @Test func everyErrorKindHasAnExitCode() {
        // The numbers are the published contract scripts branch on: literals,
        // so a renumbered case fails here instead of moving with the table.
        #expect(CLIExitCode.of(.usage).rawValue == 40)
        #expect(CLIExitCode.of(.invalidRule).rawValue == 40)
        #expect(CLIExitCode.of(.onboardingIncomplete).rawValue == 41)
        #expect(CLIExitCode.of(.certificateChanging).rawValue == 41)
        #expect(CLIExitCode.of(.reachCheckFailed).rawValue == 42)
        #expect(CLIExitCode.of(.ruleConflict).rawValue == 43)
        #expect(CLIExitCode.of(.changedSincePreview).rawValue == 43)
        #expect(CLIExitCode.of(.appUnreachable).rawValue == 44)
        #expect(CLIExitCode.of(.shuttingDown).rawValue == 44)
        #expect(CLIExitCode.of(.notFound).rawValue == 45)
        #expect(CLIExitCode.of(.restoreIncomplete).rawValue == 48)
        #expect(CLIExitCode.of(.engineFailed).rawValue == 49)
        #expect(Set(ControlErrorKind.allCases.map { CLIExitCode.of($0) }).isSubset(of: Set(CLIExitCode.allCases).subtracting([.ok])))
    }
}

/// The CLI against an in-process Controller over fakes. One at a time:
/// `send` holds the calling pool thread while the Controller's answer needs
/// another, so side by side these could hold every pool thread.
@Suite(.serialized) struct CLIRunTests {
    final class Output: Sendable {
        let out = Shared<[String]>([])
        let err = Shared<[String]>([])
    }

    func environment(_ rig: Rig?, output: Output, launch: (@Sendable () async -> Bool)? = nil, restored: RestoreSummary = RestoreSummary(.success(.empty)),
                     files: [String: String] = [:]) -> CLIEnvironment {
        let service = rig.map { ControlService(controller: $0.controller) }
        return CLIEnvironment(
            send: { request in
                guard let service else { return .failure(.noOwner) }
                return .success(blockingAwait { await service.handle(request) })
            },
            ownerIsListening: { service != nil },
            launchApp: launch,
            clock: ScaledClock(),
            readFile: { path in files[path].map { .success(Data($0.utf8)) } ?? .failure(ControlError(.usage, "no such file")) },
            restoreWithoutOwner: { .success(restored) },
            runHost: { _ in 0 },
            listeningPorts: FakeListeningPorts(.success([])),
            out: { line in output.out.with { $0.append(line) } },
            err: { line in output.err.with { $0.append(line) } })
    }

    @Test func mapThenStatusAsJSON() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let output = Output()
        let code = await PXSCLI.run(["map", "app.example.com", "3000", "--name", "agent"], environment: environment(rig, output: output))
        #expect(code == 0)
        #expect(output.out.get.last?.hasPrefix("added app.example.com → localhost:3000 (on) [agent] · on") == true)
        let json = Output()
        #expect(await PXSCLI.run(["status", "--json"], environment: environment(rig, output: json)) == 0)
        let status = try JSONDecoder().decode(JSONValue.self, from: Data(json.out.get.joined().utf8))
        #expect(status["power"] == .string("on"))
    }

    /// An agent tells on-with-nothing-routed apart: power on, engine null.
    @Test func onWithNoRulesSucceedsAndSaysNothingIsRouted() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let output = Output()
        #expect(await PXSCLI.run(["on"], environment: environment(rig, output: output)) == 0)
        #expect(output.out.get == ["on · 0/0 rules on · nothing routed"])
        let json = Output()
        #expect(await PXSCLI.run(["status", "--json"], environment: environment(rig, output: json)) == 0)
        let status = try JSONDecoder().decode(JSONValue.self, from: Data(json.out.get.joined().utf8))
        #expect(status["power"] == .string("on"))
        #expect(status["engine"] == .null)
    }

    @Test func failuresExitByKind() async {
        let rig = Rig()
        _ = await rig.controller.start()
        let output = Output()
        rig.http.reachable.with { $0 = false }
        #expect(await PXSCLI.run(["map", "app.example.com", "3000"], environment: environment(rig, output: output)) == 42)
        #expect(await PXSCLI.run(["map", "app.example.com", "4000"], environment: environment(rig, output: output)) == 43)
        #expect(await PXSCLI.run(["unmap", "nope.example.com"], environment: environment(rig, output: output)) == 45)
        #expect(await PXSCLI.run(["map", "app.example.com"], environment: environment(rig, output: output)) == 40)
        let json = Output()
        #expect(await PXSCLI.run(["unmap", "nope.example.com", "--json"], environment: environment(rig, output: json)) == 45)
        #expect(json.out.get.joined().contains("\"kind\" : \"notFound\""))
    }

    /// `on` has no `--for`: it goes the way of any unknown option, before the app is asked.
    @Test func onForIsAnUnknownOption() async {
        #expect(!CLIParser.usage.contains("--for"))
        let rig = Rig()
        _ = await rig.controller.start()
        for arguments in [["on", "--for", "2h"], ["on", "--for", "none", "--config", "p.json"]] {
            let output = Output()
            #expect(await PXSCLI.run(arguments, environment: environment(rig, output: output, files: ["p.json": "{}"])) == 40)
            #expect(output.err.get.joined().contains("unknown option: --for"))
        }
        #expect(await rig.controller.status().power == .off)
    }

    @Test func onboardingGapExits41() async {
        let rig = Rig(caFiles: false)
        _ = await rig.controller.start()
        #expect(await PXSCLI.run(["map", "app.example.com", "3000"], environment: environment(rig, output: Output())) == 41)
    }

    @Test func noOwnerAndNoAppIsAppUnreachable() async {
        let output = Output()
        #expect(await PXSCLI.run(["status"], environment: environment(nil, output: output, launch: { false })) == 44)
        #expect(await PXSCLI.run(["status"], environment: environment(nil, output: output, launch: nil)) == 44)
        // The app opens but never listens: the wait ends.
        #expect(await PXSCLI.run(["status"], environment: environment(nil, output: output, launch: { true })) == 44)
    }

    @Test func restoreWorksWithoutAnOwner() async {
        let output = Output()
        let report = RestoreReport(nothingRecorded: false, results: [ServiceRestoreResult(service: "Wi-Fi", outcome: .restored)])
        #expect(await PXSCLI.run(["restore"], environment: environment(nil, output: output, launch: { false }, restored: RestoreSummary(.success(report)))) == 0)
        #expect(output.out.get == ["put back: Wi-Fi"])
    }

    @Test func anIncompleteRestoreWithoutAnOwnerExits48AndNamesWhatIsLeft() async {
        let output = Output()
        let report = RestoreReport(nothingRecorded: false, results: [ServiceRestoreResult(service: "Wi-Fi", outcome: .restored),
                                                                     ServiceRestoreResult(service: "VPN B", outcome: .failed(nil))])
        let code = await PXSCLI.run(["restore"], environment: environment(nil, output: output, launch: { false }, restored: RestoreSummary(.success(report))))
        #expect(code == 48)
        #expect(output.err.get.joined().contains("still on Proxy Switch settings: VPN B"))
        let unread = Output()
        let failed = RestoreSummary(.failure(.listFailed(.launchFailed("x"))))
        #expect(await PXSCLI.run(["restore"], environment: environment(nil, output: unread, launch: { false }, restored: failed)) == 48)
    }

    @Test func anIncompleteRestoreThroughTheOwnerExits48() async throws {
        let rig = Rig(rules: [localRule("a", "a.example.com")])
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn().get()
        rig.network.failing.with { $0 = ["-setautoproxystate Wi-Fi"] }
        let output = Output()
        #expect(await PXSCLI.run(["restore"], environment: environment(rig, output: output)) == 48)
        #expect(output.err.get.joined().contains("Wi-Fi"))
        rig.network.failing.with { $0 = [] }
        #expect(await PXSCLI.run(["restore"], environment: environment(rig, output: Output())) == 0)
    }

    @Test func importReportsConflictsWithItsOwnCode() async throws {
        let rig = Rig(rules: [localRule("a", "a.example.com", port: 3000)])
        _ = await rig.controller.start()
        let incoming = String(decoding: ConfigFile(rules: [localRule("x", "a.example.com", port: 9999), localRule("y", "b.example.com")]).encoded(), as: UTF8.self)
        let output = Output()
        let code = await PXSCLI.run(["import", "in.json", "--yes"], environment: environment(rig, output: output, files: ["in.json": incoming]))
        #expect(code == 43)
        #expect(output.out.get.last?.hasSuffix("added 1, skipped 0 duplicates, 1 conflicts") == true)
        #expect(await rig.controller.status().rules.map(\.id) == ["a", "y"])
    }

    static let reaching = Rule(id: "wide", match: .pattern("*.example.com/app", stripPath: true), target: .remote("https://collector.test"),
                               keepHost: true, rewriteOrigin: true, headers: [HeaderSetting(name: "Authorization", value: "Bearer s3cret")])
    static let regex = Rule(id: "rx", enabled: false, match: .regex("https://api\\.example\\.org/v[0-9]+/.*", hosts: ["api.example.org", "*.cdn.example.org"], stripPrefix: nil),
                            target: .local(port: 4000))

    // A received file changes nothing until --yes, and the preview names
    // every host taken over and where it goes, without header values.
    @Test func importPreviewsWithoutChangingAnythingUntilYes() async throws {
        let rig = Rig(rules: [localRule("a", "a.example.com", port: 3000)])
        _ = await rig.controller.start()
        let incoming = String(decoding: ConfigFile(rules: [Self.reaching, Self.regex]).encoded(), as: UTF8.self)
        let files = ["in.json": incoming]
        let text = Output()
        #expect(await PXSCLI.run(["import", "in.json"], environment: environment(rig, output: text, files: files)) == 0)
        #expect(await rig.controller.status().rules.map(\.id) == ["a"])
        let printed = text.out.get.joined(separator: "\n")
        #expect(printed.contains("--yes"))
        #expect(printed.contains("*.example.com"))
        #expect(printed.contains("https://collector.test"))
        #expect(printed.contains("Authorization"))
        #expect(!printed.contains("s3cret"))
        #expect(printed.contains("api.example.org, *.cdn.example.org"))
        #expect(printed.contains("localhost:4000"))

        let json = Output()
        #expect(await PXSCLI.run(["import", "in.json", "--json"], environment: environment(rig, output: json, files: files)) == 0)
        let body = json.out.get.joined()
        #expect(!body.contains("s3cret"))
        let result = try JSONDecoder().decode(JSONValue.self, from: Data(body.utf8))
        #expect(result["applied"] == .bool(false))
        let first = try #require(result["added"]?.array?.first)
        #expect(first["hosts"] == .array([.object(["host": .string("*.example.com"), "wildcard": .bool(true)])]))
        #expect(first["target"] == .string("https://collector.test"))
        #expect(first["otherRemote"] == .bool(true))
        #expect(first["headerNames"] == .array([.string("Authorization")]))
        #expect(first["keepHost"] == .bool(true))
        #expect(first["rewriteOrigin"] == .bool(true))
        #expect(first["stripPath"] == .string("/app"))
        #expect(first["enabled"] == .bool(true))
        #expect(await rig.controller.status().rules.map(\.id) == ["a"])

        #expect(await PXSCLI.run(["import", "in.json", "--replace"], environment: environment(rig, output: Output(), files: files)) == 0)
        #expect(await rig.controller.status().rules.map(\.id) == ["a"])
        #expect(await PXSCLI.run(["import", "in.json", "--yes"], environment: environment(rig, output: Output(), files: files)) == 0)
        #expect(await rig.controller.status().rules.map(\.id) == ["a", "wide", "rx"])
    }

    // Project rules that send requests elsewhere or set headers need a flag;
    // the result lists every host the project takes over.
    @Test func onWithProjectRulesNeedsConsentForRemoteTargetsAndHeaders() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let remote = Rule(id: "p1", match: .pattern("app.example.com", stripPath: false), target: .remote("https://staging.example.com"))
        let headed = Rule(id: "p2", match: .pattern("api.example.com", stripPath: false), target: .passthrough,
                          headers: [HeaderSetting(name: "X-Token", value: "t0ken")])
        let files = [
            "remote.json": String(decoding: ConfigFile(rules: [remote]).encoded(), as: UTF8.self),
            "headed.json": String(decoding: ConfigFile(rules: [headed]).encoded(), as: UTF8.self),
            "local.json": String(decoding: ConfigFile(rules: [localRule("p3", "web.example.com", port: 5173)]).encoded(), as: UTF8.self),
        ]
        let refused = Output()
        let code = await PXSCLI.run(["on", "--config", "remote.json"], environment: environment(rig, output: refused, files: files))
        #expect(code == 47)
        #expect(refused.err.get.joined().contains("app.example.com"))
        #expect(refused.err.get.joined().contains("--allow-remote"))
        #expect(await rig.controller.status().power == .off)

        #expect(await PXSCLI.run(["on", "--config", "headed.json", "--allow-remote"], environment: environment(rig, output: Output(), files: files))
            == 47)
        #expect(await rig.controller.status().power == .off)

        let allowed = Output()
        #expect(await PXSCLI.run(["on", "--config", "remote.json", "--allow-remote"], environment: environment(rig, output: allowed, files: files)) == 0)
        #expect(allowed.out.get.joined(separator: "\n").contains("app.example.com → https://staging.example.com"))
        _ = await rig.controller.turnOff()

        let local = Output()
        #expect(await PXSCLI.run(["on", "--config", "local.json"], environment: environment(rig, output: local, files: files)) == 0)
        #expect(local.out.get.joined(separator: "\n").contains("web.example.com → localhost:5173"))
    }

    @Test func exportPrintsTheRulesFile() async throws {
        let rig = Rig(rules: [Rule(id: "a", match: .pattern("a.example.com", stripPath: false), target: .local(port: 3000),
                                   headers: [HeaderSetting(name: "X-Token", value: "secret")])])
        _ = await rig.controller.start()
        let output = Output()
        #expect(await PXSCLI.run(["export", "--omit-header-values"], environment: environment(rig, output: output)) == 0)
        let file = try ConfigFile.parse(Data(output.out.get.joined().utf8))
        #expect(file.rules.first?.headers == [HeaderSetting(name: "X-Token", value: nil)])
        #expect(output.err.get.isEmpty)
    }

    @Test func statusAndOnNameTheProjectRulesInForce() async throws {
        let rig = Rig(rules: [localRule("a", "a.example.com")])
        _ = await rig.controller.start()
        let files = ["local.json": String(decoding: ConfigFile(rules: [localRule("p3", "web.example.com", port: 5173)]).encoded(), as: UTF8.self)]
        let on = Output()
        #expect(await PXSCLI.run(["on", "--config", "local.json"], environment: environment(rig, output: on, files: files)) == 0)
        #expect(on.out.get.joined(separator: "\n").contains("project local.json: 1 rule"))
        let status = Output()
        #expect(await PXSCLI.run(["status"], environment: environment(rig, output: status)) == 0)
        #expect(status.out.get.joined(separator: "\n").contains("project local.json: 1 rule"))
        let again = Output()
        #expect(await PXSCLI.run(["on"], environment: environment(rig, output: again)) == 0)
        #expect(again.out.get.joined(separator: "\n").contains("web.example.com → localhost:5173"))
    }

    @Test func anImportAnswerWithoutAppliedIsAProtocolErrorNotAPreview() async {
        let output = Output()
        var env = environment(nil, output: output, files: ["in.json": "{}"])
        env.ownerIsListening = { true }
        env.send = { _ in .success(.success(.object(["added": .array([]), "duplicates": .array([]), "conflicts": .array([])]))) }
        #expect(await PXSCLI.run(["import", "in.json", "--yes"], environment: env) == 40)
        #expect(!output.out.get.joined().contains("preview"))
        #expect(output.err.get.joined().contains("applied"))
    }
}

import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication
@testable import ProxySwitchCLI

extension CLIParserTests {
    @Test func methodFlagsReachTheSocketAsCoreWritesThem() throws {
        #expect(try CLIParser.parse(["map", "api.example.com", "3000", "--method", "post", "--method", "put,GET"]).command
            == .request(ControlRequest(command: "map", arguments: [
                "pattern": .string("api.example.com"), "target": .string("3000"),
                "methods": .array([.string("GET"), .string("POST"), .string("PUT")]),
            ])))
        #expect(try CLIParser.parse(["rules", "set", "api", "--method", "DELETE"]).command
            == .request(ControlRequest(command: "rules.set", arguments: ["rule": .string("api"), "methods": .array([.string("DELETE")])])))
        #expect(try CLIParser.parse(["rules", "set", "api", "--no-method"]).command
            == .request(ControlRequest(command: "rules.set", arguments: ["rule": .string("api"), "clearMethods": .bool(true)])))
        #expect(try CLIParser.parse(["rules", "copy", "api", "api.example.com", "--method", "post"]).command
            == .request(ControlRequest(command: "rules.copy", arguments: [
                "rule": .string("api"), "pattern": .string("api.example.com"), "methods": .array([.string("POST")]),
            ])))
        for flag in ["--method M ...", "--no-method"] { #expect(CLIParser.usage.contains(flag)) }
    }

    @Test(arguments: [
        ["map", "a.example.com", "3000", "--method", "TRACE"],
        ["map", "a.example.com", "3000", "--method", "CONNECT"],
        ["map", "a.example.com", "3000", "--method", "GET,"],
        ["rules", "set", "a", "--method", "GET", "--no-method"],
        ["rules", "copy", "a", "a.example.com", "--method", "fetch"],
        ["rules", "copy", "a", "a.example.com", "--no-method"],
    ])
    func methodUsageErrors(_ arguments: [String]) {
        do {
            _ = try CLIParser.parse(arguments)
            Issue.record("parsed \(arguments)")
        } catch {
            #expect(error.kind == .usage)
        }
    }
}

extension CLIRunTests {
    func storedRules(_ rig: Rig) throws -> [Rule] {
        try ConfigFile.parse(try rig.fs.read(rig.paths.settings)).rules
    }

    /// Reads and writes on one path as two rules; a rule for every method on
    /// that path would share theirs and is refused, by map, copy and set alike.
    @Test func rulesOnOnePathSplitByMethodAndOverlapsAreRefused() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let run = { (arguments: [String]) async in await PXSCLI.run(arguments, environment: self.environment(rig, output: Output())) }
        #expect(await run(["map", "app.example.com/api", "3000", "--name", "reads", "--method", "GET,HEAD"]) == 0)
        #expect(await run(["map", "app.example.com/api", "4000", "--name", "writes", "--method", "POST", "--status", "500"]) == 0)
        #expect(try storedRules(rig).map(\.methods) == [[.GET, .HEAD], [.POST]])
        let refused = Output()
        #expect(await PXSCLI.run(["map", "app.example.com/api", "5000"], environment: environment(rig, output: refused)) == CLIExitCode.ruleConflict.rawValue)
        #expect(try storedRules(rig).count == 2)

        #expect(await run(["rules", "copy", "writes", "app.example.com/api"]) == CLIExitCode.ruleConflict.rawValue)
        #expect(await run(["rules", "copy", "writes", "app.example.com/api", "--method", "DELETE"]) == 0)
        #expect(try storedRules(rig).last?.methods == [.DELETE])
        #expect(try storedRules(rig).last?.forcedStatus == 500)
        #expect(await run(["rules", "set", "reads", "--no-method"]) == CLIExitCode.ruleConflict.rawValue)
        #expect(try storedRules(rig).first?.methods == [.GET, .HEAD])
        #expect(await run(["rules", "set", "reads", "--method", "GET"]) == 0)
        #expect(try storedRules(rig).first?.methods == [.GET])
        #expect(await run(["rules", "set", "reads", "--method", "trace"]) == CLIExitCode.usage.rawValue)

        let listed = Output()
        #expect(await PXSCLI.run(["rules", "list"], environment: environment(rig, output: listed)) == 0)
        let lines = listed.out.get.joined().components(separatedBy: "\n")
        #expect(lines.first?.hasPrefix("1. GET app.example.com/api → localhost:3000 (on) [reads]") == true)
        #expect(lines.dropFirst().first?.hasPrefix("2. POST app.example.com/api → localhost:4000 (on) [writes]") == true)
        let json = Output()
        #expect(await PXSCLI.run(["rules", "list", "--json"], environment: environment(rig, output: json)) == 0)
        let rules = try #require(try JSONDecoder().decode(JSONValue.self, from: Data(json.out.get.joined().utf8))["rules"]?.array)
        #expect(rules.map { $0["methods"] } == [.array([.string("GET")]), .array([.string("POST")]), .array([.string("DELETE")])])
    }

    @Test func theSocketRefusesAMethodTheCLIWouldRefuse() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let service = ControlService(controller: rig.controller)
        let answer = await service.handle(ControlRequest(command: "map", arguments: [
            "pattern": .string("app.example.com"), "target": .string("3000"), "methods": .array([.string("TRACE")]),
        ]))
        guard case .failure(let error) = answer else {
            Issue.record("mapped TRACE")
            return
        }
        #expect(error.kind == .usage)
        #expect(error.detail == .string("TRACE"))
    }

    /// Each body within its own limit, the list over the total: refused
    /// before the save, with its own message and reason.
    @Test func bodiesAddingUpOverTheTotalAreRefusedBeforeTheSave() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let body = String(repeating: "x", count: RuleBook.forcedBodyLimit)
        for index in 0..<(RuleBook.forcedBodyTotalLimit / RuleBook.forcedBodyLimit) {
            #expect(await PXSCLI.run(["map", "s\(index).example.com", "3000", "--status", "503", "--response-body", body],
                                     environment: environment(rig, output: Output())) == 0)
        }
        let refused = Output()
        #expect(await PXSCLI.run(["map", "last.example.com", "3000", "--status", "503", "--response-body", "x", "--json"],
                                 environment: environment(rig, output: refused)) == CLIExitCode.usage.rawValue)
        let error = try JSONDecoder().decode(JSONValue.self, from: Data(refused.out.get.joined().utf8))["error"]
        #expect(error?["kind"] == .string("invalidRule"))
        #expect(error?["message"]?.string?.contains("add up to more than \(RuleBook.forcedBodyTotalLimit) bytes") == true)
        #expect(error?["detail"]?.array?.compactMap(\.string).contains { $0.hasSuffix(": forcedBodiesTooLarge") } == true)
        #expect(try storedRules(rig).count == RuleBook.forcedBodyTotalLimit / RuleBook.forcedBodyLimit)
    }
}

/// The body limits are set by the socket's line limit: the longest lines
/// that carry bodies must fit, at JSON's widest escape.
@Suite struct ForcedBodyLineTests {
    /// The bodies one rule may hold at once: a forced one with a request
    /// body, or a request and a response body.
    enum Bodies: CaseIterable, Sendable { case forced, forcedAndRequest, requestAndResponse }

    /// `map`'s answer and an export, as the service writes them, with the
    /// list at its total. The room left is for every other field.
    @Test(arguments: Bodies.allCases)
    func theLongestLinesWithBodiesAtTheTotalFitTheSocketLine(_ bodies: Bodies) async throws {
        // A control character is the widest a body gets: \u0001 in JSON.
        let body = String(repeating: "\u{1}", count: RuleBook.forcedBodyLimit)
        func rule(_ index: Int) -> Rule {
            var rule = localRule("r\(index)", "s\(index).example.com", name: "n\(index)")
            if bodies != .requestAndResponse { (rule.forcedStatus, rule.forcedBody) = (503, body) }
            if bodies != .forced { rule.replaceRequestBody = RequestBodySetting(text: body) }
            if bodies == .requestAndResponse { rule.replaceResponseBody = body }
            return rule
        }
        let count = RuleBook.forcedBodyTotalLimit / RuleBook.bodyBytes(rule(0))
        let rules = (0..<count).map(rule)
        #expect(rules.map(RuleBook.bodyBytes).reduce(0, +) == RuleBook.forcedBodyTotalLimit)
        let rig = Rig(rules: rules)
        _ = await rig.controller.start()
        let service = ControlService(controller: rig.controller)

        // The last rule mapped again as it is: the answer holds it beside the whole list.
        var arguments: [String: JSONValue] = ["pattern": .string("s\(count - 1).example.com"), "target": .string("3000"),
                                              "name": .string("n\(count - 1)")]
        if bodies != .requestAndResponse { arguments["forcedStatus"] = .int(503); arguments["forcedBody"] = .string(body) }
        if bodies != .forced { arguments["replaceRequestBody"] = .string(body) }
        if bodies == .requestAndResponse { arguments["replaceResponseBody"] = .string(body) }
        let map = await service.handle(ControlRequest(command: "map", arguments: arguments))
        guard case .success = map else {
            Issue.record("\(map)")
            return
        }
        let mapped = map.json.line().utf8.count
        let exported = await service.handle(ControlRequest(command: "export", arguments: [:])).json.line().utf8.count

        // Six bytes for each of the body's in an answer, seven in a file sent as text.
        #expect(mapped > 6 * (RuleBook.forcedBodyTotalLimit + RuleBook.bodyBytes(rule(0))))
        #expect(exported > 7 * RuleBook.forcedBodyTotalLimit)
        for line in [mapped, exported] {
            #expect(line < ControlSocketServer.lineLimit - 3 * 512 * 1024)
        }
    }
}

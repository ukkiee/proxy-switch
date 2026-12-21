import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication
@testable import ProxySwitchCLI
@testable import ProxySwitchEngine

extension CLIParserTests {
    // Literal socket keys: they are the protocol the app reads, so a renamed
    // flag or key fails here instead of moving with the code.
    @Test func mapAndSetCarryTheRewriteOptions() throws {
        let mapped = try CLIParser.parse([
            "map", "api.example.com", "passthrough", "--drop-header", "X-A", "--drop-header", "X-B", "--drop-response-header", "Server",
            "--cookie", "flag=on", "--drop-cookie", "old", "--response-cookie", "beta=1; Path=/", "--drop-response-cookie", "tracker",
            "--replace-request-body", "{}", "--replace-response-body", "ok", "--method", "query",
        ]).command
        #expect(mapped == .request(ControlRequest(command: "map", arguments: [
            "pattern": .string("api.example.com"), "target": .string("passthrough"),
            "dropHeaders": .array([.string("X-A"), .string("X-B")]), "dropResponseHeaders": .array([.string("Server")]),
            "cookies": .array([.string("flag=on")]), "dropCookies": .array([.string("old")]),
            "responseCookies": .array([.string("beta=1; Path=/")]), "dropResponseCookies": .array([.string("tracker")]),
            "replaceRequestBody": .string("{}"), "replaceResponseBody": .string("ok"), "methods": .array([.string("QUERY")]),
        ])))
        let cleared = try CLIParser.parse([
            "rules", "set", "api", "--no-drop-headers", "--no-drop-response-headers", "--no-cookies", "--no-drop-cookies",
            "--no-response-cookies", "--no-drop-response-cookies", "--no-replace-request-body", "--no-replace-response-body",
        ]).command
        #expect(cleared == .request(ControlRequest(command: "rules.set", arguments: [
            "rule": .string("api"), "clearDropHeaders": .bool(true), "clearDropResponseHeaders": .bool(true), "clearCookies": .bool(true),
            "clearDropCookies": .bool(true), "clearResponseCookies": .bool(true), "clearDropResponseCookies": .bool(true),
            "clearReplaceRequestBody": .bool(true), "clearReplaceResponseBody": .bool(true),
        ])))
        #expect(try CLIParser.parse(["rules", "set", "api", "--replace-request-body-file", "in.json", "--replace-response-body-file", "out.html"]).command
            == .requestWithBodyFiles(ControlRequest(command: "rules.set", arguments: ["rule": .string("api")]),
                                     files: [BodyFile(.replaceRequestBody, "in.json"), BodyFile(.replaceResponseBody, "out.html")]))
        #expect(try CLIParser.parse(["on", "--config", "p.json", "--allow-request-body", "--allow-response-cookies"]).command
            == .on(projectFile: "p.json", allowed: [.requestBody, .responseCookies]))
        for flag in ["--drop-header", "--drop-response-header", "--cookie", "--drop-cookie", "--response-cookie", "--drop-response-cookie",
                     "--replace-request-body", "--replace-request-body-file", "--replace-response-body", "--replace-response-body-file",
                     "--no-drop-headers", "--no-drop-response-headers", "--no-cookies", "--no-drop-cookies", "--no-response-cookies",
                     "--no-drop-response-cookies", "--no-replace-request-body", "--no-replace-response-body",
                     "--allow-request-body", "--allow-response-cookies"] {
            #expect(CLIParser.usage.contains(flag), "\(flag)")
        }
    }

    @Test(arguments: [
        ["map", "a.example.com", "3000", "--status", "503", "--replace-response-body", "x"],
        ["map", "a.example.com", "3000", "--status", "503", "--replace-response-body-file", "b.html"],
        ["rules", "set", "a", "--status", "503", "--replace-response-body", "x"],
        ["map", "a.example.com", "3000", "--replace-request-body", "x", "--replace-request-body-file", "b.json"],
        ["map", "a.example.com", "3000", "--no-cookies"],
        ["rules", "set", "a", "--cookie", "a=1", "--no-cookies"],
        ["rules", "set", "a", "--drop-header", "X-A", "--no-drop-headers"],
        ["rules", "set", "a", "--replace-response-body", "x", "--no-replace-response-body"],
        ["on", "--allow-request-body"],
        ["on", "--allow-response-cookies"],
    ])
    func rewriteUsageErrors(_ arguments: [String]) {
        do {
            _ = try CLIParser.parse(arguments)
            Issue.record("parsed \(arguments)")
        } catch {
            #expect(error.kind == .usage)
        }
    }
}

extension CLIRunTests {
    /// Answers through the rig's socket service and records each command the app was asked.
    func recording(_ rig: Rig, output: Output, files: [String: Data]) -> (CLIEnvironment, Shared<[String]>) {
        let asked = Shared<[String]>([])
        var env = environment(rig, output: output)
        let send = env.send
        env.send = { request in
            asked.with { $0.append(request.command) }
            return send(request)
        }
        env.readFile = { path in files[path].map { .success($0) } ?? .failure(ControlError(.usage, "no such file")) }
        return (env, asked)
    }

    @Test func rewriteOptionsReachTheSavedRuleAndRulesSetTakesThemOff() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let files = ["in.json": #"{"q":1}"#]
        #expect(await PXSCLI.run([
            "map", "api.example.com", "passthrough", "--name", "api", "--method", "QUERY", "--drop-header", "X-Debug",
            "--drop-response-header", "Server", "--cookie", "flag=secret-value", "--drop-cookie", "old", "--response-cookie", "beta=1; Path=/",
            "--drop-response-cookie", "tracker", "--replace-request-body-file", "in.json", "--replace-response-body", "ok",
        ], environment: environment(rig, output: Output(), files: files)) == 0)
        let rule = try savedRule(rig)
        #expect(rule.methods == [.QUERY])
        #expect(rule.dropHeaders == ["X-Debug"])
        #expect(rule.dropResponseHeaders == ["Server"])
        #expect(rule.cookies == [CookieSetting(name: "flag", value: "secret-value")])
        #expect(rule.dropCookies == ["old"])
        #expect(rule.responseCookies == ["beta=1; Path=/"])
        #expect(rule.dropResponseCookies == ["tracker"])
        #expect(rule.replaceRequestBody == RequestBodySetting(text: #"{"q":1}"#))
        #expect(rule.replaceResponseBody == "ok")

        let listed = Output()
        #expect(await PXSCLI.run(["rules", "list"], environment: environment(rig, output: listed)) == 0)
        let line = listed.out.get.joined()
        for phrase in ["drops headers X-Debug", "sets cookies flag (values hidden)", "drops cookies old", "replaces the request body with 7 bytes",
                       "drops response headers Server", "sets response cookies beta", "drops response cookies tracker",
                       "replaces the response body with 2 bytes"] {
            #expect(line.contains(phrase), "\(phrase)")
        }
        #expect(!line.contains("secret-value"))

        #expect(await PXSCLI.run([
            "rules", "set", "api", "--no-drop-headers", "--no-drop-response-headers", "--no-cookies", "--no-drop-cookies",
            "--no-response-cookies", "--no-drop-response-cookies", "--no-replace-request-body", "--no-replace-response-body",
        ], environment: environment(rig, output: Output())) == 0)
        #expect(!(try savedRule(rig)).rewrites)
    }

    @Test func aResponseBodyBesideAStatusIsRefusedBeforeTheAppIsAskedOrByCoreAfter() async throws {
        var forced = localRule("p1", "api.example.com")
        forced.forcedStatus = 503
        let rig = Rig(rules: [forced])
        _ = await rig.controller.start()
        let (env, asked) = recording(rig, output: Output(), files: [:])
        #expect(await PXSCLI.run(["map", "web.example.com", "3000", "--status", "503", "--replace-response-body", "x"], environment: env) == 40)
        #expect(asked.get.isEmpty)
        // The status is already on the rule: only the app can see both.
        #expect(await PXSCLI.run(["rules", "set", "p1", "--replace-response-body", "x"], environment: env) == 40)
        #expect(asked.get == ["rules.set"])
        #expect(try savedRule(rig, "p1").replaceResponseBody == nil)
    }

    @Test(arguments: ["--replace-request-body-file", "--replace-response-body-file"])
    func aReplacedBodyFileIsHeldToTheBodyLimitBeforeTheAppIsAsked(_ flag: String) async throws {
        let files: [String: Data] = [
            "big.txt": Data(repeating: UInt8(ascii: "a"), count: RuleBook.forcedBodyLimit + 1),
            "latin1.txt": Data([0x63, 0x61, 0x66, 0xE9]),
            "edge.txt": Data(repeating: UInt8(ascii: "a"), count: RuleBook.forcedBodyLimit),
        ]
        for (file, code) in [("big.txt", 40), ("latin1.txt", 40), ("missing.txt", 40), ("edge.txt", 0)] as [(String, Int32)] {
            let rig = Rig()
            _ = await rig.controller.start()
            let output = Output()
            let (env, asked) = recording(rig, output: output, files: files)
            #expect(await PXSCLI.run(["map", "api.example.com", "passthrough", flag, file], environment: env) == code, "\(file)")
            #expect(asked.get == (code == 0 ? ["map"] : []), "\(file)")
            if file == "big.txt" { #expect(output.err.get.joined().contains(flag)) }
        }
    }

    // Each kind of rewrite in a project file is refused with every other
    // allowance given, and taken with its own alone.
    @Test func projectRulesNeedTheAllowanceForEachRewrite() async throws {
        let cases: [(String, @Sendable (inout Rule) -> Void)] = [
            ("--allow-headers", { $0.dropHeaders = ["X-Debug"] }),
            ("--allow-headers", { $0.dropResponseHeaders = ["Server"] }),
            ("--allow-headers", { $0.cookies = [CookieSetting(name: "flag", value: "on")] }),
            ("--allow-headers", { $0.dropCookies = ["old"] }),
            ("--allow-headers", { $0.dropResponseCookies = ["tracker"] }),
            ("--allow-body", { $0.replaceResponseBody = "ok" }),
            ("--allow-request-body", { $0.replaceRequestBody = RequestBodySetting(text: "{}") }),
            ("--allow-response-cookies", { $0.responseCookies = ["beta=1; Path=/"] }),
        ]
        let flags = ["--allow-remote", "--allow-headers", "--allow-body", "--allow-request-body", "--allow-response-cookies"]
        for (flag, change) in cases {
            var rule = localRule("p1", "api.example.com")
            change(&rule)
            let files = ["p.json": String(decoding: ConfigFile(rules: [rule]).encoded(), as: UTF8.self)]
            let rig = Rig()
            _ = await rig.controller.start()
            let refused = Output()
            #expect(await PXSCLI.run(["on", "--config", "p.json"] + flags.filter { $0 != flag },
                                     environment: environment(rig, output: refused, files: files)) == 47, "\(flag) \(rule)")
            let said = refused.err.get.joined(separator: "\n")
            #expect(said.contains("need \(flag)") && said.contains("api.example.com"), "\(said)")
            #expect(await rig.controller.status().projectRules == nil)
            #expect(await PXSCLI.run(["on", "--config", "p.json", flag], environment: environment(rig, output: Output(), files: files)) == 0,
                    "\(flag) \(rule)")
            #expect(await rig.controller.status().projectRules?.rules == [rule])
        }
    }

    @Test func theSocketTakesTheRewriteArgumentsAndRefusesBadOnes() async throws {
        let rig = Rig(rules: [localRule("p1", "api.example.com")])
        _ = await rig.controller.start()
        let service = ControlService(controller: rig.controller)
        func error(_ request: ControlRequest) async -> ControlError? {
            if case .failure(let error) = await service.handle(request) { return error }
            return nil
        }
        let noEquals = await error(ControlRequest(command: "map", arguments: [
            "pattern": .string("web.example.com"), "target": .string("3000"), "cookies": .array([.string("flag")]),
        ]))
        #expect(noEquals?.kind == .usage)
        #expect(noEquals?.detail == .string("flag"))
        let badValue = await error(ControlRequest(command: "map", arguments: [
            "pattern": .string("web.example.com"), "target": .string("3000"), "cookies": .array([.string("flag=a b")]),
        ]))
        #expect(badValue?.kind == .invalidRule)
        #expect(await error(ControlRequest(command: "rules.set", arguments: [
            "rule": .string("p1"), "dropHeaders": .array([.string("X-A")]), "clearDropHeaders": .bool(true),
        ]))?.kind == .usage)
        #expect(await error(ControlRequest(command: "rules.set", arguments: [
            "rule": .string("p1"), "replaceRequestBody": .string("{}"), "clearReplaceRequestBody": .bool(true),
        ]))?.kind == .usage)
        // A clear argument is for rules.set only.
        #expect(await error(ControlRequest(command: "map", arguments: [
            "pattern": .string("web.example.com"), "target": .string("3000"), "clearCookies": .bool(true),
        ]))?.kind == .usage)

        var cookied = localRule("q1", "other.example.com")
        cookied.responseCookies = ["beta=1"]
        let project: [String: JSONValue] = [
            "projectPath": .string("p.json"), "projectContents": .string(String(decoding: ConfigFile(rules: [cookied]).encoded(), as: UTF8.self)),
        ]
        let refused = await error(ControlRequest(command: "on", arguments: project.merging(["allowHeaders": .bool(true)]) { $1 }))
        #expect(refused?.kind == .projectNeedsApproval)
        #expect(refused?.detail?["responseCookies"]?.array?.count == 1)
        #expect(refused?.detail?["headers"]?.array?.isEmpty == true)
        #expect(await error(ControlRequest(command: "on", arguments: project.merging(["allowResponseCookies": .bool(true)]) { $1 })) == nil)
    }

    @Test func aResponseCookieWarnsInOneStderrLineWithOrWithoutJSON() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        for json in [false, true] {
            let output = Output()
            #expect(await PXSCLI.run(["map", "api.example.com", "3000", "--name", "api", "--response-cookie", "beta=\(json)"] + (json ? ["--json"] : []),
                                     environment: environment(rig, output: output)) == 0)
            let err = output.err.get
            #expect(err.count == 1, "\(err)")
            #expect(err.first.map { $0.contains("stays on the site after the rule is off") && $0.contains("overwrite") && !$0.contains("\n") } == true)
            if json { #expect((try? JSONDecoder().decode(JSONValue.self, from: Data(output.out.get.joined().utf8))) != nil) }
        }
        let quiet = Output()
        #expect(await PXSCLI.run(["map", "web.example.com", "3000", "--drop-response-cookie", "tracker"], environment: environment(rig, output: quiet)) == 0)
        #expect(quiet.err.get.isEmpty)
    }

    @Test func exportWithoutValuesLeavesRequestCookiesAndBodiesOut() async throws {
        var rule = localRule("p1", "api.example.com")
        rule.cookies = [CookieSetting(name: "flag", value: "secret-value")]
        rule.replaceRequestBody = RequestBodySetting(text: "secret-body")
        rule.replaceResponseBody = "shown"
        let rig = Rig(rules: [rule])
        _ = await rig.controller.start()
        let full = Output()
        #expect(await PXSCLI.run(["export"], environment: environment(rig, output: full)) == 0)
        #expect(full.err.get.joined().contains("cookie"))
        let omitted = Output()
        #expect(await PXSCLI.run(["export", "--omit-header-values"], environment: environment(rig, output: omitted)) == 0)
        #expect(omitted.err.get.isEmpty)
        let file = omitted.out.get.joined()
        #expect(!file.contains("secret-value") && !file.contains("secret-body"))
        let exported = try #require(try ConfigFile.parse(Data(file.utf8)).rules.first)
        #expect(exported.cookies == [CookieSetting(name: "flag", value: nil)])
        #expect(exported.replaceRequestBody == RequestBodySetting(text: nil))
        #expect(exported.replaceResponseBody == "shown")

        let other = Rig()
        _ = await other.controller.start()
        let preview = Output()
        #expect(await PXSCLI.run(["import", "in.json"], environment: environment(other, output: preview, files: ["in.json": file])) == 0)
        #expect(preview.out.get.joined().contains("replaces the request body (text left out of the export)"))
    }

    @Test func theTestNamesTheRewritesAndHidesRequestValues() async throws {
        var rule = localRule("p1", "api.example.com")
        rule.target = .passthrough
        rule.dropHeaders = ["X-Debug"]
        rule.cookies = [CookieSetting(name: "flag", value: "secret-value")]
        rule.replaceRequestBody = RequestBodySetting(text: "{}")
        rule.responseCookies = ["beta=1; Path=/"]
        rule.replaceResponseBody = "ok"
        let rig = Rig(rules: [rule])
        _ = await rig.controller.start()

        let json = Output()
        #expect(await PXSCLI.run(["test", "https://api.example.com/x", "--method", "POST", "--json"], environment: environment(rig, output: json)) == 0)
        let text = json.out.get.joined()
        #expect(!text.contains("secret-value"))
        let answer = try #require(try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))["answer"])
        #expect(answer["kind"] == .string("passthrough"))
        #expect(answer["dropHeaderNames"] == .array([.string("X-Debug")]))
        #expect(answer["requestCookieNames"] == .array([.string("flag")]))
        #expect(answer["requestBodyBytes"] == .int(2))
        #expect(answer["responseCookieNames"] == .array([.string("beta")]))
        #expect(answer["responseBodyBytes"] == .int(2))

        let post = Output()
        #expect(await PXSCLI.run(["test", "https://api.example.com/x", "--method", "POST"], environment: environment(rig, output: post)) == 0)
        let said = post.out.get.joined()
        #expect(said.contains("goes to its own host: https://api.example.com/x"))
        for phrase in ["drops request headers X-Debug", "request cookies flag (values hidden)", "request body replaced with 2 bytes",
                       "response cookies beta", "response body replaced with 2 bytes"] {
            #expect(said.contains(phrase), "\(phrase)")
        }
        let get = Output()
        #expect(await PXSCLI.run(["test", "https://api.example.com/x"], environment: environment(rig, output: get)) == 0)
        #expect(get.out.get.joined().contains("request body kept"))
    }

    @Test func theLogSaysWhatTheRuleDidToTheBodies() throws {
        func line(_ change: (inout RequestRecord) -> Void) throws -> String {
            var record = RequestRecord(time: Date(timeIntervalSince1970: 0), method: "POST", url: "https://api.example.com/x", kind: .passthrough,
                                       rule: nil, target: "https://api.example.com", status: 204, durationMilliseconds: 1, failure: nil)
            change(&record)
            return PXSCLI.logLine(JSONValue(encoding: record))
        }
        #expect(try line { _ in } == "POST https://api.example.com/x → 204 (passthrough)")
        #expect(try line {
            $0.requestBodyReplaced = true
            $0.note(responseBody: .replaced("ok"))
        }.hasSuffix(" · request body replaced · response body replaced"))
        #expect(try line { $0.note(responseBody: .notReplaced(status: 204)) }.hasSuffix(" · response body not replaced: a 204 carries none"))
    }
}

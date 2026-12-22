import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication
@testable import ProxySwitchCLI

extension CLIRunTests {
    func decoded(_ output: Output) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(output.out.get.joined().utf8))
    }

    /// A header the replaced body would take out again is refused as any
    /// invalid rule is: 40, nothing saved.
    @Test func aHeaderTheReplacedBodyRemovesIsRefusedAsAnInvalidRule() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let refused = Output()
        #expect(await PXSCLI.run(["map", "api.example.com", "3000", "--replace-request-body", "{}", "--header", "Content-Encoding=gzip", "--json"],
                                 environment: environment(rig, output: refused)) == CLIExitCode.usage.rawValue)
        let error = try decoded(refused)["error"]
        #expect(error?["kind"] == .string("invalidRule"))
        #expect(error?["detail"]?.array?.compactMap(\.string).contains { $0.contains("headerClearedByBody") } == true)
        #expect(await rig.controller.status().rules.isEmpty)
    }

    /// The four address tests the panel and pxs must agree on. A forced
    /// answer sends nothing, so no request rewrite shows; its response
    /// cookie still does. A preflight sends OPTIONS, which carries no body.
    @Test func theAddressTestShowsOnlyTheRequestThatLeaves() async throws {
        func rewriting(_ id: String, _ host: String) -> Rule {
            var rule = localRule(id, host)
            rule.headers = [HeaderSetting(name: "X-A", value: "1")]
            rule.dropHeaders = ["X-Debug"]
            rule.cookies = [CookieSetting(name: "sid", value: "secret-value")]
            rule.replaceRequestBody = RequestBodySetting(text: "{}")
            rule.responseCookies = ["beta=1; Path=/"]
            return rule
        }
        var forced = rewriting("f", "forced.example.com")
        forced.forcedStatus = 503
        let rig = Rig(rules: [forced, rewriting("n", "plain.example.com")])
        _ = await rig.controller.start()
        func run(_ arguments: [String]) async throws -> (json: JSONValue, text: String) {
            let json = Output(), text = Output()
            #expect(await PXSCLI.run(arguments + ["--json"], environment: environment(rig, output: json)) == 0)
            #expect(await PXSCLI.run(arguments, environment: environment(rig, output: text)) == 0)
            return (try decoded(json), text.out.get.joined(separator: "\n"))
        }

        let forcedPost = try await run(["test", "https://forced.example.com/x", "--method", "POST"])
        let answer = try #require(forcedPost.json["answer"])
        #expect(forcedPost.json["sentTo"] == .null)
        #expect(answer["requestHeaderNames"] == .array([]))
        #expect(answer["dropHeaderNames"] == .array([]))
        #expect(answer["requestCookieNames"] == .array([]))
        #expect(answer["requestBodyBytes"] == .null)
        #expect(answer["responseCookieNames"] == .array([.string("beta")]))
        for phrase in ["request headers", "request cookies", "request body"] { #expect(!forcedPost.text.contains(phrase), "\(phrase)") }
        #expect(forcedPost.text.contains("response cookies beta"))

        let post = try await run(["test", "https://plain.example.com/x", "--method", "POST"])
        #expect(post.json["answer"]?["requestBodyBytes"] == .int(2))
        #expect(post.json["answer"]?["requestCookieNames"] == .array([.string("sid")]))
        #expect(post.json["answer"]?["requestHeaderNames"] == .array([.string("X-A")]))
        #expect(post.text.contains("request body replaced with 2 bytes"))

        let get = try await run(["test", "https://plain.example.com/x"])
        #expect(get.json["answer"]?["requestBodyBytes"] == .null)
        #expect(get.json["answer"]?["requestCookieNames"] == .array([.string("sid")]))
        #expect(get.text.contains("request body kept"))
        #expect(get.text.contains("not GET"))

        let preflight = try await run(["test", "https://plain.example.com/x", "--method", "POST", "--preflight"])
        #expect(preflight.json["answer"]?["requestBodyBytes"] == .null)
        #expect(preflight.json["answer"]?["requestCookieNames"] == .array([.string("sid")]))
        #expect(preflight.text.contains("not OPTIONS"))
        #expect(!preflight.text.contains("not POST"))

        let forcedPreflight = try await run(["test", "https://forced.example.com/x", "--method", "POST", "--preflight"])
        #expect(forcedPreflight.json["answer"]?["requestCookieNames"] == .array([]))
        #expect(!forcedPreflight.text.contains("request body"))
        for result in [forcedPost, post, get, preflight, forcedPreflight] { #expect(!result.text.contains("secret-value")) }
    }

    /// The panel's edit holds a change of methods to the same judgment as
    /// `pxs rules set --method`; an edit that keeps them is not judged again.
    @Test func thePanelEditRefusesAMethodChangeThatClashes() async throws {
        var get = localRule("g", "app.example.com")
        get.methods = [.GET]
        var post = localRule("p", "app.example.com")
        post.methods = [.POST]
        let rig = Rig(rules: [get, post])
        _ = await rig.controller.start()

        var all = post
        all.methods = nil
        guard case .failure(let error) = await rig.controller.replace(id: "p", with: all) else {
            Issue.record("saved a rule that shares GET with g")
            return
        }
        #expect(error.kind == .ruleConflict)
        #expect(try storedRules(rig).map(\.methods) == [[.GET], [.POST]])

        var put = post
        put.methods = [.PUT]
        #expect(try await rig.controller.replace(id: "p", with: put).get().methods == [.PUT])
        var renamed = put
        renamed.name = "writes"
        #expect(try await rig.controller.replace(id: "p", with: renamed).get().name == "writes")
    }

    /// stdout is the file alone either way; the warning is one stderr line.
    @Test func exportWarnsAboutRequestValuesWithJSONToo() async throws {
        var rule = localRule("c", "app.example.com")
        rule.cookies = [CookieSetting(name: "sid", value: "s3cret")]
        let rig = Rig(rules: [rule])
        _ = await rig.controller.start()
        for arguments in [["export"], ["export", "--json"]] {
            let output = Output()
            #expect(await PXSCLI.run(arguments, environment: environment(rig, output: output)) == 0)
            #expect(try ConfigFile.parse(Data(output.out.get.joined().utf8)).rules.map(\.id) == ["c"], "\(arguments)")
            #expect(output.err.get.count == 1, "\(arguments)")
        }
        let omitted = Output()
        #expect(await PXSCLI.run(["export", "--json", "--omit-header-values"], environment: environment(rig, output: omitted)) == 0)
        #expect(omitted.err.get.isEmpty)
    }

    /// The body total holds for project rules whether routing was off or
    /// already on, on the same hosts or new ones: at the limit it goes on,
    /// one byte over is 40 with routing left as it was.
    @Test(arguments: [nil, "s0.example.com/p", "p.example.com"])
    func projectRulesAreHeldToTheBodyTotalOnAndOff(onFirstWithPattern pattern: String?) async throws {
        let count = RuleBook.forcedBodyTotalLimit / RuleBook.forcedBodyLimit
        let saved = (0..<count).map { index in
            var rule = localRule("s\(index)", "s\(index).example.com")
            // The saved bodies come to one byte under the total.
            let bytes = RuleBook.forcedBodyLimit - (index == count - 1 ? 1 : 0)
            rule.replaceRequestBody = RequestBodySetting(text: String(repeating: "x", count: bytes))
            return rule
        }
        func project(_ bytes: Int) -> String {
            var rule = localRule("p", pattern ?? "p.example.com")
            rule.replaceRequestBody = RequestBodySetting(text: String(repeating: "y", count: bytes))
            return String(decoding: ConfigFile(rules: [rule]).encoded(), as: UTF8.self)
        }
        let rig = Rig(rules: saved)
        _ = await rig.controller.start()
        let files = ["over": project(2), "at": project(1)]
        if pattern != nil {
            #expect(await PXSCLI.run(["on"], environment: environment(rig, output: Output(), files: files)) == 0)
        }
        let before = await rig.controller.status()

        let refused = Output()
        #expect(await PXSCLI.run(["on", "--config", "over", "--allow-request-body", "--json"],
                                 environment: environment(rig, output: refused, files: files)) == CLIExitCode.usage.rawValue)
        let error = try decoded(refused)["error"]
        #expect(error?["kind"] == .string("invalidRule"))
        #expect(error?["detail"]?.array?.compactMap(\.string).contains { $0.hasSuffix(": forcedBodiesTooLarge") } == true)
        let after = await rig.controller.status()
        #expect(after.power == before.power)
        #expect(after.projectRules == nil)
        #expect(after.engine == before.engine)

        #expect(await PXSCLI.run(["on", "--config", "at", "--allow-request-body"], environment: environment(rig, output: Output(), files: files)) == 0)
        let on = await rig.controller.status()
        #expect(on.power == .on)
        #expect(on.projectRules?.rules.map(\.id) == ["p"])
    }

    @Test func theTotalMessageNamesEveryKindOfBody() {
        let error = Controller.totalError([RuleProblem(index: 0, id: "a", reason: .forcedBodiesTooLarge)], withProject: false)
        #expect(error?.message.contains("forced, request and response bodies") == true)
    }

    /// A rule left without a request value says which kind, in the group
    /// switch and in the import preview, rather than "hidden".
    @Test func missingRequestValuesAreNamedByKind() async throws {
        var cookie = localRule("c", "app.example.com")
        cookie.cookies = [CookieSetting(name: "sid", value: "s3cret")]
        cookie.group = "dev"
        let file = String(decoding: RuleExport.export([cookie], headerValues: .omit), as: UTF8.self)
        let rig = Rig()
        _ = await rig.controller.start()

        let preview = Output()
        #expect(await PXSCLI.run(["import", "redacted"], environment: environment(rig, output: preview, files: ["redacted": file])) == 0)
        let said = preview.out.get.joined(separator: "\n")
        #expect(said.contains("sets cookies sid (values left out of the export)"))
        #expect(said.contains("needs cookie values"))
        #expect(!said.contains("values hidden"))

        #expect(await PXSCLI.run(["import", "redacted", "--yes"], environment: environment(rig, output: Output(), files: ["redacted": file])) == 0)
        let switched = Output()
        #expect(await PXSCLI.run(["group", "use", "dev", "--json"], environment: environment(rig, output: switched)) == CLIExitCode.usage.rawValue)
        let message = try #require(try decoded(switched)["error"]?["message"]?.string)
        #expect(message.contains("cookie values"))
        #expect(!message.contains("header"))
    }
}

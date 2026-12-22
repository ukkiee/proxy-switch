import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication
@testable import ProxySwitchCLI

/// Every setting away from its default, and together still passing the checks,
/// but `replaceResponseBody`: the checks refuse it beside a forced status.
let fullRule = Rule(
    id: "full", name: "staging-api", note: "payments on staging", enabled: false, source: .cli,
    match: .pattern("api.example.com/v1", stripPath: true), target: .remote("https://staging.example.com"),
    keepHost: true, rewriteOrigin: true, headers: [HeaderSetting(name: "X-Debug", value: "1")],
    cors: true, cacheOff: true, responseHeaders: [ResponseHeader(name: "X-Frame-Options", value: "DENY")],
    keepResponseAddresses: true, delayMilliseconds: 1500, forcedStatus: 503,
    forcedBody: #"{"error":"maintenance"}"#, group: "staging", methods: [.POST], graphQLOperations: ["SaveOrder"],
    dropHeaders: ["X-Old"], dropResponseHeaders: ["Server"], cookies: [CookieSetting(name: "flag", value: "on")],
    dropCookies: ["tracking"], responseCookies: ["seen=1; Path=/"], dropResponseCookies: ["ads"],
    replaceRequestBody: RequestBodySetting(text: #"{"amount":1}"#))

/// The stored properties of `rule` that still hold `Rule`'s defaults: a
/// fixture with none of them shows a copy that drops a setting, including
/// one added to `Rule` later.
func settingsAtDefault(_ rule: Rule) -> [String] {
    let plain = Rule(id: "", match: .pattern("", stripPath: false), target: .local(port: 0))
    let defaults = Dictionary(uniqueKeysWithValues: Mirror(reflecting: plain).children.compactMap { child in
        child.label.map { ($0, String(describing: child.value)) }
    })
    return Mirror(reflecting: rule).children.compactMap { child in
        guard let label = child.label, defaults[label] == String(describing: child.value) else { return nil }
        return label
    }
}

/// The stored properties outside `except` whose values differ between the two rules.
func differingSettings(_ one: Rule, _ other: Rule, except: Set<String>) -> [String] {
    let theirs = Dictionary(uniqueKeysWithValues: Mirror(reflecting: other).children.compactMap { child in
        child.label.map { ($0, String(describing: child.value)) }
    })
    return Mirror(reflecting: one).children.compactMap { child in
        guard let label = child.label, !except.contains(label), theirs[label] != String(describing: child.value) else { return nil }
        return label
    }
}

extension CLIParserTests {
    @Test func rulesCopyReachesTheSocket() throws {
        #expect(try CLIParser.parse(["rules", "copy", "staging-api", "api.example.com/v2", "--name", "v2"]).command
            == .request(ControlRequest(command: "rules.copy", arguments: [
                "rule": .string("staging-api"), "pattern": .string("api.example.com/v2"), "name": .string("v2"),
            ])))
        #expect(try CLIParser.parse(["rules", "copy", "a", "b.example.com"]).command
            == .request(ControlRequest(command: "rules.copy", arguments: ["rule": .string("a"), "pattern": .string("b.example.com")])))
        #expect(CLIParser.usage.contains("pxs rules copy <rule> <pattern> [--name N]"))
        #expect(ControlService.commands.contains("rules.copy"))
    }

    @Test(arguments: [
        ["rules", "copy", "a"],
        ["rules", "copy", "a", "b.example.com", "c.example.com"],
        ["rules", "copy", "a", "b.example.com", "--target", "3000"],
        ["rules", "copy", "a", "b.example.com", "--name"],
    ])
    func rulesCopyUsageErrors(_ arguments: [String]) {
        do {
            _ = try CLIParser.parse(arguments)
            Issue.record("parsed \(arguments)")
        } catch {
            #expect(error.kind == .usage)
        }
    }
}

extension CLIRunTests {
    func copyRig() async -> Rig {
        let rig = Rig(rules: [
            fullRule,
            localRule("web", "app.example.com", name: "web"),
            localRule("shop", "shop.example.com", port: 4000),
            Rule(id: "rx", match: .regex("https://docs\\.example\\.com/v1/.*", hosts: ["docs.example.com"], stripPrefix: "/v1"),
                 target: .local(port: 5000)),
        ])
        _ = await rig.controller.start()
        return rig
    }

    func savedRules(_ rig: Rig) throws -> [Rule] {
        try ConfigFile.parse(try rig.fs.read(rig.paths.settings)).rules
    }

    @Test func copyAddsTheWholeRuleOnTheNewPattern() async throws {
        #expect(settingsAtDefault(fullRule) == ["replaceResponseBody"])
        let rig = await copyRig()
        let output = Output()
        #expect(await PXSCLI.run(["rules", "copy", "staging-api", "api.example.com/v2", "--json"], environment: environment(rig, output: output)) == 0)
        let answer = try JSONDecoder().decode(JSONValue.self, from: Data(output.out.get.joined().utf8))
        let rules = try savedRules(rig)
        #expect(rules.count == 5)
        let copy = try #require(rules.last)
        #expect(answer["rule"]?["id"] == .string(copy.id))
        #expect(differingSettings(fullRule, copy, except: ["id", "match", "name", "source"]) == [])
        #expect(copy.id != fullRule.id)
        #expect(copy.match == .pattern("api.example.com/v2", stripPath: true))
        #expect(copy.name == nil)
        #expect(copy.source == .cli)
        #expect(rules.first == fullRule)
    }

    @Test func copyTakesANameAndSaysWhatItAdded() async throws {
        let rig = await copyRig()
        let output = Output()
        #expect(await PXSCLI.run(["rules", "copy", "web", "admin.example.com", "--name", "admin"], environment: environment(rig, output: output)) == 0)
        #expect(output.out.get == ["added admin.example.com → localhost:3000 (on) [admin]"])
        #expect(try savedRules(rig).last?.name == "admin")
    }

    @Test func aRegexRuleIsCopiedOntoANewRegexWithItsHosts() async throws {
        let rig = await copyRig()
        #expect(await PXSCLI.run(["rules", "copy", "rx", "https://docs\\.example\\.com/v1/beta/.*"], environment: environment(rig, output: Output())) == 0)
        #expect(try savedRules(rig).last?.match == .regex("https://docs\\.example\\.com/v1/beta/.*", hosts: ["docs.example.com"], stripPrefix: "/v1"))
    }

    @Test(arguments: [
        // No such rule.
        (["rules", "copy", "nope", "b.example.com"], Int32(45)),
        // The original's own pattern, and another rule's in the same group.
        (["rules", "copy", "staging-api", "api.example.com/v1"], Int32(43)),
        (["rules", "copy", "web", "app.example.com"], Int32(43)),
        (["rules", "copy", "web", "shop.example.com"], Int32(43)),
        // A pattern the checks refuse, and path stripping kept on a pattern with no path.
        (["rules", "copy", "web", "app.example.com?x=1"], Int32(40)),
        (["rules", "copy", "staging-api", "api.example.com"], Int32(40)),
        // A name another rule has.
        (["rules", "copy", "staging-api", "api.example.com/v2", "--name", "web"], Int32(43)),
    ])
    func refusedCopiesChangeNothing(_ arguments: [String], _ code: Int32) async throws {
        let rig = await copyRig()
        let before = try savedRules(rig)
        let output = Output()
        #expect(await PXSCLI.run(arguments + ["--json"], environment: environment(rig, output: output)) == code)
        let answer = try JSONDecoder().decode(JSONValue.self, from: Data(output.out.get.joined().utf8))
        #expect(answer["error"]?["kind"] != nil)
        #expect(try savedRules(rig) == before)
    }

    /// Project rules live in the project file, which pxs never writes: like
    /// every other rule edit, a copy cannot find them.
    @Test func aProjectRuleIsNotFound() async throws {
        let rig = await copyRig()
        _ = try await rig.controller.turnOn(project: ProjectRules(path: "/repo/pxs.json", rules: [localRule("proj", "proj.example.com", port: 5173)])).get()
        #expect(await PXSCLI.run(["rules", "copy", "proj", "proj2.example.com"], environment: environment(rig, output: Output())) == 45)
        #expect(try savedRules(rig).count == 4)
    }

    /// A copy that is on, on a match another group's rule has on, would never
    /// be reached: refused as `map` refuses it.
    @Test func anOnCopyBehindAnotherGroupIsAConflict() async throws {
        let rig = Rig(rules: [
            Rule(id: "l", match: .pattern("app.example.com", stripPath: false), target: .local(port: 3000), group: "local"),
            Rule(id: "q", match: .pattern("qa.example.com", stripPath: false), target: .local(port: 4000), group: "qa"),
        ])
        _ = await rig.controller.start()
        let output = Output()
        #expect(await PXSCLI.run(["rules", "copy", "q", "app.example.com"], environment: environment(rig, output: output)) == 43)
        #expect(output.err.get.joined().contains("pxs group off local"))
    }
}

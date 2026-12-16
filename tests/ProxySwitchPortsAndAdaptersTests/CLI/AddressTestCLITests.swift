import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication
@testable import ProxySwitchCLI

extension CLIParserTests {
    @Test(arguments: [
        ["test", "app.example.com/api"],
        ["test", "ftp://app.example.com/"],
        ["test", "https://app.example.com/", "--method", "TRACE"],
        ["test", "https://app.example.com/", "--method", "GET,POST"],
        ["test"],
    ])
    func addressTestUsageErrors(_ arguments: [String]) {
        do {
            _ = try CLIParser.parse(arguments)
            Issue.record("parsed \(arguments)")
        } catch {
            #expect(error.kind == .usage)
        }
    }
}

extension CLIRunTests {
    /// Off, with no project rules: the saved rules alone. Exit 0 only when a rule takes it.
    @Test func testSaysWhichRuleTakesTheRequestWithRoutingOff() async throws {
        var writes = localRule("writes", "app.example.com/api", port: 5000)
        writes.methods = [.POST]
        let rig = Rig(rules: [localRule("off", "app.example.com/api", port: 4000, enabled: false), writes,
                              Rule(id: "api", name: "api", match: .pattern("app.example.com/api", stripPath: true), target: .local(port: 3000))])
        _ = await rig.controller.start()
        #expect(await rig.controller.status().power == .off)

        let text = Output()
        #expect(await PXSCLI.run(["test", "https://app.example.com/api/users?id=1"], environment: environment(rig, output: text)) == 0)
        #expect(text.out.get.joined(separator: "\n") == """
            GET https://app.example.com/api/users?id=1
            taken by rule 3 [api] app.example.com/api → localhost:3000
              goes to http://localhost:3000/users?id=1
            matches the address but did not take it:
              rule 1 app.example.com/api → localhost:4000: off
              rule 2 POST app.example.com/api → localhost:5000: takes only POST
            """)

        let json = Output()
        #expect(await PXSCLI.run(["test", "https://app.example.com/api/users", "--method", "post", "--json"],
                                 environment: environment(rig, output: json)) == 0)
        let answer = try JSONDecoder().decode(JSONValue.self, from: Data(json.out.get.joined().utf8))
        #expect(answer["verdict"] == .string("taken"))
        #expect(answer["rule"]?["id"] == .string("writes"))
        #expect(answer["rule"]?["list"] == .string("saved"))
        #expect(answer["rule"]?["position"] == .int(2))
        #expect(answer["sentTo"] == .string("http://localhost:5000/api/users"))
        #expect(answer["passedOver"]?.array?.compactMap { $0["reason"]?.string } == ["disabled", "hidden"])
        #expect(answer["passedOver"]?.array?.last?["hiddenBy"]?["id"] == .string("writes"))

        let none = Output()
        #expect(await PXSCLI.run(["test", "https://app.example.com/other"], environment: environment(rig, output: none))
            == CLIExitCode.testNotTaken.rawValue)
        #expect(none.out.get.joined().contains("no rule takes it: it goes to its own host, https://app.example.com/other"))
        let elsewhere = Output()
        #expect(await PXSCLI.run(["test", "https://other.example.com/", "--json"], environment: environment(rig, output: elsewhere))
            == CLIExitCode.testNotTaken.rawValue)
        #expect(try JSONDecoder().decode(JSONValue.self, from: Data(elsewhere.out.get.joined().utf8))["verdict"] == .string("notRouted"))
    }

    /// Project rules count while on, and `--config` brings a file in with routing off.
    @Test func testCountsProjectRules() async throws {
        let rig = Rig(rules: [localRule("site", "app.example.com", port: 3000)])
        _ = await rig.controller.start()
        let files = ["local.json": String(decoding: ConfigFile(rules: [localRule("p1", "web.example.com", port: 5173)]).encoded(), as: UTF8.self)]
        #expect(await PXSCLI.run(["test", "https://web.example.com/"], environment: environment(rig, output: Output(), files: files))
            == CLIExitCode.testNotTaken.rawValue)

        let given = Output()
        #expect(await PXSCLI.run(["test", "https://web.example.com/", "--config", "local.json", "--json"],
                                 environment: environment(rig, output: given, files: files)) == 0)
        let answer = try JSONDecoder().decode(JSONValue.self, from: Data(given.out.get.joined().utf8))
        #expect(answer["rule"]?["list"] == .string("project"))
        #expect(answer["rule"]?["position"] == .int(1))
        #expect(answer["projectRules"] == .string("local.json"))
        // A test changes nothing: routing stays off, no project rules held.
        #expect(await rig.controller.status().power == .off)
        #expect(await rig.controller.status().projectRules == nil)

        #expect(await PXSCLI.run(["on", "--config", "local.json"], environment: environment(rig, output: Output(), files: files)) == 0)
        let on = Output()
        #expect(await PXSCLI.run(["test", "https://web.example.com/"], environment: environment(rig, output: on)) == 0)
        #expect(on.out.get.joined(separator: "\n").contains("taken by project rule 1 web.example.com → localhost:5173"))
    }

    @Test func aRegexThatCannotRunExits54() async throws {
        let regex = Rule(id: "re", match: .regex(#"https://app\.example\.com/.*"#, hosts: ["app.example.com"], stripPrefix: nil),
                         target: .local(port: 3000))
        let rig = Rig(rules: [regex])
        _ = await rig.controller.start()
        let url = "https://app.example.com/" + String(repeating: "a", count: RuleBook.regexInputLimit)
        let output = Output()
        #expect(await PXSCLI.run(["test", url], environment: environment(rig, output: output)) == CLIExitCode.testUndecidable.rawValue)
        #expect(output.out.get.joined().contains("undecidable: rule 1"))
    }

    /// Refused before the app is asked, or opened.
    @Test func aBadAddressNeverOpensTheApp() async {
        let output = Output()
        let code = await PXSCLI.run(["test", "app.example.com/api"], environment: environment(nil, output: output, launch: {
            Issue.record("opened the app")
            return false
        }))
        #expect(code == CLIExitCode.usage.rawValue)
        #expect(output.err.get.joined().contains("http:// or https://"))
    }
}

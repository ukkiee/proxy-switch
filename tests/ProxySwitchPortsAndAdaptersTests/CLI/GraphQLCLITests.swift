import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication
@testable import ProxySwitchCLI

extension CLIParserTests {
    @Test func graphQLFlagsReachTheSocketAsCoreWritesThem() throws {
        #expect(try CLIParser.parse(["map", "api.example.com/graphql", "3000", "--graphql", "SaveUser", "--graphql", "GetUser,GetMe"]).command
            == .request(ControlRequest(command: "map", arguments: [
                "pattern": .string("api.example.com/graphql"), "target": .string("3000"),
                "graphqlOperations": .array([.string("GetMe"), .string("GetUser"), .string("SaveUser")]),
            ])))
        #expect(try CLIParser.parse(["rules", "set", "api", "--graphql", "GetUser"]).command
            == .request(ControlRequest(command: "rules.set", arguments: ["rule": .string("api"), "graphqlOperations": .array([.string("GetUser")])])))
        #expect(try CLIParser.parse(["rules", "set", "api", "--no-graphql"]).command
            == .request(ControlRequest(command: "rules.set", arguments: ["rule": .string("api"), "clearGraphqlOperations": .bool(true)])))
        #expect(try CLIParser.parse(["rules", "copy", "api", "api.example.com/graphql", "--graphql", "GetMe"]).command
            == .request(ControlRequest(command: "rules.copy", arguments: [
                "rule": .string("api"), "pattern": .string("api.example.com/graphql"), "graphqlOperations": .array([.string("GetMe")]),
            ])))
        for flag in ["--graphql NAME", "--no-graphql"] { #expect(CLIParser.usage.contains(flag)) }
    }

    @Test(arguments: [
        ["map", "a.example.com", "3000", "--graphql", "Get-User"],
        ["map", "a.example.com", "3000", "--graphql", "GetUser,"],
        ["map", "a.example.com", "3000", "--graphql", ""],
        ["map", "a.example.com", "3000", "--graphql"],
        ["map", "a.example.com", "3000", "--graphql", (0..<33).map { "Op\($0)" }.joined(separator: ",")],
        ["map", "a.example.com", "3000", "--no-graphql"],
        ["rules", "set", "a", "--graphql", "GetUser", "--no-graphql"],
        ["rules", "copy", "a", "a.example.com", "--no-graphql"],
        ["test", "https://a.example.com/", "--graphql", "GetUser,GetMe"],
        ["test", "https://a.example.com/", "--graphql", "9"],
    ])
    func graphQLUsageErrors(_ arguments: [String]) {
        do {
            _ = try CLIParser.parse(arguments)
            Issue.record("parsed \(arguments)")
        } catch {
            #expect(error.kind == .usage)
        }
    }
}

extension CLIRunTests {
    /// One address split by name: a rule for the rest stays last whatever is
    /// added, since it would take every request before the ones below it.
    @Test func rulesOnOneAddressSplitByNameStayAboveTheOneForTheRest() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let address = "api.example.com/graphql"
        let run = { (arguments: [String]) async in await PXSCLI.run(arguments, environment: self.environment(rig, output: Output())) }
        #expect(await run(["map", address, "3000", "--name", "rest"]) == 0)
        #expect(await run(["map", address, "4000", "--name", "user", "--graphql", "GetUser", "--method", "POST"]) == 0)
        #expect(await run(["map", address, "4000", "--name", "save", "--graphql", "SaveUser,SaveCart", "--status", "500"]) == 0)
        #expect(try storedRules(rig).map(\.name) == ["user", "save", "rest"])

        // A shared name is one request two rules would take.
        #expect(await run(["map", address, "5000", "--graphql", "GetUser"]) == CLIExitCode.ruleConflict.rawValue)
        #expect(await run(["rules", "copy", "save", address, "--graphql", "SaveCart"]) == CLIExitCode.ruleConflict.rawValue)
        #expect(await run(["rules", "copy", "save", address, "--name", "drop", "--graphql", "DropCart"]) == 0)
        #expect(try storedRules(rig).map(\.name) == ["user", "save", "drop", "rest"])
        #expect(try storedRules(rig)[2].forcedStatus == 500)

        // An edit keeps its place; taking the names away would share the rest's.
        #expect(await run(["rules", "set", "save", "--graphql", "SaveCart"]) == 0)
        #expect(try storedRules(rig)[1].graphQLOperations == ["SaveCart"])
        #expect(await run(["rules", "set", "save", "--no-graphql"]) == CLIExitCode.ruleConflict.rawValue)
        #expect(await run(["unmap", "rest"]) == 0)
        #expect(await run(["rules", "set", "save", "--no-graphql"]) == 0)
        #expect(try storedRules(rig)[1].graphQLOperations == nil)

        let listed = Output()
        #expect(await PXSCLI.run(["rules", "list"], environment: environment(rig, output: listed)) == 0)
        let lines = listed.out.get.joined().components(separatedBy: "\n")
        #expect(lines.first?.hasPrefix("1. POST GetUser api.example.com/graphql → localhost:4000 (on) [user]") == true, "\(lines)")
        let json = Output()
        #expect(await PXSCLI.run(["rules", "list", "--json"], environment: environment(rig, output: json)) == 0)
        let rules = try #require(try JSONDecoder().decode(JSONValue.self, from: Data(json.out.get.joined().utf8))["rules"]?.array)
        #expect(rules.map { $0["graphqlOperations"] } == [.array([.string("GetUser")]), nil, .array([.string("DropCart")])])
    }

    /// Mapping a named rule again replaces it, moved up only when it would sit below the rule for the rest.
    @Test func mappingANamedRuleAgainKeepsItAboveTheOneForTheRest() async throws {
        let rig = Rig(rules: [localRule("one", "api.example.com/graphql", name: "one"), localRule("rest", "app.example.com/graphql", name: "rest"),
                              localRule("last", "last.example.com", name: "last")])
        _ = await rig.controller.start()
        #expect(await PXSCLI.run(["map", "app.example.com/graphql", "4000", "--name", "last", "--graphql", "GetUser"],
                                 environment: environment(rig, output: Output())) == 0)
        #expect(try storedRules(rig).map(\.name) == ["one", "last", "rest"])
        #expect(await PXSCLI.run(["map", "app.example.com/graphql", "4100", "--name", "last", "--graphql", "GetMe"],
                                 environment: environment(rig, output: Output())) == 0)
        #expect(try storedRules(rig).map(\.name) == ["one", "last", "rest"])
        #expect(try storedRules(rig)[1].graphQLOperations == ["GetMe"])
    }

    @Test func theSocketRefusesANameTheCLIWouldRefuse() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let service = ControlService(controller: rig.controller)
        for (names, detail) in [([JSONValue.string("Get-User")], "Get-User"), ([], nil), ([.int(3)], nil)] as [([JSONValue], String?)] {
            let answer = await service.handle(ControlRequest(command: "map", arguments: [
                "pattern": .string("app.example.com"), "target": .string("3000"), "graphqlOperations": .array(names),
            ]))
            guard case .failure(let error) = answer else {
                Issue.record("mapped \(names)")
                continue
            }
            #expect(error.kind == .usage)
            if let detail { #expect(error.detail == .string(detail)) }
        }
        #expect(await rig.controller.status().rules.isEmpty)
    }

    /// Without a name the answer is that it depends, never a guess; exit 0 only when a rule takes it.
    @Test func testSaysTheAnswerHangsOnTheName() async throws {
        var user = localRule("user", "api.example.com/graphql", port: 4000)
        user.graphQLOperations = ["GetUser", "GetMe"]
        let rig = Rig(rules: [user, localRule("rest", "api.example.com/graphql", port: 3000)])
        _ = await rig.controller.start()
        let url = "https://api.example.com/graphql"
        func test(_ more: [String]) async throws -> (code: Int32, text: String) {
            let output = Output()
            let code = await PXSCLI.run(["test", url, "--method", "POST"] + more, environment: environment(rig, output: output))
            return (code, output.out.get.joined(separator: "\n"))
        }
        let open = try await test([])
        #expect(open.code == CLIExitCode.testUndecidable.rawValue)
        #expect(open.text.contains("depends on the GraphQL operation name"))
        #expect(open.text.contains("GetMe, GetUser"))
        #expect(!open.text.contains("localhost:3000"))
        let openJSON = try JSONDecoder().decode(JSONValue.self, from: Data(try await test(["--json"]).text.utf8))
        #expect(openJSON["verdict"] == .string("dependsOnGraphqlName"))
        #expect(openJSON["rule"]?["id"] == .string("user"))
        #expect(openJSON["graphqlOperation"] == nil || openJSON["graphqlOperation"] == .null)

        let taken = try JSONDecoder().decode(JSONValue.self, from: Data(try await test(["--graphql", "GetMe", "--json"]).text.utf8))
        #expect(taken["verdict"] == .string("taken") && taken["rule"]?["id"] == .string("user"))
        #expect(taken["graphqlOperation"] == .string("GetMe"))
        let other = try await test(["--graphql", "GetCart"])
        #expect(other.code == 0)
        #expect(other.text.contains("taken by rule 2"))
        let otherJSON = try JSONDecoder().decode(JSONValue.self, from: Data(try await test(["--graphql", "GetCart", "--json"]).text.utf8))
        #expect(otherJSON["passedOver"]?.array?.first?["reason"] == .string("graphql"))
        #expect(otherJSON["passedOver"]?.array?.first?["rule"]?["graphqlOperations"] == .array([.string("GetMe"), .string("GetUser")]))
        #expect(other.text.contains("takes only GraphQL GetMe, GetUser"))
    }

    /// A rule's names can take 4 KB, and an answer is one line of the socket.
    @Test func aRulesNamesStandOnceInTheTestAndTheImportAnswer() async throws {
        var user = localRule("user", "api.example.com/graphql", port: 4000), cart = localRule("cart", "api.example.com/graphql", port: 4100)
        (user.graphQLOperations, cart.graphQLOperations) = (["GetUser"], ["GetCart"])
        let rest = localRule("rest", "api.example.com/graphql", port: 3000)
        let rig = Rig(rules: [user, cart, rest])
        _ = await rig.controller.start()
        func count(_ word: String, _ arguments: [String], files: [String: String] = [:]) async -> Int {
            let output = Output()
            _ = await PXSCLI.run(arguments + ["--json"], environment: environment(rig, output: output, files: files))
            return output.out.get.joined().components(separatedBy: "\"" + word + "\"").count - 1
        }
        let test = ["test", "https://api.example.com/graphql", "--method", "POST", "--graphql"]
        #expect(await count("GetUser", test + ["GetCart"]) == 1)
        // Taken by it: once more as the request's own name, not again by the rule it hides.
        #expect(await count("GetUser", test + ["GetUser"]) == 2)
        let file = String(decoding: ConfigFile(rules: [rest, user]).encoded(), as: UTF8.self)
        #expect(await count("GetUser", ["import", "in.json", "--replace"], files: ["in.json": file]) == 2, "the removed rule and the added one")
    }

    /// Whatever its name, the request goes to the rule above.
    @Test func testSaysARuleBelowTheOneForTheRestIsHidden() async throws {
        var user = localRule("user", "api.example.com/graphql", port: 4000, name: "user")
        user.graphQLOperations = ["GetUser"]
        let rig = Rig(rules: [localRule("rest", "api.example.com/graphql", port: 3000, name: "rest"), user])
        _ = await rig.controller.start()
        let output = Output()
        #expect(await PXSCLI.run(["test", "https://api.example.com/graphql", "--method", "POST"], environment: environment(rig, output: output)) == 0)
        let text = output.out.get.joined(separator: "\n")
        #expect(text.contains("taken by rule 1 [rest]"))
        #expect(text.contains("below rule 1 [rest], which takes it first"), "\(text)")
    }

    /// The file's order is kept, so what it leaves out of reach is said, before the import and after it.
    @Test func importSaysWhichRulesTheListKeepsBelowTheOneForTheRest() async throws {
        var user = localRule("user", "api.example.com/graphql", port: 4000, name: "user")
        user.graphQLOperations = ["GetUser"]
        let rest = localRule("rest", "api.example.com/graphql", port: 3000, name: "rest")
        let files = ["in.json": String(decoding: ConfigFile(rules: [rest, user]).encoded(), as: UTF8.self)]
        let rig = Rig(rules: [localRule("old", "old.example.com")])
        _ = await rig.controller.start()
        for arguments in [["import", "in.json", "--replace"], ["import", "in.json", "--replace", "--yes"]] {
            let output = Output()
            #expect(await PXSCLI.run(arguments, environment: environment(rig, output: output, files: files)) == 0)
            let line = output.out.get.joined(separator: "\n").components(separatedBy: "\n").first { $0.hasPrefix("shadowed: ") }
            #expect(line?.contains("rule 2 [user] is below rule 1 [rest] api.example.com/graphql, which") == true, "\(arguments): \(line ?? "")")
        }
        #expect(try storedRules(rig).map(\.id) == ["rest", "user"])

        // Added to a list that has the order already, it is said too; the added rule itself goes above.
        var cart = localRule("cart", "api.example.com/graphql", port: 4100, name: "cart")
        cart.graphQLOperations = ["GetCart"]
        let json = Output()
        #expect(await PXSCLI.run(["import", "in.json", "--json"],
                                 environment: environment(rig, output: json, files: ["in.json": String(decoding: ConfigFile(rules: [cart]).encoded(), as: UTF8.self)])) == 0)
        let told = try #require(try JSONDecoder().decode(JSONValue.self, from: Data(json.out.get.joined().utf8))["shadowed"]?.array)
        #expect(told == [.object(["by": .object(["position": .int(2), "name": .string("rest"), "match": .string("api.example.com/graphql")]),
                                  "rules": .array([.object(["position": .int(3), "name": .string("user")])])])])
    }

    /// The rule named is the one that takes the request, for each method: moving another would change nothing.
    @Test func importNamesTheRuleThatTakesEachMethodFirst() async throws {
        let address = "api.example.com/graphql"
        var reads = localRule("reads", address, port: 4000, name: "reads"), more = localRule("more", address, port: 4100, name: "more")
        var writes = localRule("writes", address, port: 4200, name: "writes"), save = localRule("save", address, port: 3000, name: "save")
        (reads.methods, more.methods, writes.methods, save.methods) = ([.GET], [.GET, .HEAD], [.POST], [.GET, .HEAD, .POST, .PUT])
        save.graphQLOperations = ["SaveOrder"]
        let files = ["in.json": String(decoding: ConfigFile(rules: [reads, more, writes, save]).encoded(), as: UTF8.self)]
        let rig = Rig()
        _ = await rig.controller.start()
        for more in [[], ["--yes"]] {
            let output = Output()
            #expect(await PXSCLI.run(["import", "in.json", "--replace"] + more, environment: environment(rig, output: output, files: files)) == 0)
            let lines = output.out.get.joined(separator: "\n").components(separatedBy: "\n").filter { $0.hasPrefix("shadowed: ") }
            #expect(lines.count == 3, "\(lines)")
            for (line, words) in zip(lines, ["rule 4 [save] for GET is below rule 1 [reads]", "rule 4 [save] for HEAD is below rule 2 [more]",
                                             "rule 4 [save] for POST is below rule 3 [writes]"]) { #expect(line.contains(words), "\(line)") }
        }
        // As the saved rules judge the requests.
        let book = try RuleBook(ConfigFile(rules: storedRules(rig)))
        let url = try #require(RequestURL(string: "https://" + address))
        let takers = [RuleMethod.GET, .HEAD, .POST, .PUT].map { book.test(url, method: $0, graphQL: "SaveOrder").rule?.id }
        #expect(takers == ["reads", "more", "writes", "save"])
    }

    /// Two rules alike on one match: no request would reach the second.
    @Test(arguments: [["--graphql", "GetUser"], ["--method", "POST"], []])
    func mappingANamedRuleOntoAnotherRulesMatchIsRefusedThoughTheyAreAlike(_ condition: [String]) async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let run = { (arguments: [String]) async in await PXSCLI.run(arguments, environment: self.environment(rig, output: Output())) }
        let address = ["map", "api.example.com/graphql", "3000"]
        #expect(await run(address + condition + ["--name", "one"]) == 0)
        #expect(await run(["map", "app.example.com", "3000", "--name", "two"]) == 0)
        let before = try storedRules(rig)
        #expect(await run(address + condition + ["--name", "two"]) == CLIExitCode.ruleConflict.rawValue)
        #expect(try storedRules(rig) == before)
        // Itself again, by its name or without one.
        #expect(await run(address + condition + ["--name", "one"]) == 0)
        #expect(await run(address + condition) == 0)
        #expect(try storedRules(rig) == before)
    }

    /// Export and import carry the names, and a project file may have them without any new consent.
    @Test func namesTravelThroughExportImportAndProjectFiles() async throws {
        var user = localRule("user", "api.example.com/graphql", port: 4000)
        user.graphQLOperations = ["GetUser"]
        let file = String(decoding: ConfigFile(rules: [user]).encoded(), as: UTF8.self)
        let rig = Rig(rules: [localRule("rest", "api.example.com/graphql", port: 3000)])
        _ = await rig.controller.start()
        #expect(await PXSCLI.run(["import", "names.json", "--yes"], environment: environment(rig, output: Output(), files: ["names.json": file])) == 0)
        #expect(try storedRules(rig).map(\.graphQLOperations) == [["GetUser"], nil])
        user.id = "project"
        user.graphQLOperations = ["GetMe"]
        let project = String(decoding: ConfigFile(rules: [user]).encoded(), as: UTF8.self)
        #expect(await PXSCLI.run(["on", "--config", "pxs.json"], environment: environment(rig, output: Output(), files: ["pxs.json": project])) == 0)
        #expect(await rig.controller.status().projectRules?.rules.first?.graphQLOperations == ["GetMe"])
    }
}

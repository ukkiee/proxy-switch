import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication
@testable import ProxySwitchCLI

extension CLIRunTests {
    func file(_ rules: [Rule]) -> String { String(decoding: ConfigFile(rules: rules).encoded(), as: UTF8.self) }

    /// A fault in the saved list itself is 40 with a project on as without
    /// one; 43 is only for what the two lists do together.
    @Test(arguments: [false, true])
    func aFaultOfTheSavedListIsNotAProjectConflict(_ withProject: Bool) async throws {
        var saved = localRule("s", "s.example.com")
        saved.replaceRequestBody = RequestBodySetting(text: "x")
        let rig = Rig(rules: [saved, localRule("t", "t.example.com", name: "taken")])
        _ = await rig.controller.start()
        func run(_ arguments: [String]) async -> (Int32, Output) {
            let output = Output()
            let code = await PXSCLI.run(arguments + ["--json"],
                                        environment: environment(rig, output: output, files: ["p.json": file([localRule("p", "p.example.com", name: "theirs")])]))
            return (code, output)
        }
        if withProject { #expect(await run(["on", "--config", "p.json"]).0 == 0) }
        let before = try storedRules(rig)

        for change in [["--method", "GET"], ["--response-cookie", "bad"], ["--name", "taken"]] {
            let (code, output) = await run(["rules", "set", "s"] + change)
            #expect(code == CLIExitCode.usage.rawValue, "\(change)")
            #expect(try decoded(output)["error"]?["kind"] == .string("invalidRule"), "\(change)")
        }
        #expect(try storedRules(rig) == before)
        if withProject {
            let (code, output) = await run(["rules", "set", "s", "--name", "theirs"])
            #expect(code == CLIExitCode.ruleConflict.rawValue)
            #expect(try decoded(output)["error"]?["kind"] == .string("ruleConflict"))
            #expect(try storedRules(rig) == before)
        }
    }

    /// The refusal carries, for the panel, whose bodies are over the total,
    /// and the socket's error keeps its three keys.
    @Test func aBodyTotalRefusalSaysWhoseBodiesInProcessOnly() async throws {
        func carrying(_ id: String, _ bytes: Int) -> Rule {
            var rule = localRule(id, "\(id).example.com")
            rule.replaceResponseBody = String(repeating: "x", count: bytes)
            return rule
        }
        let rig = Rig(rules: (0..<3).map { carrying("s\($0)", RuleBook.forcedBodyLimit) })
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn(project: ProjectRules(path: "p.json", rules: [carrying("p", RuleBook.forcedBodyLimit)])).get()
        func refusal(_ rule: Rule) async -> ControlError? {
            guard case .failure(let error) = await rig.controller.add(rule) else { return nil }
            return error
        }
        let withProject = try #require(await refusal(carrying("a", 1)))
        #expect(withProject.kind == .invalidRule && withProject.bodyTotal == .withProject)
        #expect(JSONValue(encoding: withProject).object.map { Set($0.keys) } == ["kind", "message", "detail"])

        _ = await rig.controller.turnOff()
        _ = try await rig.controller.add(carrying("b", RuleBook.forcedBodyLimit)).get()
        let alone = try #require(await refusal(carrying("a", 1)))
        #expect(alone.kind == .invalidRule && alone.bodyTotal == .savedRules)
        // A rule that is wrong by itself is not about the total.
        let other = try #require(await refusal(localRule("s0", "z.example.com")))
        #expect(other.kind == .invalidRule && other.bodyTotal == nil)
    }

    // U+AC00 is three bytes; U+1100 U+1161 is six and compares equal to it.
    static let spellings = ("\u{AC00}", "\u{1100}\u{1161}")

    func sending(_ text: String) -> Rule {
        var rule = localRule("b", "b.example.com", name: "b")
        rule.replaceRequestBody = RequestBodySetting(text: text)
        return rule
    }

    func bytes(_ rules: [Rule]?) -> Int? { rules?.first?.replaceRequestBody?.text?.utf8.count }

    /// Mapped again under its name with a body of other bytes, the rule takes
    /// the new body; the same bytes are the rule already there.
    @Test func mappingAgainTakesABodyOfOtherBytes() throws {
        var request = mapRequest("b.example.com", "3000", name: "b")
        request.replaceRequestBody = Self.spellings.1
        let config = ConfigFile(rules: [sending(Self.spellings.0)])
        let (replaced, _, outcome) = try RuleEdits.map(request, into: config, newID: { "new" })
        #expect(outcome == .replaced)
        #expect(bytes(replaced.rules) == 6)
        #expect(try RuleEdits.map(request, into: replaced, newID: { "new" }).2 == .alreadyPresent)
    }

    /// A project file, and the settings file edited outside, count as changed
    /// when only the bytes of a body did.
    @Test func aBodyOfOtherBytesReachesTheRunningRules() async throws {
        let rig = Rig(rules: [localRule("s", "s.example.com")])
        _ = await rig.controller.start()
        func on(_ text: String) async throws -> ControllerStatus {
            var rule = sending(text)
            rule.id = "p"
            return try await rig.controller.turnOn(project: ProjectRules(path: "p.json", rules: [rule])).get()
        }
        #expect(bytes(try await on(Self.spellings.0).projectRules?.rules) == 3)
        let reloads = rig.http.reloads
        #expect(bytes(try await on(Self.spellings.0).projectRules?.rules) == 3)
        #expect(rig.http.reloads == reloads)
        #expect(bytes(try await on(Self.spellings.1).projectRules?.rules) == 6)
        #expect(rig.http.reloads == reloads + 1)

        let outside = Rig(rules: [sending(Self.spellings.0)])
        _ = await outside.controller.start()
        outside.fs.files.with { $0[outside.paths.settings] = ConfigFile(rules: [sending(Self.spellings.1)]).encoded() }
        await outside.controller.settingsFileChanged()
        #expect(bytes(await outside.controller.status().rules) == 6)
    }
}

import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication
@testable import ProxySwitchCLI

extension CLIRunTests {
    /// `on --config` checks the file it is given even when its rules equal
    /// the project in force: two texts Swift reads as equal can differ in
    /// bytes, and the total counts bytes. At the limit it goes on; one
    /// canonical-equal text over it is 40 with routing and the engine as they were.
    @Test func aProjectEqualToTheOneInForceIsStillHeldToTheBodyTotal() async throws {
        let count = RuleBook.forcedBodyTotalLimit / RuleBook.forcedBodyLimit
        let saved = (0..<count).map { index in
            var rule = localRule("s\(index)", "s\(index).example.com")
            // Three bytes under the total, so a three-byte project body meets it.
            let bytes = RuleBook.forcedBodyLimit - (index == count - 1 ? 3 : 0)
            rule.replaceRequestBody = RequestBodySetting(text: String(repeating: "x", count: bytes))
            return rule
        }
        // U+AC00 is three bytes; U+1100 U+1161 is six and compares equal to it.
        let atLimit = "\u{AC00}", over = "\u{1100}\u{1161}"
        #expect(atLimit == over && atLimit.utf8.count == 3 && over.utf8.count == 6)
        func project(_ text: String) -> String {
            var rule = localRule("p", "p.example.com")
            rule.replaceRequestBody = RequestBodySetting(text: text)
            return String(decoding: ConfigFile(rules: [rule]).encoded(), as: UTF8.self)
        }
        let rig = Rig(rules: saved)
        _ = await rig.controller.start()
        // One path whose text changes: the project in force and the one given then read the same.
        func on(_ text: String) async -> Int32 {
            await PXSCLI.run(["on", "--config", "p.json", "--allow-request-body", "--json"],
                             environment: environment(rig, output: Output(), files: ["p.json": project(text)]))
        }
        #expect(await on(atLimit) == 0)
        #expect(await on(atLimit) == 0)
        let before = await rig.controller.status()
        #expect(before.power == .on)

        #expect(await on(over) == CLIExitCode.usage.rawValue)
        let after = await rig.controller.status()
        #expect(after.power == .on)
        #expect(after.engine == before.engine)
        #expect(after.projectRules?.rules.first?.replaceRequestBody?.text?.utf8.count == 3)
    }

    /// A forced answer sends nothing to the target and gets nothing back from
    /// it: no Host or Origin is sent, and no target header or cookie is there
    /// to take out. The rule's own response cookie and header still go on the
    /// engine's answer. The same rule without the forced status does all of it.
    @Test func theAddressTestShowsOnlyWhatTheAnswerItGivesDoes() async throws {
        func answering(_ id: String, _ host: String, forced: Bool) -> Rule {
            var rule = localRule(id, host)
            rule.keepHost = true
            rule.rewriteOrigin = true
            rule.responseHeaders = [ResponseHeader(name: "X-R", value: "1")]
            rule.dropResponseHeaders = ["Content-Type", "Cache-Control"]
            rule.responseCookies = ["beta=1; Path=/"]
            rule.dropResponseCookies = ["old"]
            if forced {
                rule.forcedStatus = 503
                rule.forcedBody = "{}"
            }
            return rule
        }
        let rig = Rig(rules: [answering("f", "forced.example.com", forced: true), answering("n", "plain.example.com", forced: false)])
        _ = await rig.controller.start()
        func run(_ arguments: [String]) async throws -> (json: JSONValue, text: String) {
            let json = Output(), text = Output()
            #expect(await PXSCLI.run(arguments + ["--json"], environment: environment(rig, output: json)) == 0)
            #expect(await PXSCLI.run(arguments, environment: environment(rig, output: text)) == 0)
            return (try decoded(json), text.out.get.joined(separator: "\n"))
        }

        let forced = try await run(["test", "https://forced.example.com/x", "--method", "POST"])
        let answer = try #require(forced.json["answer"])
        #expect(answer["sentMethod"] == .null)
        #expect(answer["hostHeader"] == .null)
        #expect(answer["rewritesOrigin"] == .bool(false))
        #expect(answer["dropResponseHeaderNames"] == .array([]))
        #expect(answer["dropResponseCookieNames"] == .array([]))
        #expect(answer["responseCookieNames"] == .array([.string("beta")]))
        #expect(answer["responseHeaderNames"] == .array([.string("X-R")]))
        for phrase in ["keeps Host", "rewrites Origin", "drops response headers", "drops response cookies"] {
            #expect(!forced.text.contains(phrase), "\(phrase)")
        }
        #expect(forced.text.contains("response cookies beta"))
        #expect(forced.text.contains("response headers X-R"))

        let sent = try await run(["test", "https://plain.example.com/x", "--method", "POST"])
        let sentAnswer = try #require(sent.json["answer"])
        #expect(sentAnswer["sentMethod"] == .string("POST"))
        #expect(sentAnswer["hostHeader"] == .string("original"))
        #expect(sentAnswer["rewritesOrigin"] == .bool(true))
        #expect(sentAnswer["dropResponseHeaderNames"] == .array([.string("Content-Type"), .string("Cache-Control")]))
        #expect(sentAnswer["dropResponseCookieNames"] == .array([.string("old")]))
        for phrase in ["keeps Host", "rewrites Origin", "drops response headers Content-Type, Cache-Control", "drops response cookies old"] {
            #expect(sent.text.contains(phrase), "\(phrase)")
        }
    }

    /// A preflight that reaches the target from some page sends OPTIONS; one
    /// the engine or a forced status answers from every page sends nothing.
    @Test(arguments: [false, true])
    func theAddressTestNamesTheMethodThatLeaves(forced: Bool) async throws {
        var rule = localRule("c", "app.example.com")
        rule.cors = true
        if forced { rule.forcedStatus = 503 }
        let rig = Rig(rules: [rule])
        _ = await rig.controller.start()
        let output = Output()
        #expect(await PXSCLI.run(["test", "https://app.example.com/", "--method", "POST", "--preflight", "--json"],
                                 environment: environment(rig, output: output)) == 0)
        let answer = try #require(try decoded(output)["answer"])
        #expect(answer["sentMethod"] == (forced ? .null : .string("OPTIONS")))
    }
}

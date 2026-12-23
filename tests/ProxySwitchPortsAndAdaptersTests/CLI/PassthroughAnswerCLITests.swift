import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication
@testable import ProxySwitchCLI

/// Delay, forced status and its body on a passthrough rule through pxs.
extension CLIRunTests {
    @Test func aPassthroughRuleTakesADirectAnswerAndADelayAndRoundTrips() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        #expect(await PXSCLI.run(["map", "api.example.com", "passthrough", "--name", "api", "--delay", "1500", "--status", "503",
                                  "--response-body", "down", "--cors"], environment: environment(rig, output: Output())) == 0)
        let saved = try savedRule(rig)
        #expect(saved.target == .passthrough)
        #expect(saved.delayMilliseconds == 1500 && saved.forcedStatus == 503 && saved.forcedBody == "down" && saved.cors)

        let listed = Output()
        #expect(await PXSCLI.run(["rules", "list"], environment: environment(rig, output: listed)) == 0)
        #expect(listed.out.get.joined() == "1. api.example.com → passthrough (on) [api] · cors · waits 1500ms"
            + " · answers 503 without the target · with a set body of 4 bytes · no hits yet")

        let exported = Output()
        #expect(await PXSCLI.run(["export"], environment: environment(rig, output: exported)) == 0)
        let other = Rig()
        _ = await other.controller.start()
        let files = ["rules.json": exported.out.get.joined(separator: "\n")]
        #expect(await PXSCLI.run(["import", "rules.json", "--yes"], environment: environment(other, output: Output(), files: files)) == 0)
        var imported = try savedRule(other)
        imported.id = saved.id
        imported.source = saved.source
        #expect(imported == saved)
    }

    @Test(arguments: [
        ["map", "app.example.com", "passthrough", "--cors"],
        ["map", "app.example.com", "passthrough", "--cors", "--delay", "100"],
        ["map", "app.example.com", "passthrough", "--status", "503", "--cache-off"],
        ["map", "app.example.com", "passthrough", "--status", "503", "--keep-addresses"],
    ])
    func whatAPassthroughRuleStillRefuses(_ arguments: [String]) async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        #expect(await PXSCLI.run(arguments, environment: environment(rig, output: Output())) == 40)
        #expect(await rig.controller.status().rules.isEmpty)
    }

    /// A command a passthrough rule refuses, what the refusal says, and the
    /// command after doing what it says. `before`: the rule there already.
    struct Refusal: Sendable, CustomTestStringConvertible {
        var before: [String]?
        let given: [String]
        let says: [String]
        var not: [String] = []
        let mended: [String]
        var testDescription: String { given.joined(separator: " ") }
    }

    static let refusals: [Refusal] = {
        let map = ["map", "app.example.com", "passthrough", "--name", "app"], set = ["rules", "set", "app"]
        let local = ["map", "app.example.com", "3000", "--name", "app"]
        return [
            Refusal(given: map + ["--cors"], says: ["--status CODE"], mended: map + ["--cors", "--status", "503"]),
            Refusal(given: map + ["--cors", "--delay", "100"], says: ["leave out --cors"], mended: map + ["--delay", "100"]),
            Refusal(given: map + ["--status", "503", "--cache-off"], says: ["leave out --cache-off"], not: ["--cors", "--keep-addresses", "--status CODE"],
                    mended: map + ["--status", "503"]),
            Refusal(given: map + ["--status", "503", "--keep-addresses"], says: ["leave out --keep-addresses"], not: ["--cors", "--cache-off", "--status CODE"],
                    mended: map + ["--status", "503"]),
            Refusal(given: map + ["--cors", "--cache-off", "--keep-addresses"], says: ["--status CODE", "leave out --cache-off", "leave out --keep-addresses"],
                    mended: map + ["--cors", "--status", "503"]),
            // A replaced body cannot stand beside a status, so that is no way out.
            Refusal(given: map + ["--cors", "--replace-response-body", "x"], says: ["leave out --cors"], not: ["--status CODE"],
                    mended: map + ["--replace-response-body", "x"]),
            Refusal(before: map + ["--delay", "100"], given: set + ["--cors"], says: ["--status CODE"], mended: set + ["--cors", "--status", "503"]),
            Refusal(before: map + ["--delay", "100"], given: set + ["--cache-off", "--delay", "200"], says: ["leave out --cache-off"], mended: set + ["--delay", "200"]),
            Refusal(before: map + ["--status", "503", "--cors"], given: set + ["--no-status"], says: ["add --no-cors"], mended: set + ["--no-status", "--no-cors"]),
            Refusal(before: map + ["--status", "503", "--cors"], given: set + ["--no-status", "--cors"], says: ["--no-cors instead of --cors"], not: ["add --no-cors"],
                    mended: set + ["--no-status", "--no-cors"]),
            // The options were the other target's: leaving them out of this command does not take them off.
            Refusal(before: local + ["--cors", "--cache-off", "--keep-addresses"], given: set + ["--target", "passthrough"],
                    says: ["add --no-cors", "add --no-cache-off", "add --no-keep-addresses"],
                    mended: set + ["--target", "passthrough", "--no-cors", "--no-cache-off", "--no-keep-addresses"]),
            Refusal(before: local + ["--cors", "--cache-off"], given: set + ["--target", "passthrough", "--cors", "--cache-off"],
                    says: ["--status CODE", "--no-cache-off instead of --cache-off"],
                    mended: set + ["--target", "passthrough", "--cors", "--status", "503", "--no-cache-off"]),
        ]
    }()

    @Test(arguments: refusals)
    func aRefusedPassthroughOptionSaysWhatToGiveInstead(_ refusal: Refusal) async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        if let before = refusal.before { #expect(await PXSCLI.run(before, environment: environment(rig, output: Output())) == 0) }
        let saved = await rig.controller.status().rules

        let refused = Output()
        #expect(await PXSCLI.run(refusal.given, environment: environment(rig, output: refused)) == 40)
        let said = refused.err.get.joined(separator: "\n")
        for words in refusal.says { #expect(said.contains(words), "\(words) in: \(said)") }
        for words in refusal.not { #expect(!said.contains(words), "\(words) in: \(said)") }
        #expect(said.contains("responseOptionsOnPassthrough"))
        #expect(await rig.controller.status().rules == saved)
        let json = Output()
        #expect(await PXSCLI.run(refusal.given + ["--json"], environment: environment(rig, output: json)) == 40)
        #expect(try decoded(json)["error"]?["kind"] == .string("invalidRule"))

        let mended = Output()
        #expect(await PXSCLI.run(refusal.mended, environment: environment(rig, output: mended)) == 0, "\(mended.err.get)")
        #expect(try savedRule(rig).target == .passthrough)
    }

    /// The preflight the proxy answers at once waits for nothing; the answers from anywhere else do.
    @Test func thePreflightTextPutsTheDelayOnThePageThatWaits() async throws {
        var forced = localRule("f", "forced.example.com")
        (forced.target, forced.forcedStatus, forced.cors, forced.delayMilliseconds) = (.passthrough, 503, true, 2000)
        var sent = localRule("s", "sent.example.com", port: 3000)
        (sent.cors, sent.delayMilliseconds) = (true, 2000)
        var closed = localRule("c", "closed.example.com")
        (closed.target, closed.forcedStatus, closed.delayMilliseconds) = (.passthrough, 503, 2000)
        let rig = Rig(rules: [forced, sent, closed])
        _ = await rig.controller.start()
        func lines(_ host: String) async -> [String] {
            let output = Output()
            #expect(await PXSCLI.run(["test", "https://\(host).example.com/x", "--method", "PUT", "--preflight"], environment: environment(rig, output: output)) == 0)
            return output.out.get.joined(separator: "\n").components(separatedBy: "\n")
        }
        for host in ["forced", "sent"] {
            let text = await lines(host)
            let waiting = text.filter { $0.contains("2000ms") }
            #expect(waiting.count == 1 && waiting[0].contains("from a page anywhere else"), "\(text)")
            #expect(text.contains { $0.contains("answered 204") && !$0.contains("waits") }, "\(text)")
        }
        // Without CORS every page gets the same answer, after the same wait.
        #expect(await lines("closed").contains { $0.contains("adds:") && $0.contains("waits 2000ms") })

        // The keys of --json stay as they were.
        let json = Output()
        #expect(await PXSCLI.run(["test", "https://forced.example.com/x", "--method", "PUT", "--preflight", "--json"], environment: environment(rig, output: json)) == 0)
        #expect(try decoded(json)["answer"]?["delayMilliseconds"] == .int(2000))
    }

    @Test func takingTheStatusOffARuleWithCORSSaysToTakeCORSOffToo() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        #expect(await PXSCLI.run(["map", "app.example.com", "3000", "--name", "app", "--status", "503", "--cors"],
                                 environment: environment(rig, output: Output())) == 0)
        #expect(await PXSCLI.run(["rules", "set", "app", "--target", "passthrough"], environment: environment(rig, output: Output())) == 0)
        #expect(try savedRule(rig).target == .passthrough && savedRule(rig).cors)

        let refused = Output()
        #expect(await PXSCLI.run(["rules", "set", "app", "--no-status"], environment: environment(rig, output: refused)) == 40)
        #expect(refused.err.get.joined().contains("--no-cors"))
        #expect(try savedRule(rig).forcedStatus == 503)

        #expect(await PXSCLI.run(["rules", "set", "app", "--no-status", "--no-cors"], environment: environment(rig, output: Output())) == 0)
        #expect(try savedRule(rig).forcedStatus == nil && !savedRule(rig).cors)
        for phrase in ["--cors needs --status", "add --no-cors"] { #expect(CLIParser.usage.contains(phrase), "\(phrase)") }
    }

    @Test func theAddressTestDoesNotSayADirectAnswerGoesToTheRealServer() async throws {
        var forced = localRule("f", "forced.example.com")
        forced.target = .passthrough
        forced.forcedStatus = 503
        forced.forcedBody = "down"
        forced.cors = true
        var held = localRule("d", "held.example.com")
        held.target = .passthrough
        held.delayMilliseconds = 250
        held.responseHeaders = [ResponseHeader(name: "X-R", value: "1")]
        let rig = Rig(rules: [forced, held])
        _ = await rig.controller.start()
        func run(_ arguments: [String]) async throws -> (json: JSONValue, text: String) {
            let json = Output(), text = Output()
            #expect(await PXSCLI.run(arguments + ["--json"], environment: environment(rig, output: json)) == 0)
            #expect(await PXSCLI.run(arguments, environment: environment(rig, output: text)) == 0)
            return (try decoded(json), text.out.get.joined(separator: "\n"))
        }

        let direct = try await run(["test", "https://forced.example.com/x"])
        #expect(direct.json["routed"] == .bool(true))
        #expect(direct.json["sentTo"] == .null)
        #expect(direct.json["answer"]?["kind"] == .string("passthrough"))
        #expect(direct.json["answer"]?["forcedStatus"] == .int(503))
        #expect(direct.json["answer"]?["forcedBodyBytes"] == .int(4))
        #expect(direct.json["answer"]?["cors"] == .bool(true))
        #expect(direct.text.contains("answered 503 with a set body of 4 bytes by the proxy"))
        #expect(!direct.text.contains("goes to"))

        let preflight = try await run(["test", "https://forced.example.com/x", "--method", "PUT", "--preflight"])
        #expect(preflight.json["answer"]?["preflight"]?["ruleHostPage"]?["by"] == .string("proxy"))
        #expect(preflight.json["answer"]?["preflight"]?["otherPage"]?["by"] == .string("forced"))
        #expect(!preflight.text.contains("goes to"))

        let delayed = try await run(["test", "https://held.example.com/x"])
        #expect(delayed.json["sentTo"] == .string("https://held.example.com/x"))
        #expect(delayed.json["answer"]?["delayMilliseconds"] == .int(250))
        #expect(delayed.json["answer"]?["forcedStatus"] == .null)
        #expect(delayed.text.contains("goes to its own host: https://held.example.com/x"))
        #expect(delayed.text.contains("waits 250ms"))
        // A rule's response headers go on the real server's answer too.
        #expect(delayed.json["answer"]?["responseHeaderNames"] == .array([.string("X-R")]))
        #expect(delayed.text.contains("response headers X-R"))
    }

    // As for another server's rule: a set body needs --allow-body, headers --allow-headers.
    @Test(arguments: [(["--allow-body", "--allow-headers"], Int32(0)), (["--allow-body"], Int32(0)), ([], Int32(0))].indices)
    func aProjectPassthroughRuleNeedsTheSameAllowances(_ index: Int) async throws {
        var stood = localRule("p1", "app.example.com", port: 3000)
        stood.target = .passthrough
        stood.forcedStatus = 503
        stood.forcedBody = "down"
        stood.responseHeaders = [ResponseHeader(name: "X-A", value: "1")]
        let files = ["stood.json": String(decoding: ConfigFile(rules: [stood]).encoded(), as: UTF8.self)]
        let flags = [["--allow-body", "--allow-headers"], ["--allow-body"], []][index]
        let rig = Rig()
        _ = await rig.controller.start()
        let code = await PXSCLI.run(["on", "--config", "stood.json"] + flags, environment: environment(rig, output: Output(), files: files))
        #expect((code == 0) == (index == 0))
    }
}

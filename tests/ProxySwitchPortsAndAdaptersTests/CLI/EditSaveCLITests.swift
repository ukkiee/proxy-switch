import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication
@testable import ProxySwitchCLI

extension CLIRunTests {
    /// The panel opened rule r as GET /a and is saving it as POST /b. Before
    /// the save reaches the Controller, pxs changes or deletes r and copies d
    /// onto POST /b. The save is refused either way and the list stays as pxs left it.
    @Test(arguments: [false, true])
    func anEditIsJudgedAgainstTheRulesAtItsSave(_ deleted: Bool) async throws {
        var opened = localRule("r", "app.example.com/a")
        opened.methods = [.GET]
        var donor = localRule("d", "app.example.com/d", port: 4000)
        donor.methods = [.POST]
        let rig = Rig(rules: [opened, donor])
        _ = await rig.controller.start()
        var edited = opened
        edited.methods = [.POST]
        edited.match = .pattern("app.example.com/b", stripPath: false)

        let meanwhile = deleted ? ["unmap", "r"] : ["rules", "set", "r", "--method", "POST"]
        try #require(await PXSCLI.run(meanwhile, environment: environment(rig, output: Output())) == 0)
        try #require(await PXSCLI.run(["rules", "copy", "d", "app.example.com/b"], environment: environment(rig, output: Output())) == 0)
        let before = try storedRules(rig)

        // The method set meanwhile is told first; the save over it is still judged.
        let told = await rig.controller.replace(id: "r", with: edited, opened: opened)
        guard case .failure(let first) = told else {
            Issue.record("the edit was saved")
            return
        }
        #expect((first.staleEdit == nil) == deleted)
        let result = await rig.controller.replace(id: "r", with: edited, opened: opened, told: first.staleEdit?.now)
        guard case .failure(let error) = result else {
            Issue.record("the edit was saved")
            return
        }
        if deleted {
            #expect(error.kind == .notFound)
        } else {
            #expect(error.kind == .ruleConflict)
            #expect(error.matchClash != nil)
        }
        #expect(try storedRules(rig) == before)
    }

    /// An edit that keeps the methods it was opened with, on a rule pxs did
    /// not touch, is not judged, as before.
    @Test func anEditKeepingTheOpenedMethodsIsSaved() async throws {
        var opened = localRule("r", "app.example.com/a")
        opened.methods = [.GET]
        var other = localRule("o", "app.example.com/a", port: 4000)
        other.methods = [.GET]
        let rig = Rig(rules: [opened, other])
        _ = await rig.controller.start()
        var noted = opened
        noted.note = "kept"
        #expect(try await rig.controller.replace(id: "r", with: noted, opened: opened).get().note == "kept")
    }

    /// A regex rule matches cdn.example.com, but the hosts it sends through
    /// the PAC file decide whether the request reaches the proxy: outside
    /// them nothing in the answer happens, so it names no response effect.
    @Test(arguments: [false, true])
    func theAddressTestAnswersWithEffectsOnlyForATakenRequest(_ routed: Bool) async throws {
        var rule = Rule(id: "x", match: .regex(#"https://cdn\.example\.com/.*"#, hosts: [routed ? "cdn.example.com" : "static.example.com"], stripPrefix: nil),
                        target: .local(port: 3000))
        rule.responseHeaders = [ResponseHeader(name: "X-R", value: "1")]
        rule.responseCookies = ["beta=1; Path=/"]
        rule.replaceResponseBody = "{}"
        rule.cors = true
        rule.delayMilliseconds = 10
        let rig = Rig(rules: [rule])
        _ = await rig.controller.start()
        let output = Output()
        let code = await PXSCLI.run(["test", "https://cdn.example.com/x", "--json"], environment: environment(rig, output: output))
        // 53: the address test's code for a request that never reaches the proxy.
        #expect(code == (routed ? 0 : 53))
        let json = try decoded(output)
        #expect(json["verdict"] == .string(routed ? "taken" : "notRouted"))
        let answer = try #require(json["answer"])
        #expect(answer["responseHeaderNames"] == .array(routed ? [.string("X-R")] : []))
        #expect(answer["responseCookieNames"] == .array(routed ? [.string("beta")] : []))
        #expect(answer["responseBodyBytes"] == (routed ? .int(2) : .null))
        #expect(answer["cors"] == .bool(routed))
        #expect(answer["delayMilliseconds"] == (routed ? .int(10) : .null))
        // The rule's own settings stay in "rule" either way.
        #expect(json["rule"]?["responseCookieNames"] == .array([.string("beta")]))
    }
}

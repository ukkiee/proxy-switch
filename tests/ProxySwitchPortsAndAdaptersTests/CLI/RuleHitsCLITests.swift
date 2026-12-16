import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication
@testable import ProxySwitchCLI

extension CLIRunTests {
    @Test func rulesListShowsHitsWhileOnAndNoneWhileOff() async throws {
        // A method rule, so the line and the JSON carry its methods and its counts together.
        var a = localRule("a", "a.example.com")
        a.methods = [.POST]
        let rig = Rig(rules: [a, localRule("b", "b.example.com")])
        _ = await rig.controller.start()

        let offJSON = Output()
        #expect(await PXSCLI.run(["rules", "list", "--json"], environment: environment(rig, output: offJSON)) == 0)
        let off = try JSONDecoder().decode(JSONValue.self, from: Data(offJSON.out.get.joined().utf8))
        #expect(off["hitsState"] == .string("off"))
        #expect(off["hits"] == .null)
        let offText = Output()
        #expect(await PXSCLI.run(["rules", "list"], environment: environment(rig, output: offText)) == 0)
        #expect(!offText.out.get.joined().contains("hit"))

        _ = try await rig.controller.turnOn().get()
        let port = try #require(rig.launcher.last?.ready?.port)
        rig.http.ruleHits.with { $0[port] = ["a": RuleHit(count: 12, lastAt: Date(timeIntervalSince1970: 1_800_000_000))] }

        let onJSON = Output()
        #expect(await PXSCLI.run(["rules", "list", "--json"], environment: environment(rig, output: onJSON)) == 0)
        let on = try JSONDecoder().decode(JSONValue.self, from: Data(onJSON.out.get.joined().utf8))
        #expect(on["hitsState"] == .string("counting"))
        #expect(on["hits"]?["a"] == .object(["count": .int(12), "lastAt": .string("2027-01-15T08:00:00Z")]))
        #expect(on["hits"]?["b"] == .object(["count": .int(0), "lastAt": .null]))
        #expect(on["rules"]?.array?.first?["methods"] == .array([.string("POST")]))

        let onText = Output()
        #expect(await PXSCLI.run(["rules", "list"], environment: environment(rig, output: onText)) == 0)
        #expect(onText.out.get.joined() == """
            1. POST a.example.com → localhost:3000 (on) · 12 hits, last 2027-01-15T08:00:00Z
            2. b.example.com → localhost:3000 (on) · no hits yet
            """)
    }

    @Test func countsThatDidNotReadAreNeitherOffNorZero() {
        let (state, hits) = ControlService.hitsJSON(.failure(ControlError(.engineFailed, "x")), rules: [localRule("a", "a.example.com")])
        #expect(state == "unreadable")
        #expect(hits == .null)
    }
}

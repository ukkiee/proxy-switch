import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchApplication

/// The panel's own edits: `add` and `replace`.
@Suite struct PanelEditTests {
    func appRule(_ id: String, _ pattern: String, port: Int) -> Rule {
        Rule(id: id, source: .app, match: .pattern(pattern, stripPath: false), target: .local(port: port))
    }

    @Test func addSavesTheRuleAsWrittenAndLeavesRoutingOff() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let rule = appRule("r-a", "app.example.com", port: 3000)
        #expect(try await rig.controller.add(rule).get() == rule)
        let status = await rig.controller.status()
        #expect(status.power == .off)
        #expect(rig.launcher.last == nil)
        #expect(try ConfigFile.parse(try rig.fs.read(rig.paths.settings)).rules == [rule])
    }

    @Test func addRefusesARuleThatFailsTheChecks() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let first = appRule("r-a", "app.example.com", port: 3000)
        _ = try await rig.controller.add(first).get()
        let result = await rig.controller.add(appRule("r-a", "other.example.com", port: 70000))
        guard case .failure(let error) = result else { Issue.record("added"); return }
        #expect(error.kind == .invalidRule)
        #expect(await rig.controller.status().rules == [first])
    }

    @Test func replaceChangesTheMatchInPlace() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let first = appRule("r-a", "app.example.com", port: 3000)
        let second = appRule("r-b", "api.example.com", port: 4000)
        _ = try await rig.controller.add(first).get()
        _ = try await rig.controller.add(second).get()
        let changed = appRule("r-a", "web.example.com/app", port: 3001)
        _ = try await rig.controller.replace(id: "r-a", with: changed).get()
        #expect(await rig.controller.status().rules == [changed, second])

        let missing = await rig.controller.replace(id: "r-zz", with: changed)
        guard case .failure(let error) = missing else { Issue.record("replaced"); return }
        #expect(error.kind == .notFound)
    }

    @Test func anAddWhileOnReachesTheEngine() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        _ = try await rig.controller.map(mapRequest("app.example.com", "3000")).get()
        let added = appRule("r-new", "app.example.com/admin", port: 3002)
        _ = try await rig.controller.add(added).get()
        #expect(await rig.controller.status().power == .on)
        #expect(try ConfigFile.parse(try rig.fs.read(rig.paths.engineRules)).rules.contains(added))
    }
}

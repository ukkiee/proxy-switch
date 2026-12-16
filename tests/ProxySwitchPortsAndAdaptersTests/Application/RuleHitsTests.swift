import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchApplication

/// Requests per rule over one on period, across the engines a rule change starts.
@Suite struct RuleHitsTests {
    private let earlier = Date(timeIntervalSince1970: 1_000)
    private let later = Date(timeIntervalSince1970: 2_000)

    private func counts(_ rig: Rig) async throws -> [String: RuleHit] {
        guard case .counting(let hits) = try await rig.controller.ruleHits().get() else {
            Issue.record("not counting")
            return [:]
        }
        return hits
    }

    private func enginePort(_ rig: Rig) throws -> Int {
        try #require(rig.launcher.last?.ready?.port)
    }

    @Test func offIsItsOwnAnswerApartFromNoRequests() async throws {
        let rig = Rig(rules: [localRule("a", "a.example.com")])
        _ = await rig.controller.start()
        #expect(try await rig.controller.ruleHits().get() == .off)
        _ = try await rig.controller.turnOn().get()
        #expect(try await rig.controller.ruleHits().get() == .counting([:]))
    }

    @Test func aNewEngineForNewHostsKeepsTheCountsAndAddsItsOwn() async throws {
        let rig = Rig(rules: [localRule("a", "a.example.com")])
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn().get()
        let first = try enginePort(rig)
        rig.http.ruleHits.with { $0[first] = ["a": RuleHit(count: 3, lastAt: later)] }

        let (added, _, _) = try await rig.controller.map(mapRequest("b.example.com", "4000")).get()
        let second = try enginePort(rig)
        #expect(second != first)
        #expect(rig.launcher.launched.get.first { $0.ready?.port == first }?.process.hasEnded == true)
        rig.http.ruleHits.with { $0[second] = ["a": RuleHit(count: 2, lastAt: earlier), added.id: RuleHit(count: 1, lastAt: earlier)] }

        #expect(try await counts(rig) == ["a": RuleHit(count: 5, lastAt: later), added.id: RuleHit(count: 1, lastAt: earlier)])
    }

    @Test func onWithNothingRoutedKeepsTheCounts() async throws {
        let rig = Rig(rules: [localRule("a", "a.example.com")])
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn().get()
        let port = try enginePort(rig)
        rig.http.ruleHits.with { $0[port] = ["a": RuleHit(count: 3, lastAt: later)] }

        _ = try await rig.controller.setEnabled("a", false).get()
        #expect(await rig.controller.status().engine == nil)
        #expect(await rig.controller.status().power == .on)
        #expect(try await counts(rig) == ["a": RuleHit(count: 3, lastAt: later)])
    }

    @Test func turningOffDropsTheCounts() async throws {
        let rig = Rig(rules: [localRule("a", "a.example.com"), localRule("b", "b.example.com", enabled: false)])
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn().get()
        let port = try enginePort(rig)
        rig.http.ruleHits.with { $0[port] = ["a": RuleHit(count: 3, lastAt: later)] }
        // A rule change carries the first engine's count into the Controller.
        _ = try await rig.controller.setEnabled("b", true).get()
        #expect(try await counts(rig)["a"]?.count == 3)

        _ = try await rig.controller.turnOff().get()
        #expect(try await rig.controller.ruleHits().get() == .off)
        _ = try await rig.controller.turnOn().get()
        #expect(try await rig.controller.ruleHits().get() == .counting([:]))
    }

    @Test func aDeletedRulesCountIsDropped() async throws {
        let rig = Rig(rules: [localRule("a", "a.example.com"), localRule("b", "b.example.com")])
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn().get()
        let first = try enginePort(rig)
        rig.http.ruleHits.with { $0[first] = ["a": RuleHit(count: 3, lastAt: later), "b": RuleHit(count: 2, lastAt: later)] }

        _ = try await rig.controller.unmap("b").get()
        #expect(try enginePort(rig) != first)
        #expect(try await counts(rig) == ["a": RuleHit(count: 3, lastAt: later)])
        #expect(await rig.controller.ruleHitsCarried.keys.sorted() == ["a"])
    }

}

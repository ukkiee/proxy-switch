import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication

/// The review's orders of events (findings 1, 2, 4, 5, 10, 11), through the
/// Controller over fakes.
@Suite struct ReviewOrderTests {
    func waitFor(_ rig: Rig, _ power: PowerState) async throws -> ControllerStatus {
        var status = await rig.controller.status()
        for _ in 0..<400 where status.power != power {
            try await Task.sleep(for: .milliseconds(5))
            status = await rig.controller.status()
        }
        return status
    }

    @Test func aRequestBeforeStartWaitsForTheSettingsAndTheLeftoverRestore() async throws {
        let rig = Rig(rules: [localRule("old", "old.example.com")])
        let early = Task { await rig.controller.map(mapRequest("new.example.com", "3000")) }
        try await Task.sleep(for: .milliseconds(50))
        _ = await rig.controller.start()
        _ = try await early.value.get()
        let status = await rig.controller.status()
        #expect(status.rules.map(\.id) == ["old", "id-1"])
        #expect(status.power == .on)
        let ready = try #require(rig.launcher.last?.ready)
        #expect(rig.pacURLsInSystem == [ready.pacURL])
    }

    @Test func noChangeIsTakenAfterShutdown() async throws {
        let rig = Rig(rules: [localRule("a", "a.example.com")])
        _ = await rig.controller.start()
        _ = await rig.controller.shutdown()
        let result = await rig.controller.turnOn()
        guard case .failure(let error) = result else { Issue.record("turned on after shutdown"); return }
        #expect(error.kind.rawValue == "shuttingDown")
        #expect(rig.pacURLsInSystem.isEmpty)
        #expect(rig.launcher.count == 0)
    }

    @Test func shutdownLeavesAnotherRunsPACURL() async throws {
        let first = Rig(rules: [localRule("a", "a.example.com")])
        _ = await first.controller.start()
        _ = try await first.controller.turnOn().get()
        let second = Controller(environment: ControllerEnvironment(
            paths: first.paths, fileSystem: first.fs, commands: first.network, launcher: first.launcher, engineExecutable: "/fake/pxs",
            http: first.http, clock: first.clock, trust: FakeTrust(answer: .trustedForSSL), watcher: nil, parentPID: 2))
        _ = await second.start()
        _ = try await second.turnOn().get()
        let secondURL = try #require(first.launcher.last?.ready?.pacURL)
        _ = await first.controller.shutdown()
        #expect(first.pacURLsInSystem == [secondURL])
        #expect(await second.status().power == .on)
    }

    @Test func anEngineDeathThatLeavesAServiceSaysSo() async throws {
        let rig = Rig(rules: [localRule("a", "a.example.com")])
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn().get()
        rig.network.failing.with { $0 = ["-setautoproxystate Wi-Fi"] }
        try #require(rig.launcher.last?.process).finish(.exited(1))
        let status = try await waitFor(rig, .problem)
        #expect(status.problem?.kind == .engineExited)
        #expect(rig.pacURLsInSystem.count == 1)
        #expect(status.problem?.message.contains("could not be put back") == true)
        #expect(status.problem?.restore?.remaining == ["Wi-Fi"])
        #expect(status.problem?.restore?.restored.contains("Wi-Fi") == false)
    }

    @Test func aLeftoverNoticeNamesOnlyWhatWasPutBack() async throws {
        let crashed = Rig(rules: [localRule("a", "a.example.com")])
        _ = await crashed.controller.start()
        _ = try await crashed.controller.turnOn().get()
        crashed.network.failing.with { $0 = ["-setautoproxystate Wi-Fi"] }
        let next = Controller(environment: ControllerEnvironment(
            paths: crashed.paths, fileSystem: crashed.fs, commands: crashed.network, launcher: FakeLauncher(), engineExecutable: "/x",
            http: crashed.http, clock: crashed.clock, trust: FakeTrust(answer: .trustedForSSL), watcher: nil, parentPID: 1))
        let status = await next.start()
        let notice = try #require(status.notices.first { $0.kind == .leftoverRestored })
        #expect(!notice.services.contains("Wi-Fi"))
        #expect(notice.services.contains("Corp PAC"))
        #expect(notice.remaining == ["Wi-Fi"])
        #expect(status.power == .problem)
        #expect(status.problem?.restore?.remaining == ["Wi-Fi"])
    }

    @Test func aChangeAlreadyWaitingWhenShutdownBeginsIsRefused() async throws {
        let rig = Rig(rules: [localRule("a", "a.example.com")])
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn().get()
        async let stopped = rig.controller.shutdown()
        async let late = rig.controller.map(mapRequest("b.example.com", "4000"))
        let (summary, result) = await (stopped, late)
        #expect(summary.isComplete)
        if case .failure(let error) = result { #expect(error.kind == .shuttingDown) } else { #expect(rig.pacURLsInSystem.isEmpty) }
        #expect(rig.pacURLsInSystem.isEmpty)
        #expect(await rig.controller.status().power == .off)
    }

    @Test func restoreThroughTheOwnerFailsWhenTheServiceListDoesNotRead() async throws {
        let rig = Rig(rules: [localRule("a", "a.example.com")])
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn().get()
        rig.network.failing.with { $0 = ["-listallnetworkservices"] }
        let response = await ControlService(controller: rig.controller).handle(ControlRequest(command: "restore"))
        guard case .failure(let error) = response else { Issue.record("restore answered ok: \(response)"); return }
        #expect(error.kind.rawValue == "restoreIncomplete")
    }

    @Test func restoreThroughTheOwnerFailsWhenOneServiceStays() async throws {
        let rig = Rig(rules: [localRule("a", "a.example.com")])
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn().get()
        rig.network.failing.with { $0 = ["-setautoproxystate Wi-Fi"] }
        let response = await ControlService(controller: rig.controller).handle(ControlRequest(command: "restore"))
        guard case .failure(let error) = response else { Issue.record("restore answered ok: \(response)"); return }
        #expect(error.kind.rawValue == "restoreIncomplete")
        #expect(error.detail?["remaining"] == .array([.string("Wi-Fi")]))
    }

    @Test func aRecheckKeepsAValueTheUserSetAndOffLeavesIt() async throws {
        let rig = Rig(rules: [localRule("a", "a.example.com")])
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn().get()
        let mine = AutoProxy(url: "http://user.example/mine.pac", enabled: true)
        rig.network.set("Wi-Fi", mine)
        let status = await rig.controller.recheck()
        #expect(status.power == .on)
        #expect(rig.network.value("Wi-Fi") == mine)
        _ = await rig.controller.shutdown()
        #expect(rig.network.value("Wi-Fi") == mine)
    }

    @Test func aRestoreRetryFinishesAServiceLeftHalfway() async throws {
        let rig = Rig(rules: [localRule("a", "a.example.com")])
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn().get()
        rig.network.failing.with { $0 = ["-setautoproxystate VPN B"] }
        _ = await rig.controller.turnOff()
        rig.network.failing.with { $0 = [] }
        _ = await rig.controller.restore()
        #expect(rig.network.value("VPN B") == AutoProxy(url: "http://old.example/p.pac", enabled: false))
    }

    @Test func anEngineDeathEndsTheProjectRules() async throws {
        let rig = Rig(rules: [localRule("a", "a.example.com")])
        _ = await rig.controller.start()
        let project = ProjectRules(path: "/repo/pxs.json", rules: [localRule("p", "p.example.com", port: 5173)])
        _ = try await rig.controller.turnOn(project: project).get()
        try #require(rig.launcher.last?.process).finish(.exited(1))
        _ = try await waitFor(rig, .problem)
        #expect(await rig.controller.status().projectRules == nil)
        let status = try await rig.controller.turnOn().get()
        #expect(status.projectRules == nil)
        #expect(status.engine?.hosts == ["a.example.com"])
    }

    @Test func aNewEngineForChangedRulesShowsTurningOnUntilItsReachCheck() async throws {
        let rig = Rig(rules: [localRule("a", "a.example.com")])
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn().get()
        let updates = await rig.controller.updates()
        rig.http.reachable.with { $0 = false }
        _ = await rig.controller.map(mapRequest("b.example.com", "4000"))
        var seen: [ControllerStatus] = []
        for await status in updates {
            seen.append(status)
            if status.power == .problem { break }
        }
        #expect(seen.first?.power == .on)
        #expect(seen.contains { $0.power == .turningOn })
        // While on, the count is the confirmed engine's: the old rule only.
        for status in seen where status.power == .on { #expect(status.engine?.ruleIDs == ["a"]) }
        #expect(seen.last?.rules.count == 2)
    }

    @Test func aCertificateChangeTurnsOffAndHoldsRoutingOffUntilItEnds() async throws {
        let rig = Rig(rules: [localRule("a", "a.example.com")])
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn().get()
        let summary = try await rig.controller.beginCertificateChange().get()
        #expect(summary.isComplete)
        #expect(rig.pacURLsInSystem.isEmpty)
        #expect(rig.launcher.last?.process.hasEnded == true)
        guard case .failure(let error) = await rig.controller.turnOn() else { Issue.record("turned on during the change"); return }
        #expect(error.kind == .certificateChanging)
        guard case .failure = await rig.controller.map(mapRequest("b.example.com", "4000")) else { Issue.record("map turned on"); return }
        #expect(rig.launcher.count == 1)
        await rig.controller.endCertificateChange()
        #expect(try await rig.controller.turnOn().get().power == .on)
    }

    @Test func aCertificateChangeDoesNotStartWhileASettingStays() async throws {
        let rig = Rig(rules: [localRule("a", "a.example.com")])
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn().get()
        rig.network.failing.with { $0 = ["-setautoproxystate Wi-Fi"] }
        guard case .failure(let error) = await rig.controller.beginCertificateChange() else { Issue.record("went ahead"); return }
        #expect(error.kind == .restoreIncomplete)
        rig.network.failing.with { $0 = [] }
        // Not held: the person can turn on again.
        #expect(try await rig.controller.turnOn().get().power == .on)
    }

    @Test func anImportConfirmedAgainstAnOlderRevisionIsNotApplied() async throws {
        let rig = Rig(rules: [localRule("old", "old.example.com", port: 3000)])
        _ = await rig.controller.start()
        let previewedAt = await rig.controller.status().revision
        _ = try await rig.controller.unmap("old").get()
        let incoming = ConfigFile(rules: [localRule("x", "old.example.com", port: 4000), localRule("y", "another.example.com")]).encoded()
        let result = await rig.controller.importRules(incoming, replace: false, apply: true, previewedAt: previewedAt)
        guard case .failure(let error) = result else { Issue.record("applied a stale preview"); return }
        #expect(error.kind == .changedSincePreview)
        #expect(await rig.controller.status().rules.isEmpty)
        let now = await rig.controller.status().revision
        #expect(now != previewedAt)
        _ = try await rig.controller.importRules(incoming, replace: false, apply: true, previewedAt: now).get()
        #expect(await rig.controller.status().rules.map(\.id).count == 2)
    }

    @Test func aSetAsideFileSaysWhereItWentAndWhichRuleWasRefused() async throws {
        let rig = Rig()
        let wide = Rule(id: "wide", match: .pattern("*.localhost", stripPath: false), target: .local(port: 3000))
        rig.fs.files.with { $0[rig.paths.settings] = ConfigFile(rules: [localRule("ok", "ok.example.com"), wide]).encoded() }
        rig.fs.put(rig.paths.settings + ".bad", "an earlier backup")
        let status = await rig.controller.start()
        let issue = try #require(status.configIssue)
        #expect(issue.kind == .setAside)
        #expect(issue.movedTo == rig.paths.settings + ".bad-2")
        #expect(issue.ruleProblems.map(\.id) == ["wide"])
        #expect(issue.rejected.first?.hasPrefix("wide: ") == true)
        #expect(rig.fs.text(rig.paths.settings + ".bad") == "an earlier backup")
        #expect(status.json["configIssue"]?["movedTo"] == .string(rig.paths.settings + ".bad-2"))
    }
}

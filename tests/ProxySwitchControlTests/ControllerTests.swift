import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchControl

@Suite struct ControllerTests {
    @Test func mapTurnsOnAfterTheReachCheck() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let updates = await rig.controller.updates()
        let (rule, outcome, status) = try await rig.controller.map(mapRequest("app.example.com", "3000", name: "agent-1")).get()
        #expect(outcome == .added)
        #expect(rule.source == .cli)
        #expect(status.power == .on)
        let ready = try #require(rig.launcher.last?.ready)
        #expect(rig.pacURLsInSystem == [ready.pacURL])
        #expect(status.engine?.checkedURL == "http://app.example.com" + ready.verifyPath)
        #expect(rig.launcher.last?.arguments.contains("4242") == true)
        #expect(Array(rig.launcher.last?.arguments.suffix(2) ?? []) == ["--proxy-record", rig.paths.systemProxyRecord])
        // The engine runs on its own rules file; the settings file holds the rule.
        let saved = try ConfigFile.parse(try rig.fs.read(rig.paths.settings))
        #expect(saved.rules == [rule])
        #expect(try ConfigFile.parse(try rig.fs.read(rig.paths.engineRules)).rules == [rule])

        var seen: [PowerState] = []
        for await update in updates {
            seen.append(update.power)
            if update.power == .on { break }
        }
        #expect(seen.contains(.turningOn))
    }

    @Test func reachCheckFailureRestoresAndReportsAProblem() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        rig.http.reachable.with { $0 = false }
        let before = rig.network.services.get.map(\.value)
        let result = await rig.controller.map(mapRequest("app.example.com", "3000"))
        guard case .failure(let error) = result else { Issue.record("mapped"); return }
        #expect(error.kind == .reachCheckFailed)
        #expect(CLIExitCode.of(error.kind).rawValue == 42)
        #expect(sameEffect(before, rig.network.services.get.map(\.value)))
        #expect(rig.launcher.last?.process.hasEnded == true)
        let status = await rig.controller.status()
        #expect(status.power == .problem)
        #expect(status.problem?.kind == .reachCheckFailed)
        #expect(status.engine == nil)
    }

    @Test func engineDeathRestoresAndReportsWhy() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let before = rig.network.services.get.map(\.value)
        _ = try await rig.controller.map(mapRequest("app.example.com", "3000")).get()
        let process = try #require(rig.launcher.last?.process)
        process.finish(.exited(EngineExitCode.listenFailed.rawValue))
        var status = await rig.controller.status()
        for _ in 0..<200 where status.power != .problem {
            try await Task.sleep(for: .milliseconds(5))
            status = await rig.controller.status()
        }
        #expect(status.power == .problem)
        #expect(status.problem?.kind == .engineExited)
        #expect(status.problem?.detail?["exit"]?.string == "listenFailed")
        #expect(sameEffect(before, rig.network.services.get.map(\.value)))
    }

    @Test func newHostRestartsTheEngineWithANewPACURL() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        _ = try await rig.controller.map(mapRequest("app.example.com", "3000")).get()
        let first = try #require(rig.launcher.last)
        _ = try await rig.controller.map(mapRequest("api.example.com", "4000")).get()
        let second = try #require(rig.launcher.last)
        #expect(rig.launcher.count == 2)
        #expect(first.process.terminated.get)
        #expect(rig.pacURLsInSystem == [second.ready!.pacURL])
        #expect(await rig.controller.status().power == .on)

        // Same hosts: the running engine reloads in place.
        _ = try await rig.controller.map(mapRequest("app.example.com/admin", "5000")).get()
        #expect(rig.launcher.count == 2)
        #expect(rig.http.reloads == 1)

        // Turning off still puts back the values from before the first start.
        _ = await rig.controller.turnOff()
        #expect(rig.network.value("Corp PAC") == AutoProxy(url: "http://pac.corp.example/proxy.pac", enabled: true))
        #expect(rig.pacURLsInSystem.isEmpty)
    }

    @Test func removingTheLastRuleTurnsOff() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        _ = try await rig.controller.map(mapRequest("app.example.com", "3000", name: "one")).get()
        _ = try await rig.controller.map(mapRequest("api.example.com", "4000", name: "two")).get()
        _ = try await rig.controller.unmap("one").get()
        #expect(await rig.controller.status().power == .on)
        _ = try await rig.controller.unmap("api.example.com").get()
        let status = await rig.controller.status()
        #expect(status.power == .off)
        #expect(status.notices.last?.kind == .turnedOffNoRules)
        #expect(rig.pacURLsInSystem.isEmpty)
        #expect(rig.launcher.last?.process.terminated.get == true)
    }

    @Test func mapWithTheSameNameReplacesThatRule() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let (first, _, _) = try await rig.controller.map(mapRequest("app.example.com", "3000", name: "agent")).get()
        let (second, outcome, status) = try await rig.controller.map(mapRequest("app.example.com", "3001", name: "agent")).get()
        #expect(outcome == .replaced)
        #expect(second.id == first.id)
        #expect(status.rules.map(\.target) == [.local(port: 3001)])
        let (_, again, _) = try await rig.controller.map(mapRequest("app.example.com", "3001", name: "agent")).get()
        #expect(again == .alreadyPresent)
        #expect(await rig.controller.status().rules.count == 1)
    }

    @Test func samePatternWithAnotherTargetConflicts() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        _ = try await rig.controller.map(mapRequest("app.example.com/x", "3000", name: "a")).get()
        let result = await rig.controller.map(mapRequest("APP.example.com/x/", "4000", name: "b"))
        guard case .failure(let error) = result else { Issue.record("mapped"); return }
        #expect(error.kind == .ruleConflict)
        #expect(CLIExitCode.of(error.kind).rawValue == 43)
        #expect(await rig.controller.status().rules.count == 1)
    }

    @Test func nothingToRouteDoesNotTurnOn() async throws {
        let rig = Rig(rules: [Rule(id: "p", match: .pattern("a.example.com", stripPath: false), target: .passthrough)])
        _ = await rig.controller.start()
        let result = await rig.controller.turnOn()
        guard case .failure(let error) = result else { Issue.record("turned on"); return }
        #expect(error.kind == .nothingToRoute)
        #expect(rig.launcher.count == 0)
        #expect(rig.network.writes.isEmpty)
    }

    @Test func onboardingGapStopsTurningOn() async throws {
        let rig = Rig(trust: .inKeychainWithoutSSLTrust, rules: [localRule("a", "a.example.com")])
        _ = await rig.controller.start()
        let result = await rig.controller.turnOn()
        guard case .failure(let error) = result else { Issue.record("turned on"); return }
        #expect(error.kind == .onboardingIncomplete)
        #expect(error.detail?["gaps"] == .array([.string("sslTrustMissing")]))
        #expect(rig.launcher.count == 0)
    }

    @Test func outsideEditIsReadAndABadOneKeepsTheRules() async throws {
        let rig = Rig(rules: [localRule("a", "a.example.com")])
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn().get()
        rig.fs.files.with { $0[rig.paths.settings] = ConfigFile(rules: [localRule("a", "a.example.com"), localRule("b", "b.example.com")]).encoded() }
        rig.watcher.fire()
        var status = await rig.controller.status()
        for _ in 0..<200 where status.rules.count != 2 {
            try await Task.sleep(for: .milliseconds(5))
            status = await rig.controller.status()
        }
        #expect(status.rules.map(\.id) == ["a", "b"])
        #expect(status.engine?.hosts.sorted() == ["a.example.com", "b.example.com"])

        rig.fs.put(rig.paths.settings, "{ not json")
        rig.watcher.fire()
        for _ in 0..<200 where status.configIssue == nil {
            try await Task.sleep(for: .milliseconds(5))
            status = await rig.controller.status()
        }
        #expect(status.configIssue?.kind == .rejectedEdit)
        #expect(status.rules.map(\.id) == ["a", "b"])
        #expect(status.power == .on)
    }

    @Test func startupPutsBackWhatACrashedRunLeft() async throws {
        let crashed = Rig()
        _ = await crashed.controller.start()
        _ = try await crashed.controller.map(mapRequest("app.example.com", "3000")).get()
        // A new owner on the same disk and system, as after a crash.
        let ids = Shared(0)
        let next = Controller(environment: ControllerEnvironment(
            paths: crashed.paths, fileSystem: crashed.fs, commands: crashed.network, launcher: FakeLauncher(), engineExecutable: "/x",
            http: crashed.http, clock: crashed.clock, trust: FakeTrust(answer: .trustedForSSL), watcher: nil, parentPID: 1,
            newID: { "n\(ids.with { $0 += 1; return $0 })" }))
        let status = await next.start()
        #expect(status.notices.first?.kind == .leftoverRestored)
        #expect(crashed.pacURLsInSystem.isEmpty)
        #expect(crashed.network.value("Corp PAC") == AutoProxy(url: "http://pac.corp.example/proxy.pac", enabled: true))
    }

    @Test func projectRulesJoinUntilOff() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let project = ProjectRules(path: "/repo/pxs.json", rules: [localRule("proj", "proj.example.com", port: 5173)])
        let status = try await rig.controller.turnOn(project: project).get()
        #expect(status.engine?.hosts == ["proj.example.com"])
        #expect(status.projectRules == project)
        #expect((try? rig.fs.read(rig.paths.settings)) == nil)
        _ = await rig.controller.turnOff()
        #expect(await rig.controller.status().projectRules == nil)
    }
}

/// Back to how it worked before: the same on/off, and the same URL wherever
/// there was one. A service that had no URL keeps ours, switched off.
func sameEffect(_ before: [AutoProxy], _ after: [AutoProxy]) -> Bool {
    before.count == after.count && zip(before, after).allSatisfy { old, new in
        old.enabled == new.enabled && (old.url == nil || old.url == new.url)
    }
}

@Suite struct HungNetworkSetupTests {
    @Test func hungWriteFailsTurningOnAndPutsBackWhatWasWritten() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let before = rig.network.services.get.map(\.value)
        // Ethernet is written first; Wi-Fi's URL goes in, then switching it on hangs.
        rig.network.hanging.with { $0 = ["-setautoproxystate Wi-Fi on"] }
        let result = await rig.controller.map(mapRequest("app.example.com", "3000"))
        guard case .failure(let error) = result else { Issue.record("mapped"); return }
        #expect(error.kind == .systemProxyTimedOut)
        #expect(CLIExitCode.of(error.kind) == .failure)
        #expect(error.message.contains("networksetup"))
        #expect(sameEffect(before, rig.network.services.get.map(\.value)))
        #expect(rig.pacURLsInSystem.isEmpty)
        // Services after the hung call were never written.
        #expect(!rig.network.writes.contains { $0.count > 1 && $0[1] == "Corp PAC" })
        #expect(rig.launcher.last?.process.hasEnded == true)
        let status = await rig.controller.status()
        #expect(status.power == .problem)
        #expect(status.problem?.kind == .systemProxyFailed)
        #expect(status.problem?.restore?.isComplete == true)
        #expect(status.engine == nil)
    }

    @Test func quittingPutsBackItselfWhenAChangeNeverEnds() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let before = rig.network.services.get.map(\.value)
        _ = try await rig.controller.map(mapRequest("app.example.com", "3000")).get()
        #expect(!rig.pacURLsInSystem.isEmpty)
        rig.network.stalling.with { $0 = ["-setautoproxyurl Ethernet"] }
        let controller = rig.controller
        let stuck = Task { await controller.map(mapRequest("other.example.com", "4000")) }
        for _ in 0..<400 where rig.network.calls.get.filter({ $0.count > 1 && $0[0] == "-setautoproxyurl" && $0[1] == "Ethernet" }).count < 2 {
            try await Task.sleep(for: .milliseconds(5))
        }
        let summary = await controller.shutdown(within: ControlConstants.quitWait)
        // The stuck write to Ethernet may still land, so Ethernet stays recorded and remaining.
        #expect(summary.outcome == .incomplete)
        #expect(summary.remaining == ["Ethernet"])
        #expect(rig.pacURLsInSystem.isEmpty)
        #expect(sameEffect(before, rig.network.services.get.map(\.value)))
        stuck.cancel()
    }

    @Test func quittingWithNothingStuckTakesTheNormalPath() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        _ = try await rig.controller.map(mapRequest("app.example.com", "3000")).get()
        let summary = await rig.controller.shutdown(within: ControlConstants.quitWait)
        #expect(summary.isComplete)
        #expect(rig.pacURLsInSystem.isEmpty)
        #expect(rig.launcher.last?.process.hasEnded == true)
    }
}

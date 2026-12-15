import Foundation
import ProxySwitchCore
import ProxySwitchEngine
import Testing
@testable import ProxySwitchApplication
@testable import ProxySwitchCLI

@Suite struct EngineContractTests {
    /// The control layer keeps its own copy of the engine's exit codes.
    @Test func exitCodesMatchTheEngine() {
        let engine = Set(ExitStatus.allCases.map { "\($0) \($0.rawValue)" })
        let copy = Set(EngineExitCode.allCases.map { "\($0) \($0.rawValue)" })
        #expect(engine == copy)
    }

    @Test func ownedURLShapeMatchesTheEnginePACPath() {
        for _ in 0..<20 {
            #expect(OwnedPACURL.matches("http://127.0.0.1:65000" + EngineIdentity.random().pacPath))
        }
    }

    @Test func cliCodesStayClearOfEngineCodes() {
        let engine = Set(ExitStatus.allCases.map(\.rawValue)).subtracting([0])
        let cli = Set(CLIExitCode.allCases.map(\.rawValue)).subtracting([0])
        #expect(engine.isDisjoint(with: cli))
        #expect(cli.count == CLIExitCode.allCases.count - 1)
    }
}

@Suite struct EngineSupervisorTests {
    let launcher = FakeLauncher()
    let clock = ScaledClock()
    var supervisor: EngineSupervisor { EngineSupervisor(executable: "/fake/pxs", launcher: launcher, clock: clock) }

    @Test func startsWithTheParentPIDAndReadsTheReadyLine() async throws {
        let (process, ready) = try await supervisor.start(config: "/c/engine-rules.json", caDirectory: "/c/ca", parentPID: 77,
                                                          proxyRecord: "/c/system-proxy.json")
        #expect(launcher.last?.arguments == ["engine", "--config", "/c/engine-rules.json", "--ca-dir", "/c/ca", "--parent-pid", "77",
                                             "--proxy-record", "/c/system-proxy.json"])
        #expect(ready == launcher.last?.ready)
        #expect(!process.hasEnded)
    }

    @Test(arguments: [
        (ProcessEnd.exited(20), EngineExit.code(.caMissing), true),
        (ProcessEnd.exited(22), EngineExit.code(.caInvalid), true),
        (ProcessEnd.exited(12), EngineExit.code(.configInvalid), false),
        (ProcessEnd.exited(30), EngineExit.code(.listenFailed), false),
        (ProcessEnd.exited(31), EngineExit.code(.parentGone), false),
        (ProcessEnd.exited(99), EngineExit.unknownCode(99), false),
        (ProcessEnd.signaled(9), EngineExit.signal(9), false),
    ])
    func exitBeforeReadyIsSortedByMeaning(_ end: ProcessEnd, _ meaning: EngineExit, _ onboarding: Bool) async {
        launcher.plan.with { $0 = [.exitBeforeReady(end, stderr: "{\"error\":{}}")] }
        do {
            _ = try await supervisor.start(config: "/c", caDirectory: "/ca", parentPID: 2, proxyRecord: "/r")
            Issue.record("started")
        } catch {
            #expect(error == .exitedBeforeReady(meaning, detail: "{\"error\":{}}"))
            #expect(meaning.needsOnboarding == onboarding)
        }
    }

    @Test func silentEngineTimesOutAndIsStopped() async {
        launcher.plan.with { $0 = [.silent] }
        await #expect(throws: EngineStartFailure.readyTimeout) { _ = try await supervisor.start(config: "/c", caDirectory: "/ca", parentPID: 2, proxyRecord: "/r") }
        #expect(launcher.last?.process.terminated.get == true)
    }

    @Test func lineThatIsNotReadyIsRejected() async {
        launcher.plan.with { $0 = [.garbage("{\"event\":\"other\"}")] }
        await #expect(throws: EngineStartFailure.badReadyLine("{\"event\":\"other\"}")) {
            _ = try await supervisor.start(config: "/c", caDirectory: "/ca", parentPID: 2, proxyRecord: "/r")
        }
    }
}

@Suite struct ReachCheckTests {
    let network = FakeNetworkSetup.standard()
    let launcher = FakeLauncher()
    let clock = ScaledClock()

    func started() async throws -> (any RunningProcess, EngineReady) {
        try await EngineSupervisor(executable: "/x", launcher: launcher, clock: clock).start(config: "/c", caDirectory: "/ca", parentPID: 2, proxyRecord: "/r")
    }

    @Test func passesOnceTheSystemSendsRequestsToThisEngine() async throws {
        let (process, ready) = try await started()
        network.set("VPN A", AutoProxy(url: ready.pacURL, enabled: true))
        let http = FakeHTTP(network: network, launcher: launcher)
        let result = await ReachCheck(http: http, clock: clock, randomLabel: { "probe" })
            .run(hosts: [try HostPattern(parsing: "*.example.com")], ready: ready, engine: process)
        #expect(try result.get().absoluteString == "http://probe.example.com" + ready.verifyPath)
        #expect(http.requests.get.allSatisfy { $0.route == .systemProxy })
    }

    @Test func failsAfterTheDeadline() async throws {
        let (process, ready) = try await started()
        let http = FakeHTTP(network: network, launcher: launcher)
        let start = clock.now()
        let result = await ReachCheck(http: http, clock: clock).run(hosts: [try HostPattern(parsing: "app.example.com")], ready: ready, engine: process)
        guard case .failure(.timedOut(let attempts, _)) = result else { Issue.record("\(result)"); return }
        #expect(clock.now() - start <= ReachCheckTiming.deadline)
        // One attempt at the start, then one per interval up to the deadline.
        #expect(attempts == Int(ReachCheckTiming.deadline / ReachCheckTiming.retryInterval) + 1)
    }

    @Test func stopsWhenTheEngineEnds() async throws {
        let (process, ready) = try await started()
        (process as! FakeProcess).finish(.exited(30))
        let result = await ReachCheck(http: FakeHTTP(network: network, launcher: launcher), clock: clock)
            .run(hosts: [try HostPattern(parsing: "app.example.com")], ready: ready, engine: process)
        #expect(result == .failure(.engineEnded))
    }

    @Test func anotherEnginesAnswerDoesNotCount() async throws {
        let (_, first) = try await started()
        let (second, secondReady) = try await started()
        network.set("VPN A", AutoProxy(url: first.pacURL, enabled: true))
        let result = await ReachCheck(http: FakeHTTP(network: network, launcher: launcher), clock: clock)
            .run(hosts: [try HostPattern(parsing: "app.example.com")], ready: secondReady, engine: second)
        guard case .failure(.timedOut) = result else { Issue.record("\(result)"); return }
    }
}

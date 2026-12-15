import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication

final class FakeNetworkMonitor: NetworkChangeMonitor, Sendable {
    let callback = Shared<(@Sendable () -> Void)?>(nil)
    let cancelled = Shared(false)

    func watch(onChange: @escaping @Sendable () -> Void) -> any NetworkWatch {
        callback.with { $0 = onChange }
        return Watch(cancelled: cancelled)
    }

    func fire() { callback.get?() }

    struct Watch: NetworkWatch {
        let cancelled: Shared<Bool>
        func cancel() { cancelled.with { $0 = true } }
    }
}

/// Every sleep waits until the test lets it go.
final class GateClock: ControlClock, Sendable {
    private let sleepers = Shared<[CheckedContinuation<Void, Never>]>([])
    func now() -> Duration { .zero }
    func sleep(for duration: Duration) async throws {
        await withCheckedContinuation { continuation in sleepers.with { $0.append(continuation) } }
    }
    var waiting: Int { sleepers.get.count }
    func releaseAll() {
        let all = sleepers.with { list in defer { list = [] }; return list }
        for sleeper in all { sleeper.resume() }
    }
}

func eventually(_ what: String, _ condition: () async -> Bool) async throws {
    for _ in 0..<400 {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("never happened: \(what)")
}

@Suite struct NetworkChangeTests {
    let usb = FakeNetworkSetup.Service(name: "iPhone USB", disabled: false, value: AutoProxy(url: nil, enabled: false))

    @Test func aBurstOfChangesRunsTheRecheckOnce() async throws {
        let clock = GateClock()
        let runs = Shared(0)
        let coalescer = ChangeCoalescer(settle: .seconds(2), clock: clock) { runs.with { $0 += 1 } }
        for _ in 0..<5 { await coalescer.signal() }
        #expect(clock.waiting == 1)
        clock.releaseAll()
        try await eventually("the first run") { runs.get == 1 }
        await coalescer.signal()
        try await eventually("a second wait") { clock.waiting == 1 }
        clock.releaseAll()
        try await eventually("the second run") { runs.get == 2 }
    }

    @Test func recheckWritesANewServiceAndChecksAgainOnTheSameEngine() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        _ = try await rig.controller.map(mapRequest("app.example.com", "3000")).get()
        let ready = try #require(rig.launcher.last?.ready)
        rig.network.services.with { $0.append(usb) }
        let checks = rig.http.requests.get.filter { $0.route == .systemProxy }.count
        let status = await rig.controller.recheck()
        #expect(status.power == .on)
        #expect(rig.network.value("iPhone USB") == AutoProxy(url: ready.pacURL, enabled: true))
        #expect(status.engine?.appliedServices.contains("iPhone USB") == true)
        #expect(rig.http.requests.get.filter { $0.route == .systemProxy }.count > checks)
        #expect(rig.launcher.count == 1)
        _ = await rig.controller.turnOff()
        #expect(rig.network.value("iPhone USB")?.enabled == false)
    }

    @Test func aRecheckThatFailsTurnsOffAndSaysWhy() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        _ = try await rig.controller.map(mapRequest("app.example.com", "3000")).get()
        rig.http.reachable.with { $0 = false }
        let status = await rig.controller.recheck()
        #expect(status.power == .problem)
        #expect(status.problem?.kind == .reachCheckFailed)
        #expect(status.engine == nil)
        #expect(rig.pacURLsInSystem.isEmpty)
        #expect(rig.launcher.last?.process.hasEnded == true)
    }

    @Test func settingsSwitchedOffElsewhereTurnRoutingOffAndSaySo() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        _ = try await rig.controller.map(mapRequest("app.example.com", "3000")).get()
        let ready = try #require(rig.launcher.last?.ready)
        let applied = await rig.controller.status().engine?.appliedServices ?? []
        #expect(!applied.isEmpty)
        // The URL still stands but is switched off, as another program leaves it.
        for name in applied { rig.network.set(name, AutoProxy(url: ready.pacURL, enabled: false)) }
        let writes = rig.network.writes.count
        let status = await rig.controller.recheck()
        #expect(status.power == .problem)
        #expect(status.problem?.kind == .systemProxyChanged)
        #expect(status.engine == nil)
        #expect(rig.network.writes.count == writes)
        #expect(rig.launcher.last?.process.hasEnded == true)
    }

    @Test func recheckWhileOffTouchesNothing() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let status = await rig.controller.recheck()
        #expect(status.power == .off)
        #expect(rig.network.writes.isEmpty)
        #expect(rig.launcher.count == 0)
    }

    @Test func aNetworkChangeLeadsToARecheckAndShutdownStopsWatching() async throws {
        let monitor = FakeNetworkMonitor()
        let rig = Rig(networkMonitor: monitor)
        _ = await rig.controller.start()
        _ = try await rig.controller.map(mapRequest("app.example.com", "3000")).get()
        let ready = try #require(rig.launcher.last?.ready)
        rig.network.services.with { $0.append(usb) }
        monitor.fire()
        monitor.fire()
        try await eventually("the new service gets the PAC URL") { rig.network.value("iPhone USB") == AutoProxy(url: ready.pacURL, enabled: true) }
        _ = await rig.controller.shutdown()
        #expect(monitor.cancelled.get)
    }

    @Test func theSystemMonitorStartsAndStops() {
        let watch = SystemConfigurationNetworkMonitor().watch {}
        watch.cancel()
    }
}

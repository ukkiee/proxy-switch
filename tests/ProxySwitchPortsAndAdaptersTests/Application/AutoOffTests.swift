import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchApplication

/// The auto-off timer on a clock the test moves: no test waits for the
/// timer's real length.
@Suite struct AutoOffTests {
    static func after(_ minutes: Int) -> AutoOffSetting { .after(AutoOffLength(minutes: minutes)!) }

    let clock = ManualClock()

    func rig(routed: Bool = true) -> Rig {
        Rig(rules: routed ? [localRule("r-1", "app.example.com")] : [], clock: clock)
    }

    /// The timer's task has started sleeping until `wake`.
    func sleeping(until wake: Duration) async throws {
        for _ in 0..<400 where !clock.wakes.contains(wake) { try await Task.sleep(for: .milliseconds(5)) }
        try #require(clock.wakes.contains(wake))
    }

    func waitForStatus(_ rig: Rig, until condition: (ControllerStatus) -> Bool) async throws -> ControllerStatus {
        var status = await rig.controller.status()
        for _ in 0..<400 where !condition(status) {
            try await Task.sleep(for: .milliseconds(5))
            status = await rig.controller.status()
        }
        try #require(condition(status))
        return status
    }

    /// Time for a timer task that should not act to have acted.
    func settle() async throws {
        try await Task.sleep(for: .milliseconds(50))
    }

    @Test func theTimerTurnsRoutingOffAtItsDeadlineAndNotBefore() async throws {
        let rig = rig()
        _ = await rig.controller.start()
        let on = try await rig.controller.turnOn(autoOff: Self.after(120)).get()
        #expect(on.power == .on)
        #expect(on.autoOff?.length.minutes == 120)
        #expect(on.json["autoOff"] == .object(["lengthMinutes": .int(120), "remainingSeconds": .int(7200)]))
        #expect(on.json["turnedOffByTimer"] == .bool(false))
        let engine = try #require(rig.launcher.last?.process)

        try await sleeping(until: .seconds(7200))
        clock.advance(by: .seconds(7199))
        try await settle()
        let before = await rig.controller.status()
        #expect(before.power == .on)
        #expect(before.autoOff?.remainingSeconds == 1)

        clock.advance(by: .seconds(1))
        let off = try await waitForStatus(rig) { $0.power == .off }
        #expect(off.turnedOffByTimer)
        #expect(off.autoOff == nil)
        #expect(off.json["turnedOffByTimer"] == .bool(true))
        #expect(off.json["autoOff"] == .null)
        #expect(rig.pacURLsInSystem.isEmpty)
        #expect(engine.terminated.get)

        // On again: the fact is old news, and the default (never) starts no timer.
        let again = try await rig.controller.turnOn().get()
        #expect(!again.turnedOffByTimer)
        #expect(again.autoOff == nil)
    }

    @Test func turningOnFromOffStartsTheDefaultAndARequestReplacesTheRunningTimer() async throws {
        let rig = rig(routed: false)
        _ = await rig.controller.start()
        await rig.controller.setAutoOffDefault(Self.after(30))
        #expect(await rig.controller.status().autoOff == nil)

        // map turns routing on from off, so the default starts.
        _ = try await rig.controller.map(mapRequest("app.example.com", "3000")).get()
        #expect(await rig.controller.status().autoOff?.length.minutes == 30)
        try await sleeping(until: .seconds(1800))
        clock.advance(by: .seconds(600))

        // Already on without a request: the running timer stays as it is.
        #expect(try await rig.controller.turnOn().get().autoOff?.remainingSeconds == 1200)

        let replaced = try await rig.controller.turnOn(autoOff: Self.after(60)).get()
        #expect(replaced.autoOff?.remainingSeconds == 3600)
        try await sleeping(until: .seconds(600 + 3600))
        #expect(!clock.wakes.contains(.seconds(1800)))

        #expect(try await rig.controller.turnOn(autoOff: .never).get().autoOff == nil)
        clock.advance(by: .seconds(5 * 3600))
        try await settle()
        #expect(await rig.controller.status().power == .on)
    }

    @Test func theDefaultChangedWhileOnCountsFromNowAndWhileOffWaits() async throws {
        let rig = rig()
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn().get()
        clock.advance(by: .seconds(100))
        await rig.controller.setAutoOffDefault(Self.after(60))
        #expect(await rig.controller.status().autoOff?.remainingSeconds == 3600)
        await rig.controller.setAutoOffDefault(.never)
        #expect(await rig.controller.status().autoOff == nil)

        _ = await rig.controller.turnOff()
        await rig.controller.setAutoOffDefault(Self.after(60))
        #expect(await rig.controller.status().autoOff == nil)
    }

    @Test func turningOffDropsTheTimerSoTheNextPeriodIsNotCutByIt() async throws {
        let rig = rig()
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn(autoOff: Self.after(60)).get()
        try await sleeping(until: .seconds(3600))
        let off = try await rig.controller.turnOff().get()
        #expect(off.isComplete)
        let status = await rig.controller.status()
        #expect(status.autoOff == nil)
        #expect(!status.turnedOffByTimer)
        #expect(clock.wakes.isEmpty)

        clock.advance(by: .seconds(1800))
        _ = try await rig.controller.turnOn(autoOff: Self.after(60)).get()
        try await sleeping(until: .seconds(5400))
        // The first period's deadline passes.
        clock.advance(by: .seconds(1800))
        try await settle()
        #expect(await rig.controller.status().power == .on)
        clock.advance(by: .seconds(1800))
        #expect(try await waitForStatus(rig) { $0.power == .off }.turnedOffByTimer)
    }

    @Test func engineDeathDropsTheTimer() async throws {
        let rig = rig()
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn(autoOff: Self.after(60)).get()
        try await sleeping(until: .seconds(3600))
        try #require(rig.launcher.last?.process).finish(.exited(1))
        let status = try await waitForStatus(rig) { $0.power == .problem }
        #expect(status.autoOff == nil)
        #expect(!status.turnedOffByTimer)
        #expect(clock.wakes.isEmpty)
    }

    /// On with nothing routed runs no engine and still has a timer.
    @Test func onWithNothingRoutedTurnsOffToo() async throws {
        let rig = rig(routed: false)
        _ = await rig.controller.start()
        let on = try await rig.controller.turnOn(autoOff: Self.after(30)).get()
        #expect(on.engine == nil)
        try await sleeping(until: .seconds(1800))
        clock.advance(by: .seconds(1800))
        #expect(try await waitForStatus(rig) { $0.power == .off }.turnedOffByTimer)
    }

    /// A deadline that passed while the Mac slept ends routing at the wake's
    /// recheck, before the timer's own task runs, also with no engine.
    @Test(arguments: [true, false])
    func theWakeRecheckTurnsOffAPassedDeadline(routed: Bool) async throws {
        let rig = rig(routed: routed)
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn(autoOff: Self.after(60)).get()
        try await sleeping(until: .seconds(3600))
        clock.jump(by: .seconds(2 * 3600))
        let status = await rig.controller.recheck()
        #expect(status.power == .off)
        #expect(status.turnedOffByTimer)
        #expect(rig.pacURLsInSystem.isEmpty)
        #expect(clock.wakes.isEmpty)
    }

    /// The deadline comes while the person's turn-off runs: the timer waits
    /// its turn, finds itself gone and does nothing more.
    @Test func aDeadlineDuringTurningOffLeavesItToTheTurnOff() async throws {
        let rig = rig()
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn(autoOff: Self.after(60)).get()
        try await sleeping(until: .seconds(3600))
        // Whichever call the restore makes first for this service holds it.
        let paused: Set = ["-setautoproxyurl Ethernet", "-setautoproxystate Ethernet"]
        rig.network.paused.with { $0 = paused }
        let controller = rig.controller
        let turningOff = Task { await controller.turnOff() }
        for _ in 0..<400 where rig.network.reached.get.isDisjoint(with: paused) { try await Task.sleep(for: .milliseconds(5)) }
        try #require(!rig.network.reached.get.isDisjoint(with: paused))
        clock.advance(by: .seconds(3600))
        try await settle()
        rig.network.paused.with { $0 = [] }
        #expect(try await turningOff.value.get().isComplete)
        let calls = rig.network.calls.get.count
        try await settle()
        let status = await rig.controller.status()
        #expect(status.power == .off)
        #expect(!status.turnedOffByTimer)
        #expect(rig.network.calls.get.count == calls)
    }
}

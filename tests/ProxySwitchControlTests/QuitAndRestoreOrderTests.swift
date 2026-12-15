import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication

/// Orders of events around quitting, an engine whose owner died, and a
/// restore that half finished, through fakes.
@Suite struct QuitAndRestoreOrderTests {
    func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<1000 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }

    /// nil when `body` did not answer within `limit`.
    func within<T: Sendable>(_ limit: Duration, _ body: @escaping @Sendable () async -> T) async -> T? {
        await firstOf({ await body() }, {
            try? await Task.sleep(for: limit)
            return nil
        })
    }

    func temporaryPaths() throws -> ControlPaths {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pxs-order-" + UUID().uuidString.prefix(8)).path
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        return ControlPaths(directory: directory)
    }

    static func routes(_ call: [String]) -> Bool {
        (call.first == "-setautoproxystate" && call.last == "on") || (call.first == "-setautoproxyurl" && call.count > 2 && OwnedPACURL.matches(call[2]))
    }

    @Test func aWriteThatLandsAfterTheQuitRestoreIsStillRecordedAndNothingRoutesAfterIt() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let before = rig.network.services.get.map(\.value)
        rig.network.paused.with { $0 = ["-setautoproxyurl Ethernet"] }
        let controller = rig.controller
        let mapping = Task { await controller.map(mapRequest("app.example.com", "3000")) }
        try await waitUntil { rig.network.reached.get.contains("-setautoproxyurl Ethernet") }

        let summary = await controller.shutdown(within: ControlConstants.quitWait)
        // The held write may still land, so Ethernet is not known to be back.
        #expect(summary.outcome == .incomplete)
        #expect(summary.remaining == ["Ethernet"])

        let recordPath = rig.paths.systemProxyRecord
        let fs = rig.fs
        let recordWhenLanded = Shared<String?>(nil)
        rig.network.afterWrite.with {
            $0 = { call in if call.prefix(2) == ["-setautoproxyurl", "Ethernet"] { recordWhenLanded.with { $0 = fs.text(recordPath) } } }
        }
        let writesBefore = rig.network.writes.count
        rig.network.paused.with { $0 = [] }
        guard case .failure(let error) = await mapping.value else { Issue.record("the change went on after quitting began"); return }
        #expect(error.kind == .shuttingDown)

        // Had the app ended as the write landed, the record would still name Ethernet.
        let record = try #require(recordWhenLanded.get)
        let decoded = try JSONDecoder().decode(SystemProxyRecord.self, from: Data(record.utf8))
        #expect(decoded.services["Ethernet"] != nil)
        let later = rig.network.writes.dropFirst(writesBefore)
        #expect(!later.contains(where: Self.routes), "routing writes after the quit restore: \(Array(later))")
        try await waitUntil { rig.pacURLsInSystem.isEmpty }
        #expect(sameEffect(before, rig.network.services.get.map(\.value)))
    }

    @Test func aRestoreWhoseReadBackTimesOutFinishesOnTheRetry() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let network = rig.network
        network.hanging.with { $0 = ["-setautoproxystate VPN B on"] }
        // The original URL goes in (which also switches it on); reading it back times out.
        network.afterWrite.with {
            $0 = { call in
                if call == ["-setautoproxyurl", "VPN B", "http://old.example/p.pac"] { network.hanging.with { _ = $0.insert("-getautoproxyurl VPN B") } }
            }
        }
        guard case .failure(let error) = await rig.controller.map(mapRequest("app.example.com", "3000")) else { Issue.record("mapped"); return }
        #expect(error.kind == .systemProxyTimedOut)
        #expect(network.value("VPN B") == AutoProxy(url: "http://old.example/p.pac", enabled: true))
        // The words follow the restore: VPN B was not put back.
        #expect(error.message.contains("could not be put back"))
        #expect(error.detail?["restore"]?["outcome"] == .string("incomplete"))

        network.afterWrite.with { $0 = nil }
        network.hanging.with { $0 = [] }
        let summary = try await rig.controller.restore().get()
        #expect(summary.isComplete)
        #expect(network.value("VPN B") == AutoProxy(url: "http://old.example/p.pac", enabled: false))
    }

    @Test func aTimedOutWriteWhoseRestoreWorkedSaysSo() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        rig.network.hanging.with { $0 = ["-setautoproxystate Wi-Fi on"] }
        guard case .failure(let error) = await rig.controller.map(mapRequest("app.example.com", "3000")) else { Issue.record("mapped"); return }
        #expect(error.message.contains("were put back"))
        #expect(error.detail?["restore"]?["outcome"] == .string("complete"))
    }

    @Test func anEngineRestoreHoldsTheOwnerLockAndANewOwnerGetsItAfterwards() async throws {
        let paths = try temporaryPaths()
        #expect(ControlPaths(recordPath: paths.systemProxyRecord) == paths)
        let network = FakeNetworkSetup.standard()
        let fs = FakeFileSystem()
        let ours = "http://127.0.0.1:50001/0123456789abcdef0123456789abcdef.pac"
        _ = try await SystemProxy(networkSetup: NetworkSetup(runner: network), fileSystem: fs, recordPath: paths.systemProxyRecord)
            .apply(pacURL: ours, writer: ours)
        network.paused.with { $0 = ["-setautoproxystate Ethernet"] }
        let engine = Task {
            await onOwnThread { ControlHost.restoreAfterOwnerGone(recordPath: paths.systemProxyRecord, pacURL: ours, commands: network, fileSystem: fs) }
        }
        try await waitUntil { network.reached.get.contains("-setautoproxystate Ethernet") }
        #expect(throws: SocketError.ownerAlreadyRunning) { _ = try OwnerLock.acquire(path: paths.ownerLock) }
        let newOwner = Task.detached { try OwnerLock.acquire(path: paths.ownerLock, waiting: .seconds(20)) }
        try await Task.sleep(for: .milliseconds(100))
        network.paused.with { $0 = [] }
        #expect(try await engine.value.get().isComplete)
        let lock = try await newOwner.value
        lock.release()
        #expect(network.value("Ethernet")?.enabled == false)
    }

    @Test func anEngineRestoreLeavesEverythingToANewerOwnerThatHoldsTheLock() async throws {
        let paths = try temporaryPaths()
        let network = FakeNetworkSetup.standard()
        let fs = FakeFileSystem()
        let ours = "http://127.0.0.1:50001/0123456789abcdef0123456789abcdef.pac"
        _ = try await SystemProxy(networkSetup: NetworkSetup(runner: network), fileSystem: fs, recordPath: paths.systemProxyRecord)
            .apply(pacURL: ours, writer: ours)
        let record = fs.text(paths.systemProxyRecord)
        let calls = network.calls.get.count
        let held = try OwnerLock.acquire(path: paths.ownerLock)
        let result = await onOwnThread {
            ControlHost.restoreAfterOwnerGone(recordPath: paths.systemProxyRecord, pacURL: ours, commands: network, fileSystem: fs)
        }
        held.release()
        #expect(result == .failure(.anotherOwner))
        #expect(network.calls.get.count == calls)
        #expect(fs.text(paths.systemProxyRecord) == record)
    }

    @Test func statusAnswersDuringAChangeAndSaysOneRuns() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        rig.network.paused.with { $0 = ["-setautoproxyurl Ethernet"] }
        let controller = rig.controller
        let mapping = Task { await controller.map(mapRequest("app.example.com", "3000")) }
        try await waitUntil { rig.network.reached.get.contains("-setautoproxyurl Ethernet") }
        let during = await within(.seconds(5)) { await controller.currentStatus() }
        let requests = await within(.seconds(5)) { await controller.recentRequests() }
        rig.network.paused.with { $0 = [] }
        _ = try await mapping.value.get()
        let status = try #require(during, "status waited for the change")
        #expect(status.changeInProgress == true)
        #expect(status.power == .turningOn)
        #expect(status.json["changeInProgress"] == .bool(true))
        #expect(requests != nil, "log waited for the change")
        let after = await controller.currentStatus()
        #expect(after.changeInProgress == false)
        #expect(after.power == .on)
    }

    @Test func everyNetworksetupCallGetsTheTenSecondDeadline() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        _ = try await rig.controller.map(mapRequest("app.example.com", "3000")).get()
        _ = await rig.controller.turnOff()
        let deadlines = rig.network.deadlines.get
        #expect(!deadlines.isEmpty)
        #expect(deadlines.allSatisfy { $0 == .seconds(10) })
    }
}

import Darwin
import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication

/// The owner lock outlives the Controller's shutdown, and `pxs restore`
/// without an owner runs only while it holds that lock.
@Suite struct OwnerLockTests {
    func temporaryPaths() throws -> ControlPaths {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pxs-lock-" + UUID().uuidString.prefix(8)).path
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        return ControlPaths(directory: directory)
    }

    @Test func theLockIsHeldUntilTheSocketStops() throws {
        let paths = try temporaryPaths()
        let server = try ControlSocketServer.start(paths: paths) { _ in .success(.null) }
        #expect(throws: SocketError.ownerAlreadyRunning) { _ = try OwnerLock.acquire(path: paths.ownerLock) }
        server.stop()
        // A process another test is spawning at this instant still shares the
        // lock's file until its exec closes it, so the lock is asked for
        // with a short wait rather than once.
        let lock = try OwnerLock.acquire(path: paths.ownerLock, waiting: .seconds(2))
        lock.release()
    }

    @Test func restoreWithoutAnOwnerWaitsForNobodyAndTouchesNothingWhileTheLockIsHeld() async throws {
        let paths = try temporaryPaths()
        let network = FakeNetworkSetup.standard()
        let fs = FakeFileSystem()
        let ours = "http://127.0.0.1:50001/0123456789abcdef0123456789abcdef.pac"
        let proxy = SystemProxy(networkSetup: NetworkSetup(runner: network), fileSystem: fs, recordPath: paths.systemProxyRecord)
        _ = try await proxy.apply(pacURL: ours, writer: "other")
        let held = try OwnerLock.acquire(path: paths.ownerLock)
        let refused = await ControlHost.restoreWithoutOwner(paths: paths, commands: network, fileSystem: fs)
        guard case .failure(let error) = refused else { Issue.record("restored while the lock was held"); return }
        #expect(error.kind == .ownerAlreadyRunning)
        #expect(network.value("Corp PAC") == AutoProxy(url: ours, enabled: true))
        held.release()
        // A process another test is spawning at this instant still shares the
        // lock's file until its exec closes it, so a refusal is asked again.
        var freed = await ControlHost.restoreWithoutOwner(paths: paths, commands: network, fileSystem: fs)
        for _ in 0..<40 {
            guard case .failure(let error) = freed, error.kind == .ownerAlreadyRunning else { break }
            try await Task.sleep(for: .milliseconds(50))
            freed = await ControlHost.restoreWithoutOwner(paths: paths, commands: network, fileSystem: fs)
        }
        let summary = try freed.get()
        #expect(summary.outcome == .complete)
        #expect(network.value("Corp PAC") == AutoProxy(url: "http://pac.corp.example/proxy.pac", enabled: true))
    }

    @Test func aMissingSettingsFolderHasNothingToRestore() async throws {
        let paths = ControlPaths(directory: FileManager.default.temporaryDirectory.appendingPathComponent("pxs-none-" + UUID().uuidString.prefix(8)).path)
        let summary = try await ControlHost.restoreWithoutOwner(paths: paths, commands: FakeNetworkSetup.standard(), fileSystem: FakeFileSystem()).get()
        #expect(summary.outcome == .nothingRecorded)
    }
}

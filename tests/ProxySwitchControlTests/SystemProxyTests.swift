import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication

@Suite struct SystemProxyTests {
    let ours = "http://127.0.0.1:50001/0123456789abcdef0123456789abcdef.pac"
    let recordPath = "/fake/system-proxy.json"

    func make(_ network: FakeNetworkSetup, _ fs: FakeFileSystem) -> SystemProxy {
        SystemProxy(networkSetup: NetworkSetup(runner: network), fileSystem: fs, recordPath: recordPath)
    }

    @Test func recordIsSavedBeforeAnyServiceIsWritten() async throws {
        let log = EventLog()
        let network = FakeNetworkSetup.standard(log: log)
        let fs = FakeFileSystem(log: log)
        let report = try await make(network, fs).apply(pacURL: ours, writer: "test")
        #expect(report.appliedServices == ["Ethernet", "Wi-Fi", "Corp PAC", "VPN A", "VPN B"])
        let events = log.all
        let saved = try #require(events.firstIndex(of: "rename system-proxy.json"))
        let firstWrite = try #require(events.firstIndex { $0.hasPrefix("networksetup -set") })
        #expect(saved < firstWrite)
        let record = try JSONDecoder().decode(SystemProxyRecord.self, from: try fs.read(recordPath))
        #expect(record.originals["Corp PAC"] == AutoProxy(url: "http://pac.corp.example/proxy.pac", enabled: true))
        #expect(record.originals["VPN B"] == AutoProxy(url: "http://old.example/p.pac", enabled: false))
        #expect(network.value("VPN B") == AutoProxy(url: ours, enabled: true))
    }

    @Test func partialFailureIsReportedPerService() async throws {
        let network = FakeNetworkSetup.standard()
        network.failing.with { $0 = ["-setautoproxyurl VPN A", "-getautoproxyurl Ethernet"] }
        let report = try await make(network, FakeFileSystem()).apply(pacURL: ours, writer: "test")
        #expect(report.appliedServices == ["Wi-Fi", "Corp PAC", "VPN B"])
        let failed = Dictionary(uniqueKeysWithValues: report.failedServices.map { ($0.service, $0.outcome) })
        guard case .skippedUnreadable? = failed["Ethernet"], case .failed? = failed["VPN A"] else {
            Issue.record("unexpected outcomes \(failed)")
            return
        }
        #expect(network.value("Ethernet") == AutoProxy(url: nil, enabled: false))
    }

    @Test func writeThatDoesNotReadBackIsAFailure() async throws {
        let network = FakeNetworkSetup.standard()
        network.overrides.with { $0["-getautoproxyurl Wi-Fi"] = "URL: (null)\nEnabled: No\n" }
        let report = try await make(network, FakeFileSystem()).apply(pacURL: ours, writer: "test")
        #expect(report.failedServices.map(\.service) == ["Wi-Fi"])
    }

    @Test func nothingIsWrittenWhenTheRecordCannotBeSaved() async {
        let network = FakeNetworkSetup.standard()
        let fs = FakeFileSystem()
        fs.failWrites.with { $0 = [recordPath] }
        await #expect(throws: SystemProxyError.self) { _ = try await make(network, fs).apply(pacURL: ours, writer: "test") }
        #expect(network.writes.isEmpty)
    }

    @Test func restorePutsBackOnlyWhatStillHoldsOurURL() async throws {
        let network = FakeNetworkSetup.standard()
        let fs = FakeFileSystem()
        let proxy = make(network, fs)
        _ = try await proxy.apply(pacURL: ours, writer: "test")
        // The user points Wi-Fi elsewhere and switches VPN A off while we are on.
        network.set("Wi-Fi", AutoProxy(url: "http://user.example/mine.pac", enabled: true))
        network.set("VPN A", AutoProxy(url: ours, enabled: false))

        let report = try await proxy.restore()
        let outcomes = Dictionary(uniqueKeysWithValues: report.results.map { ($0.service, $0.outcome) })
        #expect(outcomes["Ethernet"] == .restored)
        #expect(outcomes["Corp PAC"] == .restored)
        #expect(outcomes["VPN B"] == .restored)
        #expect(outcomes["Wi-Fi"] == .changedByUser(AutoProxy(url: "http://user.example/mine.pac", enabled: true)))
        #expect(outcomes["VPN A"] == .changedByUser(AutoProxy(url: ours, enabled: false)))

        #expect(network.value("Wi-Fi") == AutoProxy(url: "http://user.example/mine.pac", enabled: true))
        #expect(network.value("Corp PAC") == AutoProxy(url: "http://pac.corp.example/proxy.pac", enabled: true))
        #expect(network.value("VPN B") == AutoProxy(url: "http://old.example/p.pac", enabled: false))
        // No original URL: only the state goes off.
        #expect(network.value("Ethernet")?.enabled == false)
        #expect(network.writes.contains(["-setautoproxystate", "Ethernet", "off"]))
        #expect(!network.writes.contains { $0.first == "-setautoproxyurl" && $0[1] == "Ethernet" && $0[2] != ours })
        #expect((try? fs.read(recordPath)) == nil)
    }

    @Test func failedRestoreKeepsThatServiceInTheRecord() async throws {
        let network = FakeNetworkSetup.standard()
        let fs = FakeFileSystem()
        let proxy = make(network, fs)
        _ = try await proxy.apply(pacURL: ours, writer: "test")
        network.failing.with { $0 = ["-setautoproxyurl Corp PAC"] }
        let report = try await proxy.restore()
        #expect(!report.isComplete)
        let record = try JSONDecoder().decode(SystemProxyRecord.self, from: try fs.read(recordPath))
        #expect(Array(record.originals.keys) == ["Corp PAC"])

        network.failing.with { $0 = [] }
        let again = try await proxy.restore()
        #expect(again.isComplete)
        #expect(network.value("Corp PAC") == AutoProxy(url: "http://pac.corp.example/proxy.pac", enabled: true))
    }

    @Test func anOwnerGoneRestorePutsBackOnlyWhereThisRunsURLStands() async throws {
        let network = FakeNetworkSetup.standard()
        let fs = FakeFileSystem()
        let proxy = make(network, fs)
        _ = try await proxy.apply(pacURL: ours, writer: "test")
        let newer = "http://127.0.0.1:50002/ffffffffffffffffffffffffffffffff.pac"
        network.set("Wi-Fi", AutoProxy(url: newer, enabled: true))
        network.set("Ethernet", AutoProxy(url: "http://user.example/x.pac", enabled: true))

        let report = try await proxy.restoreAfterOwnerGone(pacURL: ours)
        let outcomes = Dictionary(uniqueKeysWithValues: report.results.map { ($0.service, $0.outcome) })
        #expect(outcomes["Corp PAC"] == .restored)
        #expect(outcomes["VPN A"] == .restored)
        #expect(network.value("Corp PAC") == AutoProxy(url: "http://pac.corp.example/proxy.pac", enabled: true))
        #expect(network.value("VPN A")?.enabled == false)
        #expect(network.value("Wi-Fi") == AutoProxy(url: newer, enabled: true))
        #expect(network.value("Ethernet") == AutoProxy(url: "http://user.example/x.pac", enabled: true))
        // What this run did not put back stays recorded for the next owner.
        let record = try JSONDecoder().decode(SystemProxyRecord.self, from: try fs.read(recordPath))
        #expect(Set(record.originals.keys) == ["Wi-Fi", "Ethernet"])
    }

    @Test func anOwnerGoneRestoreThatFailsKeepsTheRecord() async throws {
        let network = FakeNetworkSetup.standard()
        let fs = FakeFileSystem()
        let proxy = make(network, fs)
        _ = try await proxy.apply(pacURL: ours, writer: "test")
        network.failing.with { $0 = ["-setautoproxyurl Corp PAC"] }
        let report = try await proxy.restoreAfterOwnerGone(pacURL: ours)
        #expect(!report.isComplete)
        let record = try JSONDecoder().decode(SystemProxyRecord.self, from: try fs.read(recordPath))
        #expect(Array(record.originals.keys) == ["Corp PAC"])
        network.failing.with { $0 = [] }
        #expect(try await proxy.restore().isComplete)
        #expect(network.value("Corp PAC") == AutoProxy(url: "http://pac.corp.example/proxy.pac", enabled: true))
    }

    @Test func applyingAgainWritesNothingWhereTheValueAlreadyStands() async throws {
        let network = FakeNetworkSetup.standard()
        let fs = FakeFileSystem()
        let first = try await make(network, fs).apply(pacURL: ours, writer: "test")
        let writes = network.writes.count
        let again = try await make(network, fs).apply(pacURL: ours, writer: "test", again: true)
        #expect(network.writes.count == writes)
        #expect(again.appliedServices == first.appliedServices && !again.appliedServices.isEmpty)
    }

    @Test func theEngineSideRestoreRunsToTheEndBeforeReturning() async throws {
        let network = FakeNetworkSetup.standard()
        let fs = FakeFileSystem()
        _ = try await make(network, fs).apply(pacURL: ours, writer: "test")
        let result = await onOwnThread {
            ControlHost.restoreAfterOwnerGone(recordPath: "/fake/system-proxy.json", pacURL: "http://127.0.0.1:50001/0123456789abcdef0123456789abcdef.pac",
                                              commands: network, fileSystem: fs)
        }
        #expect(try result.get().isComplete)
        #expect(network.value("Corp PAC") == AutoProxy(url: "http://pac.corp.example/proxy.pac", enabled: true))
        #expect((try? fs.read(recordPath)) == nil)
    }

    @Test func secondApplyKeepsTheFirstOriginals() async throws {
        let network = FakeNetworkSetup.standard()
        let fs = FakeFileSystem()
        let proxy = make(network, fs)
        _ = try await proxy.apply(pacURL: ours, writer: "test")
        _ = try await proxy.apply(pacURL: "http://127.0.0.1:50002/ffffffffffffffffffffffffffffffff.pac", writer: "test")
        _ = try await proxy.restore()
        #expect(network.value("Corp PAC") == AutoProxy(url: "http://pac.corp.example/proxy.pac", enabled: true))
    }

    @Test func leftoverNeedsARecordAndAnOwnedURL() async throws {
        let network = FakeNetworkSetup.standard()
        let fs = FakeFileSystem()
        let proxy = make(network, fs)
        // Our URL shape without a record is not ours to touch.
        network.set("Wi-Fi", AutoProxy(url: ours, enabled: true))
        #expect(try await proxy.leftover() == [])
        #expect(try await proxy.restore() == .empty)
        #expect(network.writes.isEmpty)

        network.set("Wi-Fi", AutoProxy(url: nil, enabled: false))
        _ = try await proxy.apply(pacURL: ours, writer: "test")
        network.set("Ethernet", AutoProxy(url: "http://user.example/x.pac", enabled: true))
        #expect(try await proxy.leftover() == ["Wi-Fi", "Corp PAC", "VPN A", "VPN B"])
        _ = try await proxy.restore()
        #expect(try await proxy.leftover() == [])
        #expect(network.value("Ethernet") == AutoProxy(url: "http://user.example/x.pac", enabled: true))
    }

    @Test(arguments: [
        ("http://127.0.0.1:50001/0123456789abcdef0123456789abcdef.pac", true),
        ("http://127.0.0.1:50001/0123456789ABCDEF0123456789abcdef.pac", false),
        ("http://127.0.0.1:50001/0123456789abcdef.pac", false),
        ("http://localhost:50001/0123456789abcdef0123456789abcdef.pac", false),
        ("https://127.0.0.1:50001/0123456789abcdef0123456789abcdef.pac", false),
        ("http://127.0.0.1:50001/0123456789abcdef0123456789abcdef.pac?x=1", false),
        ("http://pac.corp.example/proxy.pac", false),
    ])
    func ownedURLShape(_ url: String, _ owned: Bool) {
        #expect(OwnedPACURL.matches(url) == owned)
    }
}

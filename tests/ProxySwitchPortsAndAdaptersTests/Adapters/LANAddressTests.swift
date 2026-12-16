import ProxySwitchApplication
import Testing
@testable import ProxySwitchAdapters

/// The router as macOS records it in the dynamic store, read the way
/// `SystemLANAddressReader` reads it.
@Suite struct LANAddressTests {
    static var global: [String: Any] { ["PrimaryInterface": "en0", "PrimaryService": "S", "Router": "192.168.1.1"] }

    @Test func theResolvedRouterGivesItsHardwareAddress() {
        let service: [String: Any] = ["ARPResolvedIPAddress": "192.168.1.1", "ARPResolvedHardwareAddress": "2:AB:0:0:0:1", "Router": "192.168.1.1"]
        #expect(SystemLANAddressReader.router(global: Self.global, service: service)
            == .found(LANRouter(address: "192.168.1.1", hardwareAddress: "02:ab:00:00:00:01")))
    }

    @Test func anythingLessIsUnreadableNotASameRouter() {
        var noRouter = Self.global
        noRouter["Router"] = nil
        let resolved: [String: Any] = ["ARPResolvedIPAddress": "192.168.1.1", "ARPResolvedHardwareAddress": "02:00:00:00:00:01"]
        let cases: [([String: Any], [String: Any]?)] = [
            (noRouter, resolved),
            (Self.global, nil),
            (Self.global, [:]),
            // Left from the router before: not this one's.
            (Self.global, ["ARPResolvedIPAddress": "192.168.1.254", "ARPResolvedHardwareAddress": "02:00:00:00:00:01"]),
            (Self.global, ["ARPResolvedIPAddress": "192.168.1.1", "ARPResolvedHardwareAddress": "00:00:00:00:00:00"]),
            (Self.global, ["ARPResolvedIPAddress": "192.168.1.1", "ARPResolvedHardwareAddress": "02:00:00:00:01"]),
            (Self.global, ["ARPResolvedIPAddress": "192.168.1.1", "ARPResolvedHardwareAddress": "02:00:00:00:00:zz"]),
        ]
        for (global, service) in cases {
            guard case .unreadable = SystemLANAddressReader.router(global: global, service: service) else {
                Issue.record("read a router from \(global) \(String(describing: service))")
                continue
            }
        }
    }
}

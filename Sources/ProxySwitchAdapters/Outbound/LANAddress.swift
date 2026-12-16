import Darwin
import Foundation
import ProxySwitchApplication
import SystemConfiguration

/// The IPv4 address and router of the primary interface, when that is Wi-Fi
/// or Ethernet. A VPN or other tunnel as the primary interface gives nil:
/// its address would open the phone listener to the VPN's network, not the
/// room's Wi-Fi.
///
/// The router's hardware address is the one macOS resolved when it joined
/// the network and keeps in the primary service's IPv4 state (the same
/// pair makes up its `NetworkSignature`). It needs no permission. The ARP
/// table itself comes back empty to a process without Local Network
/// access, and the Wi-Fi name needs Location access.
public struct SystemLANAddressReader: LANAddressReader {
    public init() {}

    public func primaryNetwork() -> LANNetwork? {
        guard let store = SCDynamicStoreCreate(nil, "Proxy Switch" as CFString, nil, nil),
              let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
              let interface = global["PrimaryInterface"] as? String, interface.hasPrefix("en"),
              let address = Self.ipv4(of: interface)
        else { return nil }
        let service = (global["PrimaryService"] as? String).flatMap {
            SCDynamicStoreCopyValue(store, "State:/Network/Service/\($0)/IPv4" as CFString) as? [String: Any]
        }
        return LANNetwork(address: address, router: Self.router(global: global, service: service))
    }

    /// From `State:/Network/Global/IPv4` and the primary service's
    /// `State:/Network/Service/<id>/IPv4`. The resolved address has to be the
    /// router's: it is left from an earlier router until macOS resolves the new one.
    static func router(global: [String: Any], service: [String: Any]?) -> RouterReading {
        guard let router = global["Router"] as? String, isIPv4(router) else { return .unreadable("no IPv4 router in the default route") }
        guard let service else { return .unreadable("no state for the primary service") }
        guard service["ARPResolvedIPAddress"] as? String == router,
              let hardware = (service["ARPResolvedHardwareAddress"] as? String).flatMap(normalizedHardwareAddress)
        else { return .unreadable("the router's hardware address is not resolved") }
        return .found(LANRouter(address: router, hardwareAddress: hardware))
    }

    /// Six hex bytes, lowercase, two digits each; nil for anything else.
    static func normalizedHardwareAddress(_ text: String) -> String? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 6 else { return nil }
        var bytes: [UInt8] = []
        for part in parts {
            guard (1...2).contains(part.count), let byte = UInt8(part, radix: 16) else { return nil }
            bytes.append(byte)
        }
        guard bytes.contains(where: { $0 != 0 }) else { return nil }
        return bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
    }

    static func isIPv4(_ text: String) -> Bool {
        var address = in_addr()
        return inet_pton(AF_INET, text, &address) == 1
    }

    static func ipv4(of interface: String) -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard String(cString: entry.pointee.ifa_name) == interface, let address = entry.pointee.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET)
            else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            return String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
        return nil
    }
}

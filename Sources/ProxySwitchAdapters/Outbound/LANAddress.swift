import Darwin
import Foundation
import ProxySwitchApplication
import SystemConfiguration

/// The IPv4 address of the primary interface, when that is Wi-Fi or
/// Ethernet. A VPN or other tunnel as the primary interface gives nil: its
/// address would open the phone listener to the VPN's network, not the
/// room's Wi-Fi.
public struct SystemLANAddressReader: LANAddressReader {
    public init() {}

    public func primaryIPv4() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "Proxy Switch" as CFString, nil, nil),
              let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
              let interface = global["PrimaryInterface"] as? String, interface.hasPrefix("en")
        else { return nil }
        return Self.ipv4(of: interface)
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

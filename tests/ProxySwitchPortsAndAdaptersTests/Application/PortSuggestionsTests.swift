import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchApplication

@Suite struct BindAddressTests {
    // The engine connects to a local target at ::1 and 127.0.0.1 only, so
    // only those and the wildcards that take them are reachable at localhost.
    @Test func ipv4() {
        #expect(BindAddress(ipv4: [127, 0, 0, 1]) == .loopback)
        #expect(BindAddress(ipv4: [0, 0, 0, 0]) == .wildcard)
        #expect(BindAddress(ipv4: [127, 0, 0, 2]) == .other)
        #expect(BindAddress(ipv4: [192, 168, 1, 5]) == .other)
    }

    @Test func ipv6() {
        let zero = [UInt8](repeating: 0, count: 16)
        var one = zero
        one[15] = 1
        #expect(BindAddress(ipv6: one) == .loopback)
        #expect(BindAddress(ipv6: zero) == .wildcard)
        // ::ffff:127.0.0.1 and ::ffff:0.0.0.0, IPv4 written as IPv6.
        #expect(BindAddress(ipv6: Array(zero.prefix(10)) + [0xff, 0xff, 127, 0, 0, 1]) == .loopback)
        #expect(BindAddress(ipv6: Array(zero.prefix(10)) + [0xff, 0xff, 0, 0, 0, 0]) == .wildcard)
        // fe80::1, a link-local address.
        #expect(BindAddress(ipv6: [0xfe, 0x80] + Array(zero.prefix(13)) + [1]) == .other)
        #expect(BindAddress(ipv6: [0, 1]) == .other)
        #expect(!BindAddress.other.reachableAsLocalhost)
    }
}

@Suite struct PortSuggestionsTests {
    func socket(_ port: Int, _ address: BindAddress = .loopback, pid: Int32 = 100, process: String = "node",
                _ directory: String? = "/work/web") -> ListeningSocket {
        ListeningSocket(port: port, address: address, pid: pid, process: process, directory: directory)
    }

    func ports(_ found: [PortSuggestion]) -> [Int] { found.map(\.port) }

    @Test func suggestsProjectServersReachableAtLocalhostInPortOrder() {
        let sockets = [
            socket(5173, .wildcard, pid: 3, "/work/shop"),
            socket(3000, pid: 2, "/work/web"),
            socket(5000, .wildcard, pid: 4, process: "ControlCenter", "/"),
            socket(7000, pid: 5, process: "daemon", nil),
            socket(8081, .other, pid: 6, "/work/lan"),
        ]
        let found = PortSuggestions.rank(sockets, enginePort: nil, rules: [], scope: .suggested)
        #expect(ports(found) == [3000, 5173])
        #expect(found.map(\.folder) == ["web", "shop"])
        #expect(ports(PortSuggestions.rank(sockets, enginePort: nil, rules: [], scope: .all)) == [3000, 5000, 5173, 7000, 8081])
    }

    @Test func listsEveryOtherPortOnlyInAll() {
        let all = PortSuggestions.rank([socket(5000, .wildcard, process: "ControlCenter", "/"), socket(8081, .other, "/work/lan")],
                                       enginePort: nil, rules: [], scope: .all)
        #expect(all.map(\.directory) == [nil, "/work/lan"])
        #expect(all.map(\.reachableAsLocalhost) == [true, false])
    }

    @Test func neverOffersTheEnginesOwnPort() {
        let sockets = [socket(3000), socket(8765, pid: 9, process: "pxs", "/work/web")]
        #expect(ports(PortSuggestions.rank(sockets, enginePort: 8765, rules: [], scope: .suggested)) == [3000])
        #expect(ports(PortSuggestions.rank(sockets, enginePort: 8765, rules: [], scope: .all)) == [3000])
    }

    @Test func leavesPortsInTheDynamicRangeToAll() {
        // RFC 6335: 49152-65535 is the dynamic range, where a bind to port 0 lands.
        let sockets = [socket(49151), socket(49152), socket(65535)]
        #expect(ports(PortSuggestions.rank(sockets, enginePort: nil, rules: [], scope: .suggested)) == [49151])
        #expect(ports(PortSuggestions.rank(sockets, enginePort: nil, rules: [], scope: .all)) == [49151, 49152, 65535])
    }

    @Test func leavesHomeAppAndSystemFoldersToAll() {
        let home = "/Users/someone"
        let sockets = [
            socket(3000, pid: 1, home + "/code/web"),
            socket(3001, pid: 2, home),
            socket(3002, pid: 3, home + "/Library/Containers/com.example.app/Data"),
            socket(3003, pid: 4, "/opt/homebrew/var"),
            socket(3004, pid: 5, "/private/var/folders/xy/T"),
            socket(3005, pid: 6, "/Applications/Example.app/Contents/MacOS"),
            socket(3006, pid: 7, home + "/Libraryish/site"),
            socket(3007, pid: 8, "/Volumes/Work/shop"),
        ]
        #expect(ports(PortSuggestions.rank(sockets, enginePort: nil, rules: [], scope: .suggested, home: home)) == [3000, 3006, 3007])
        #expect(PortSuggestions.rank(sockets, enginePort: nil, rules: [], scope: .all, home: home).count == sockets.count)
    }

    @Test func oneEntryPerPortPreferringTheReachableProjectSocket() {
        // Vite on ::1 and 127.0.0.1 is two sockets of one process; a LAN-only
        // socket of another process on the same port does not hide them.
        let sockets = [socket(5173, .other, pid: 1, "/work/lan"), socket(5173, pid: 7, "/work/shop"), socket(5173, pid: 7, "/work/shop")]
        let found = PortSuggestions.rank(sockets, enginePort: nil, rules: [], scope: .suggested)
        #expect(found == [PortSuggestion(port: 5173, pid: 7, process: "node", directory: "/work/shop", reachableAsLocalhost: true, ruleIDs: [])])
        let daemonFirst = [socket(4000, pid: 1, process: "helper", "/"), socket(4000, pid: 8, "/work/api")]
        #expect(PortSuggestions.rank(daemonFirst, enginePort: nil, rules: [], scope: .suggested).map(\.pid) == [8])
    }

    @Test func marksRulesThatAlreadySendToThePort() {
        let rules = [
            Rule(id: "a", match: .pattern("app.example.com", stripPath: false), target: .local(port: 3000)),
            Rule(id: "b", enabled: false, match: .pattern("api.example.com", stripPath: false), target: .local(port: 3000)),
            Rule(id: "c", match: .pattern("www.example.com", stripPath: false), target: .remote("http://localhost:5173")),
        ]
        let found = PortSuggestions.rank([socket(3000), socket(5173)], enginePort: nil, rules: rules, scope: .suggested)
        #expect(found.map(\.ruleIDs) == [["a", "b"], []])
    }
}

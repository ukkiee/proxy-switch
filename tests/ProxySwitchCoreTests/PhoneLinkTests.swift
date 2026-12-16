import Foundation
import ProxySwitchCore
import Testing

@Suite struct PhoneLinkTests {
    /// RFC 1918's three blocks, and their edges.
    @Test(arguments: ["10.0.0.1", "10.255.255.255", "172.16.0.1", "172.31.255.254", "192.168.0.1", "192.168.255.255"])
    func privateAddressesAreLAN(_ address: String) {
        #expect(PhoneLink.isPrivateIPv4(address))
    }

    @Test(arguments: ["8.8.8.8", "172.15.255.255", "172.32.0.0", "192.169.0.1", "100.64.0.1", "127.0.0.1", "0.0.0.0", "169.254.1.1",
                      "192.168.1", "192.168.1.1.1", "192.168.01.1", "192.168.1.256", "1e1.0.0.1", "::1", "fe80::1", "", "192.168.1.-1"])
    func otherTextIsNot(_ address: String) {
        #expect(!PhoneLink.isPrivateIPv4(address))
    }

    @Test func theURLsAreBuiltFromOneAddressAndPort() {
        #expect(PhoneLink.pacURL(address: "192.168.0.10", port: 9117) == "http://192.168.0.10:9117/proxy.pac")
        #expect(PhoneLink.certificateURL(address: "10.0.0.2", port: 9200) == "http://10.0.0.2:9200/proxy-switch-ca.cer")
        #expect(PhoneLink.pairURL(address: "10.0.0.2", port: 9200, token: "ab12") == "http://10.0.0.2:9200/pair/ab12")
    }

    @Test func theDefaultPortIsInTheAllowedRangeAndOutsideTheDynamicOne() {
        #expect(PhoneLink.allowedPorts.contains(PhoneLink.defaultPort))
        #expect(PhoneLink.allowedPorts.upperBound < 49152)
        #expect(PhoneLink.allowedPorts.lowerBound >= 1024)
    }

    @Test func tokensAre128BitsOfHexAndDiffer() {
        let tokens = (0..<32).map { _ in PhoneLink.randomToken() }
        #expect(Set(tokens).count == tokens.count)
        for token in tokens {
            #expect(token.count == 32)
            #expect(token.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        }
    }

    @Test func aPACForTheLANNamesItsHost() throws {
        let book = try RuleBook(ConfigFile(rules: [Rule(id: "a", match: .pattern("app.example.com", stripPath: false), target: .local(port: 3000))]))
        guard case .script(let script) = try book.pac(proxyPort: 9117, proxyHost: "192.168.0.10") else {
            Issue.record("no script")
            return
        }
        #expect(script.contains(#"["PROXY 192.168.0.10:9117"]"#))
        #expect(!script.contains("127.0.0.1"))
    }
}

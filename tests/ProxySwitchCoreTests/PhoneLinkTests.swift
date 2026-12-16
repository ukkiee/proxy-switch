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

    @Test(arguments: ["Pixel 8", "SM-S918N", "LG-L160L", "moto_g.5", "Redmi Note 12 Pro 5G", " Pixel 8 "])
    func aModelOfLettersDigitsSpacesAndDashesIsKept(model: String) {
        #expect(PhoneDeviceLabel.cleanModel(model) == model.trimmingCharacters(in: .whitespaces))
    }

    /// The model is shown in the panel, `pxs` and JSON as it is: one
    /// character outside the narrow set drops it whole.
    @Test(arguments: ["Pixel\n8", "Pixel\r\n8", "Pixel\t8", "Pixel\u{1B}[31m8", "Pixel\u{7F}", "Pixel\u{0}8", "Pixel\u{2028}8",
                      "Pixel\u{202E}8", "Pïxel 8", "픽셀 8", "<b>Pixel</b>", "Pixel \"8\"", "Pixel/8", "Pixel;8", "", "   "])
    func aModelWithAnythingElseIsDropped(model: String) {
        #expect(PhoneDeviceLabel.cleanModel(model) == nil)
        #expect(PhoneDeviceLabel(kind: .android, model: model).model == nil)
    }

    @Test func aModelLongerThanTheLimitIsDroppedNotCut() {
        let longest = String(repeating: "A", count: PhoneDeviceLabel.modelLimit)
        #expect(PhoneDeviceLabel.cleanModel(longest) == longest)
        #expect(PhoneDeviceLabel.cleanModel(longest + "B") == nil)
    }

    /// Decoding is a way in too: a label read back from JSON is cleaned the same way.
    @Test func aDecodedLabelIsCleanedAndAnUnknownKindIsOther() throws {
        let decoded = try JSONDecoder().decode([PhoneDeviceLabel].self, from: Data(#"""
            [{"kind":"android","model":"Pixel\n8"},{"kind":"android","model":"Pixel 8"},{"kind":"toaster"},{"kind":"iPad"}]
            """#.utf8))
        #expect(decoded == [PhoneDeviceLabel(kind: .android, model: nil), PhoneDeviceLabel(kind: .android, model: "Pixel 8"),
                            PhoneDeviceLabel(kind: .other, model: nil), PhoneDeviceLabel(kind: .iPad, model: nil)])
    }

    @Test func theNameIsTheKindAndModelOrNothingForOther() {
        #expect(PhoneDeviceLabel(kind: .iPhone, model: nil).name == "iPhone")
        #expect(PhoneDeviceLabel(kind: .iPad, model: nil).name == "iPad")
        #expect(PhoneDeviceLabel(kind: .android, model: nil).name == "Android")
        #expect(PhoneDeviceLabel(kind: .android, model: "Pixel 8").name == "Android (Pixel 8)")
        #expect(PhoneDeviceLabel(kind: .other, model: "Pixel 8").name == nil)
    }

    /// Bodies written before labels existed still read, with none.
    @Test func phoneBodiesWithoutLabelsStillDecode() throws {
        let open = try JSONDecoder().decode(PhoneOpenRequest.self, from: Data(#"{"address":"192.168.0.10","port":9117,"devices":["192.168.0.31"]}"#.utf8))
        #expect(open == PhoneOpenRequest(address: "192.168.0.10", port: 9117, devices: ["192.168.0.31"]))
        let state = try JSONDecoder().decode(PhoneState.self, from: Data(#"{"open":true,"devices":[],"pairingPending":false}"#.utf8))
        #expect(state == PhoneState(open: true, address: nil, port: nil, devices: [], pairingPending: false))
        let labelled = PhoneOpenRequest(address: "192.168.0.10", port: 9117, devices: ["192.168.0.31"],
                                        labels: ["192.168.0.31": PhoneDeviceLabel(kind: .iPhone, model: nil)])
        #expect(try JSONDecoder().decode(PhoneOpenRequest.self, from: try JSONEncoder().encode(labelled)) == labelled)
    }
}

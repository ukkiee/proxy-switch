import Foundation
import Testing
@testable import ProxySwitchApplication

/// Output shapes copied from this Mac's networksetup (service names replaced).
@Suite struct NetworkSetupOutputTests {
    @Test func serviceListMarksDisabledServices() {
        let text = "An asterisk (*) denotes that a network service is disabled.\nUSB LAN\nThunderbolt Bridge\nWi-Fi\n*VPN Two\nVPN One\n"
        #expect(NetworkSetupOutput.serviceList(text) == [
            NetworkService(name: "USB LAN", isDisabled: false),
            NetworkService(name: "Thunderbolt Bridge", isDisabled: false),
            NetworkService(name: "Wi-Fi", isDisabled: false),
            NetworkService(name: "VPN Two", isDisabled: true),
            NetworkService(name: "VPN One", isDisabled: false),
        ])
    }

    @Test(arguments: [
        "",
        "Wi-Fi\nEthernet\n",
        "An asterisk (*) denotes that a network service is disabled.\nWi-Fi\n\nEthernet\n",
        "An asterisk (*) denotes that a network service is disabled.\n*\n",
    ])
    func serviceListRejectsOtherShapes(_ text: String) {
        #expect(NetworkSetupOutput.serviceList(text) == nil)
    }

    @Test func autoProxyReadsTheThreeEmptyAndSetForms() {
        // Bytes as measured: "URL:  " with two blanks after a reset, "(null)" when never set.
        #expect(NetworkSetupOutput.autoProxy("URL:  \nEnabled: No") == AutoProxy(url: nil, enabled: false))
        #expect(NetworkSetupOutput.autoProxy("URL: (null)\nEnabled: No") == AutoProxy(url: nil, enabled: false))
        #expect(NetworkSetupOutput.autoProxy("URL: http://127.0.0.1:9/x.pac\nEnabled: Yes\n") == AutoProxy(url: "http://127.0.0.1:9/x.pac", enabled: true))
    }

    @Test(arguments: [
        "",
        "URL: (null)",
        "Enabled: No\nURL: (null)",
        "URL: (null)\nEnabled: Maybe",
        "URL: (null)\nEnabled: No\nExtra: 1",
        "** Error: The parameters were not valid.",
    ])
    func autoProxyRejectsOtherShapes(_ text: String) {
        #expect(NetworkSetupOutput.autoProxy(text) == nil)
    }

    @Test func unexpectedOutputIsAnErrorNotAnEmptyValue() async {
        let network = FakeNetworkSetup.standard()
        network.overrides.with { $0["-getautoproxyurl Wi-Fi"] = "something else entirely" }
        network.overrides.with { $0["-listallnetworkservices"] = "no header here\n" }
        let setup = NetworkSetup(runner: network)
        await #expect(throws: NetworkSetupError.unexpectedOutput(arguments: ["-getautoproxyurl", "Wi-Fi"], output: "something else entirely")) {
            _ = try await setup.autoProxy(of: "Wi-Fi")
        }
        await #expect(throws: NetworkSetupError.unexpectedOutput(arguments: ["-listallnetworkservices"], output: "no header here\n")) {
            _ = try await setup.services()
        }
    }

    @Test func errorLineWithExitZeroIsAFailure() async {
        let network = FakeNetworkSetup.standard()
        network.overrides.with { $0["-setautoproxystate Wi-Fi"] = "** Error: Unable to commit changes.\n" }
        await #expect(throws: NetworkSetupError.self) {
            try await NetworkSetup(runner: network).setAutoProxyState(true, of: "Wi-Fi")
        }
    }
}

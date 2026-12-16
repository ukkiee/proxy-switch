import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication
@testable import ProxySwitchCLI

extension CLIParserTests {
    @Test func phoneCommandsReachTheSocket() throws {
        #expect(try CLIParser.parse(["phone", "on"]).command == .request(ControlRequest(command: "phone.on")))
        #expect(try CLIParser.parse(["phone", "on", "--port", "9200"]).command
            == .request(ControlRequest(command: "phone.on", arguments: ["port": .int(9200)])))
        #expect(try CLIParser.parse(["phone", "off"]).command == .request(ControlRequest(command: "phone.off")))
        #expect(try CLIParser.parse(["phone", "status", "--json"]) == CLIInvocation(command: .request(ControlRequest(command: "phone.status")), json: true))
        #expect(CLIParser.usage.contains("pxs phone on [--port N] | phone off | phone status"))
    }

    @Test(arguments: [
        ["phone"],
        ["phone", "pair"],
        ["phone", "on", "--port"],
        ["phone", "on", "--port", "80"],
        ["phone", "on", "--port", "49152"],
        ["phone", "on", "--port", "x"],
        ["phone", "off", "extra"],
        ["phone", "status", "--port", "9117"],
    ])
    func phoneUsageErrors(_ arguments: [String]) {
        do {
            _ = try CLIParser.parse(arguments)
            Issue.record("parsed \(arguments)")
        } catch {
            #expect(error.kind == .usage)
        }
    }

    @Test func phoneFailuresHaveTheirOwnExitCodes() {
        let codes = [ControlErrorKind.phoneNeedsRouting, .phoneNoNetwork, .phonePortInUse].map { CLIExitCode.of($0).rawValue }
        #expect(codes == [46, 50, 51])
    }
}

extension CLIRunTests {
    @Test func phoneOnPrintsThePACURLAndNeverAPairingCode() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        _ = try await rig.controller.map(mapRequest("app.example.com", "3000")).get()
        let output = Output()
        #expect(await PXSCLI.run(["phone", "on"], environment: environment(rig, output: output)) == 0)
        let printed = output.out.get.joined()
        #expect(printed.contains("phone on · 192.168.1.20:9117"))
        #expect(printed.contains("http://192.168.1.20:9117/proxy.pac"))
        #expect(!printed.contains("/pair/"))

        let url = try await rig.controller.phonePairing().get()
        let token = String(url.split(separator: "/").last!)
        for arguments in [["phone", "status"], ["phone", "status", "--json"], ["status", "--json"]] {
            let seen = Output()
            #expect(await PXSCLI.run(arguments, environment: environment(rig, output: seen)) == 0)
            #expect(!seen.out.get.joined().contains(token), "\(arguments)")
        }

        let off = Output()
        #expect(await PXSCLI.run(["phone", "off"], environment: environment(rig, output: off)) == 0)
        #expect(off.out.get.joined() == "phone off")
    }

    @Test func phoneStatusNamesEachDevicesKindBeforeItsAddress() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        _ = try await rig.controller.map(mapRequest("app.example.com", "3000")).get()
        _ = try await rig.controller.phoneOn(port: nil).get()
        let enginePort = try #require(await rig.controller.status().engine?.port)
        for device in ["192.168.1.30", "192.168.1.31"] {
            let url = try await rig.controller.phonePairing().get()
            #expect(rig.http.pair(enginePort: enginePort, token: String(url.split(separator: "/").last!), device: device))
        }
        rig.http.label(enginePort: enginePort, device: "192.168.1.30", PhoneDeviceLabel(kind: .android, model: "Pixel 8"))
        await rig.controller.refreshPhone()

        let output = Output()
        #expect(await PXSCLI.run(["phone", "status"], environment: environment(rig, output: output)) == 0)
        #expect(output.out.get.joined().contains("devices: Android (Pixel 8) · 192.168.1.30, 192.168.1.31"))
    }

    @Test func aDeviceLineFromTheSocketIsCleanedAgain() {
        #expect(PXSCLI.deviceText(.object(["address": .string("192.168.1.30"), "kind": .string("iPad")])) == "iPad · 192.168.1.30")
        #expect(PXSCLI.deviceText(.object(["address": .string("192.168.1.30"), "kind": .string("android"),
                                           "model": .string("Pixel\n8")])) == "Android · 192.168.1.30")
        #expect(PXSCLI.deviceText(.object(["address": .string("192.168.1.30"), "kind": .string("other")])) == "192.168.1.30")
        #expect(PXSCLI.deviceText(.object(["address": .string("192.168.1.30"), "kind": .string("toaster")])) == "192.168.1.30")
    }

    @Test func phoneOnWhileOffExitsWithItsOwnCode() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let output = Output()
        #expect(await PXSCLI.run(["phone", "on"], environment: environment(rig, output: output)) == 46)
    }
}

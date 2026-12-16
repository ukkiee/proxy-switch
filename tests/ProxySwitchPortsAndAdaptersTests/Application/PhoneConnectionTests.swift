import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication

@Suite struct PhoneConnectionTests {
    static func on(_ rig: Rig) async throws {
        _ = await rig.controller.start()
        _ = try await rig.controller.map(mapRequest("app.example.com", "3000")).get()
    }

    static func phoneRequests(_ rig: Rig) -> [HTTPRequest] {
        rig.http.requests.get.filter { $0.url.path.contains("/admin/phone") }
    }

    @Test func itOpensOnlyWhileRoutingIsOn() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let result = await rig.controller.phoneOn(port: nil)
        #expect(result.failureKind == .phoneNeedsRouting)
        #expect(Self.phoneRequests(rig).isEmpty)
        #expect(await rig.controller.status().phone == nil)
    }

    @Test func itOpensOnTheMacsPrivateAddressAtTheDefaultPort() async throws {
        let rig = Rig()
        try await Self.on(rig)
        let phone = try await rig.controller.phoneOn(port: nil).get()
        #expect(phone.state == .open)
        #expect(phone.address == "192.168.1.20")
        #expect(phone.port == 9117)
        #expect(phone.pacURL == "http://192.168.1.20:9117/proxy.pac")
        let put = try #require(Self.phoneRequests(rig).first { $0.method == "PUT" })
        let body = try JSONDecoder().decode(PhoneOpenRequest.self, from: try #require(put.body))
        #expect(body == PhoneOpenRequest(address: "192.168.1.20", port: 9117, devices: []))
        #expect(put.url.host == "127.0.0.1")
    }

    @Test(arguments: [nil, "8.8.8.8", "100.64.0.1", "172.32.0.1"] as [String?])
    func aMacWithoutAPrivateAddressDoesNotOpen(address: String?) async throws {
        let rig = Rig()
        rig.lan.set(address)
        try await Self.on(rig)
        #expect(await rig.controller.phoneOn(port: nil).failureKind == .phoneNoNetwork)
        #expect(Self.phoneRequests(rig).isEmpty)
    }

    @Test(arguments: [80, 1023, 49152, 65535])
    func aPortOutsideTheFixedRangeIsAUsageError(port: Int) async throws {
        let rig = Rig()
        try await Self.on(rig)
        #expect(await rig.controller.phoneOn(port: port).failureKind == .usage)
    }

    @Test func aPortAnotherProcessListensOnIsReportedAndNotSwapped() async throws {
        let rig = Rig(listening: [ListeningSocket(port: 9117, address: .wildcard, pid: 777, process: "devserver", directory: nil)])
        try await Self.on(rig)
        #expect(await rig.controller.phoneOn(port: nil).failureKind == .phonePortInUse)
        #expect(Self.phoneRequests(rig).isEmpty)
        #expect(await rig.controller.status().phone == nil)
        // Only on loopback: no clash with the LAN address.
        let loopbackOnly = Rig(listening: [ListeningSocket(port: 9117, address: .loopback, pid: 777, process: "devserver", directory: nil)])
        try await Self.on(loopbackOnly)
        #expect(try await loopbackOnly.controller.phoneOn(port: nil).get().port == 9117)
    }

    @Test func theEngineRefusingThePortIsPortInUse() async throws {
        let rig = Rig()
        rig.http.takenPhonePorts.with { _ = $0.insert(9200) }
        try await Self.on(rig)
        #expect(await rig.controller.phoneOn(port: 9200).failureKind == .phonePortInUse)
        #expect(await rig.controller.status().phone == nil)
    }

    @Test func thePairingCodeReachesTheScreenButNeverTheSocket() async throws {
        let rig = Rig()
        try await Self.on(rig)
        _ = try await rig.controller.phoneOn(port: nil).get()
        let url = try await rig.controller.phonePairing().get()
        let token = try #require(url.split(separator: "/").last.map(String.init))
        #expect(url == "http://192.168.1.20:9117/pair/\(token)")
        let status = await rig.controller.status()
        #expect(status.phone?.pairURL == url)
        #expect(!status.json.line().contains(token))
        let service = ControlService(controller: rig.controller)
        for command in ["status", "phone.status"] {
            guard case .success(let answer) = await service.handle(ControlRequest(command: command)) else {
                Issue.record("\(command) failed")
                continue
            }
            #expect(!answer.line().contains(token), "\(command)")
        }
    }

    @Test func aPairedDeviceShowsAfterARefreshAndCanBeDisconnected() async throws {
        let rig = Rig()
        try await Self.on(rig)
        _ = try await rig.controller.phoneOn(port: nil).get()
        let url = try await rig.controller.phonePairing().get()
        let enginePort = try #require(await rig.controller.status().engine?.port)
        #expect(rig.http.pair(enginePort: enginePort, token: String(url.split(separator: "/").last!), device: "192.168.1.30"))
        await rig.controller.refreshPhone()
        let phone = try #require(await rig.controller.status().phone)
        #expect(phone.devices == ["192.168.1.30"])
        #expect(phone.pairURL == nil)
        _ = try await rig.controller.phoneDisconnect("192.168.1.30").get()
        #expect(await rig.controller.status().phone?.devices == [])
    }

    /// The new engine starts while the old one still holds the port: the
    /// devices move over only after the old one stopped.
    @Test func aRuleChangeThatRestartsTheEngineKeepsTheDevices() async throws {
        let rig = Rig()
        try await Self.on(rig)
        _ = try await rig.controller.phoneOn(port: nil).get()
        let url = try await rig.controller.phonePairing().get()
        let first = try #require(rig.launcher.last)
        #expect(rig.http.pair(enginePort: first.ready!.port, token: String(url.split(separator: "/").last!), device: "192.168.1.30"))

        _ = try await rig.controller.map(mapRequest("api.example.com", "4000")).get()
        let second = try #require(rig.launcher.last)
        #expect(second.ready?.port != first.ready?.port)
        #expect(first.process.hasEnded)
        let status = await rig.controller.status()
        #expect(status.power == .on)
        #expect(status.phone?.state == .open)
        #expect(status.phone?.devices == ["192.168.1.30"])
        #expect(rig.http.phones.get[second.ready!.port]?.devices == ["192.168.1.30"])
        #expect(status.phoneEnded == nil)
    }

    /// What a device showed on its setup page lives in the engine's memory
    /// only, so it moves to the new engine with the devices.
    @Test func aRuleChangeThatRestartsTheEngineKeepsWhatEachDeviceIs() async throws {
        let rig = Rig()
        try await Self.on(rig)
        _ = try await rig.controller.phoneOn(port: nil).get()
        let url = try await rig.controller.phonePairing().get()
        let first = try #require(rig.launcher.last)
        #expect(rig.http.pair(enginePort: first.ready!.port, token: String(url.split(separator: "/").last!), device: "192.168.1.30"))
        let pixel = PhoneDeviceLabel(kind: .android, model: "Pixel 8")
        rig.http.label(enginePort: first.ready!.port, device: "192.168.1.30", pixel)
        await rig.controller.refreshPhone()
        #expect(await rig.controller.status().phone?.labels == ["192.168.1.30": pixel])

        _ = try await rig.controller.map(mapRequest("api.example.com", "4000")).get()
        let second = try #require(rig.launcher.last)
        #expect(first.process.hasEnded)
        let put = try #require(Self.phoneRequests(rig).last { $0.method == "PUT" && $0.url.port == second.ready?.port })
        let body = try JSONDecoder().decode(PhoneOpenRequest.self, from: try #require(put.body))
        #expect(body.labels == ["192.168.1.30": pixel])
        #expect(await rig.controller.status().phone?.labels == ["192.168.1.30": pixel])

        _ = try await rig.controller.phoneDisconnect("192.168.1.30").get()
        #expect(await rig.controller.status().phone?.labels == [:])
    }

    /// `devices` keeps its shape; `deviceDetails` adds the kind and model
    /// of each, in the same order, and only the address for one not known.
    @Test func theJSONAddsEachDevicesKindNextToTheAddressList() {
        let phone = PhoneStatus(state: .open, address: "192.168.1.20", port: 9117, devices: ["192.168.1.30", "192.168.1.31", "192.168.1.32"],
                                labels: ["192.168.1.30": PhoneDeviceLabel(kind: .iPhone, model: nil),
                                         "192.168.1.32": PhoneDeviceLabel(kind: .android, model: "Pixel 8"),
                                         "192.168.1.99": PhoneDeviceLabel(kind: .iPad, model: nil)])
        #expect(phone.json["devices"] == .array([.string("192.168.1.30"), .string("192.168.1.31"), .string("192.168.1.32")]))
        #expect(phone.json["deviceDetails"] == .array([
            .object(["address": .string("192.168.1.30"), "kind": .string("iPhone")]),
            .object(["address": .string("192.168.1.31")]),
            .object(["address": .string("192.168.1.32"), "kind": .string("android"), "model": .string("Pixel 8")]),
        ]))
        #expect(phone.labels.keys.sorted() == ["192.168.1.30", "192.168.1.32"])
    }

    @Test func aPortTakenDuringARestartEndsThePhoneConnectionAndSaysSo() async throws {
        let rig = Rig()
        try await Self.on(rig)
        _ = try await rig.controller.phoneOn(port: nil).get()
        rig.http.takenPhonePorts.with { _ = $0.insert(9117) }
        _ = try await rig.controller.map(mapRequest("api.example.com", "4000")).get()
        let status = await rig.controller.status()
        #expect(status.power == .on)
        #expect(status.phone == nil)
        #expect(status.phoneEnded == .reopenFailed)
    }

    @Test func turningRoutingOffClosesItAndTurningOnAgainDoesNotReopenIt() async throws {
        let rig = Rig()
        try await Self.on(rig)
        _ = try await rig.controller.phoneOn(port: nil).get()
        _ = await rig.controller.turnOff()
        #expect(await rig.controller.status().phone == nil)
        _ = try await rig.controller.turnOn(project: nil, autoOff: nil).get()
        #expect(await rig.controller.status().phone == nil)
        let live = try #require(rig.launcher.last?.ready?.port)
        #expect(rig.http.phones.get[live] == nil)
    }

    @Test func aNetworkChangeToAnotherAddressClosesItForGood() async throws {
        let rig = Rig()
        try await Self.on(rig)
        _ = try await rig.controller.phoneOn(port: nil).get()
        rig.lan.set("192.168.7.40")
        let status = await rig.controller.recheck()
        #expect(status.phone == nil)
        #expect(status.phoneEnded == .networkChanged)
        #expect(Self.phoneRequests(rig).last?.method == "DELETE")
        // Back on the first network: it stays closed until turned on by hand.
        rig.lan.set("192.168.1.20")
        #expect(await rig.controller.recheck().phone == nil)
    }

    @Test func aNetworkChangeOnTheSameAddressAndRouterKeepsIt() async throws {
        let rig = Rig()
        try await Self.on(rig)
        _ = try await rig.controller.phoneOn(port: nil).get()
        #expect(await rig.controller.recheck().phone?.state == .open)
        #expect(Self.phoneRequests(rig).last?.method != "DELETE")
    }

    /// Another LAN that hands out the same addresses: the Mac gets its
    /// address back, the router is another one.
    @Test(arguments: [
        RouterReading.found(LANRouter(address: FakeLAN.homeRouter.address, hardwareAddress: "02:00:00:00:00:02")),
        RouterReading.found(LANRouter(address: "192.168.1.254", hardwareAddress: FakeLAN.homeRouter.hardwareAddress)),
    ])
    func aNetworkChangeToAnotherRouterOnTheSameAddressClosesIt(router: RouterReading) async throws {
        let rig = Rig()
        try await Self.on(rig)
        _ = try await rig.controller.phoneOn(port: nil).get()
        rig.lan.setRouter(router)
        let status = await rig.controller.recheck()
        #expect(status.phone == nil)
        #expect(status.phoneEnded == .networkChanged)
        #expect(Self.phoneRequests(rig).last?.method == "DELETE")
        // The first router back: it stays closed until turned on by hand.
        rig.lan.setRouter(.found(FakeLAN.homeRouter))
        #expect(await rig.controller.recheck().phone == nil)
    }

    /// Its own kind, apart from `phoneNoNetwork`: the network is private,
    /// and trying again a moment later may read the router.
    @Test func aRouterThatCannotBeReadDoesNotOpen() async throws {
        let rig = Rig()
        rig.lan.setRouter(.unreadable("no IPv4 router in the default route"))
        try await Self.on(rig)
        #expect(await rig.controller.phoneOn(port: nil).failureKind == .phoneRouterUnreadable)
        #expect(Self.phoneRequests(rig).isEmpty)
        #expect(await rig.controller.status().phone == nil)
    }

    @Test func aRouterThatCannotBeReadOnTheSameAddressClosesItAndSaysSo() async throws {
        let rig = Rig()
        try await Self.on(rig)
        _ = try await rig.controller.phoneOn(port: nil).get()
        rig.lan.setRouter(.unreadable("no ARP entry for the router"))
        let status = await rig.controller.recheck()
        #expect(status.phone == nil)
        #expect(status.phoneEnded == .routerUnreadable)
        #expect(Self.phoneRequests(rig).last?.method == "DELETE")
        // The same router back: it stays closed until turned on by hand.
        rig.lan.setRouter(.found(FakeLAN.homeRouter))
        #expect(await rig.controller.recheck().phone == nil)
    }

    @Test func aNewAddressWithARouterThatCannotBeReadIsANetworkChange() async throws {
        let rig = Rig()
        try await Self.on(rig)
        _ = try await rig.controller.phoneOn(port: nil).get()
        rig.lan.set("192.168.7.40")
        rig.lan.setRouter(.unreadable("no ARP entry for the router"))
        #expect(await rig.controller.recheck().phoneEnded == .networkChanged)
    }

    /// A code used between reading the old engine's state and stopping it
    /// looked unused to the Controller; it must not work a second time.
    @Test func aCodeUsedDuringARestartIsNotCarriedToTheNewEngine() async throws {
        let rig = Rig()
        try await Self.on(rig)
        _ = try await rig.controller.phoneOn(port: nil).get()
        let url = try await rig.controller.phonePairing().get()
        let token = String(url.split(separator: "/").last!)
        let first = try #require(rig.launcher.last?.ready?.port)
        rig.http.afterPhoneRead.with { $0 = { enginePort in
            if enginePort == first { _ = rig.http.pair(enginePort: first, token: token, device: "192.168.1.30") }
        } }
        _ = try await rig.controller.map(mapRequest("api.example.com", "4000")).get()
        rig.http.afterPhoneRead.with { $0 = nil }
        let second = try #require(rig.launcher.last?.ready?.port)
        #expect(second != first)
        #expect(rig.http.phones.get[second]?.token == nil)
        #expect(!rig.http.pair(enginePort: second, token: token, device: "192.168.1.31"))
        let phone = try #require(await rig.controller.status().phone)
        #expect(phone.state == .open)
        #expect(phone.pairURL == nil)
    }

    @Test func onWithNothingRoutedWaitsAndOpensWhenARuleRoutes() async throws {
        let rig = Rig()
        try await Self.on(rig)
        let rule = try #require(await rig.controller.status().rules.first)
        _ = try await rig.controller.setEnabled(rule.id, false).get()
        #expect(await rig.controller.status().engine == nil)
        let waiting = try await rig.controller.phoneOn(port: nil).get()
        #expect(waiting.state == .waiting)
        _ = try await rig.controller.setEnabled(rule.id, true).get()
        let engine = try #require(rig.launcher.last?.ready?.port)
        #expect(await rig.controller.status().phone?.state == .open)
        #expect(rig.http.phones.get[engine]?.port == 9117)
    }
}

extension Result {
    var failureKind: ControlErrorKind? {
        if case .failure(let error) = self { return (error as? ControlError)?.kind }
        return nil
    }
}

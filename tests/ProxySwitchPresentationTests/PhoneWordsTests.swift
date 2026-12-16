import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

@Suite struct PhoneWordsTests {
    func header(_ status: ControllerStatus) -> HeaderModel {
        HeaderModel(AppSituation(status: status, certificate: .ready))
    }

    @Test func theFirstScreenSaysThePhoneConnectionIsOnAndHowManyDevices() {
        var status = ControllerStatus(power: .on, rules: [])
        #expect(header(status).phoneLine == nil)
        status.phone = PhoneStatus(state: .open, address: "192.168.0.10", port: 9117, devices: ["192.168.0.31", "192.168.0.47"])
        let line = Language.$current.withValue(.english) { header(status).phoneLine }
        #expect(line == "Phone connection on · 2 devices")
        let korean = Language.$current.withValue(.korean) { header(status).phoneLine }
        #expect(korean == "휴대폰 연결 켜짐 · 기기 2대")
    }

    @Test func aConnectionThatClosedOnItsOwnSaysWhy() {
        var status = ControllerStatus(power: .on, rules: [])
        status.phoneEnded = .networkChanged
        #expect(Language.$current.withValue(.english) { header(status).phoneLine } == "The network changed, so the phone connection closed")
        status.phoneEnded = .reopenFailed
        #expect(Language.$current.withValue(.english) { header(status).phoneLine }?.contains("port") == true)
    }

    @Test func eachPhoneFailureHasItsOwnWords() {
        let words = [ControlErrorKind.phoneNeedsRouting, .phoneNoNetwork, .phonePortInUse].map { Copy.failure($0) }
        #expect(Set(words).count == 3)
        #expect(!words.contains(Copy.failure(.internalFailure)))
    }
}

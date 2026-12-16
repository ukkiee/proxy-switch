import Foundation
import ProxySwitchCore
import ProxySwitchEngine
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication
@testable import ProxySwitchCLI

/// A CA in its last days, through the Controller and `pxs doctor`. The
/// Controller reads the wall clock, so the CA is made to end ten and a half
/// days from now: ten whole days left however long the test takes.
@Suite(.serialized) struct CertificateExpiryCLITests {
    final class Output: Sendable {
        let out = Shared<[String]>([])
    }

    func rigWithCAEndingSoon() throws -> Rig {
        let folder = shortTemporaryFolder() + "/ca"
        let made = Date().addingTimeInterval(-CertificateAuthority.lifetime + 10.5 * 24 * 3600)
        _ = try CertificateAuthority.create(in: folder, now: made)
        let rig = Rig()
        let pem = String(decoding: try LocalFileSystem().read(CertificateAuthority.certificatePath(in: folder)), as: UTF8.self)
        rig.fs.put(rig.paths.caCertificate, pem)
        return rig
    }

    func environment(_ rig: Rig, _ output: Output) -> CLIEnvironment {
        let service = ControlService(controller: rig.controller)
        return CLIEnvironment(
            send: { request in .success(blockingAwait { await service.handle(request) }) },
            ownerIsListening: { true }, launchApp: nil, clock: ScaledClock(),
            readFile: { _ in .failure(ControlError(.usage, "no such file")) },
            restoreWithoutOwner: { .success(RestoreSummary(.success(.empty))) }, runHost: { _ in 0 },
            listeningPorts: FakeListeningPorts(.success([])),
            out: { line in output.out.with { $0.append(line) } }, err: { _ in })
    }

    @Test func anExpiringCADoesNotStopTurningOn() async throws {
        let rig = try rigWithCAEndingSoon()
        #expect(CertificateInspector(fileSystem: rig.fs, trust: FakeTrust(answer: .trustedForSSL), paths: rig.paths).status() == .expiringSoon(daysLeft: 10))
        _ = await rig.controller.start()
        let (_, _, status) = try await rig.controller.map(mapRequest("app.example.com", "3000")).get()
        #expect(status.power == .on)
    }

    @Test func doctorGivesTheDaysLeftAndStillExitsZero() async throws {
        let rig = try rigWithCAEndingSoon()
        _ = await rig.controller.start()

        let json = Output()
        #expect(await PXSCLI.run(["doctor", "--json"], environment: environment(rig, json)) == 0)
        let report = try JSONDecoder().decode(JSONValue.self, from: Data(json.out.get.joined(separator: "\n").utf8))
        #expect(report["certificates"] == .object(["ready": .bool(true), "expiringSoon": .bool(true), "daysLeft": .int(10)]))

        let human = Output()
        #expect(await PXSCLI.run(["doctor"], environment: environment(rig, human)) == 0)
        let lines = human.out.get.joined(separator: "\n").split(separator: "\n").map(String.init)
        #expect(lines.last?.hasPrefix("certificate expires in 10 days; make a new one with Renew in the Proxy Switch panel") == true)
    }

    @Test func doctorSaysNothingOfAnEndFarOff() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let human = Output()
        #expect(await PXSCLI.run(["doctor"], environment: environment(rig, human)) == 0)
        #expect(!human.out.get.joined().contains("certificate expires"))
        let json = Output()
        #expect(await PXSCLI.run(["doctor", "--json"], environment: environment(rig, json)) == 0)
        let report = try JSONDecoder().decode(JSONValue.self, from: Data(json.out.get.joined(separator: "\n").utf8))
        #expect(report["certificates"] == .object(["ready": .bool(true), "expiringSoon": .bool(false)]))
    }

    @Test func theDoctorLineWordsTheLastDays() {
        let line = { (days: Int) in
            PXSCLI.certificateExpiryLine(.object(["ready": .bool(true), "expiringSoon": .bool(true), "daysLeft": .int(days)]))
        }
        #expect(line(1)?.hasPrefix("certificate expires in 1 day;") == true)
        #expect(line(0)?.hasPrefix("certificate expires within 24 hours;") == true)
        #expect(PXSCLI.certificateExpiryLine(.object(["ready": .bool(true), "expiringSoon": .bool(false)])) == nil)
    }
}

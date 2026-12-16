import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication
@testable import ProxySwitchCLI

/// The written lengths of `pxs on --for` and the socket's `autoOff`:
/// none, or 1 minute to 24 hours as hours then minutes.
@Suite struct AutoOffGrammarTests {
    @Test(arguments: [
        ("none", nil), ("1m", 1), ("30m", 30), ("90m", 90), ("2h", 120), ("1h30m", 90), ("1h0m", 60), ("24h", 1440), ("1440m", 1440),
        ("0h1m", 1), ("08h", 480),
    ] as [(String, Int?)])
    func accepted(_ text: String, minutes: Int?) throws {
        let setting = try #require(AutoOffSetting(parsing: text))
        #expect(setting == (minutes.map { .after(AutoOffLength(minutes: $0)!) } ?? .never))
    }

    @Test(arguments: ["", "0m", "0h", "0h0m", "25h", "24h1m", "1441m", "30", "1h30", "h", "m", "hm", "1.5h", "-1h", "+1h", "2H", "2 h", " 2h",
                      "1m1h", "1h1h", "1m1m", "Never", "None", "99999999999999999999h", "9223372036854775807m"])
    func refused(_ text: String) {
        #expect(AutoOffSetting(parsing: text) == nil)
    }

    /// The app's menu, as the design names it: never, 30 minutes, 1, 2, 4 and 8 hours.
    @Test func theAppOffersTheDesignedChoices() {
        #expect(AutoOffSetting.choices.map(\.text) == ["none", "30m", "1h", "2h", "4h", "8h"])
        for choice in AutoOffSetting.choices { #expect(AutoOffSetting(parsing: choice.text) == choice) }
    }

    @Test func onTakesForAndRefusesABadLengthBeforeAskingTheApp() throws {
        #expect(try CLIParser.parse(["on", "--for", "1h30m"]).command
            == .on(projectFile: nil, allowRemote: false, allowHeaders: false, autoOff: .after(AutoOffLength(minutes: 90)!)))
        #expect(try CLIParser.parse(["on", "--for", "none", "--config", "p.json"]).command
            == .on(projectFile: "p.json", allowRemote: false, allowHeaders: false, autoOff: .never))
        #expect(try CLIParser.parse(["on"]).command == .on(projectFile: nil, allowRemote: false, allowHeaders: false, autoOff: nil))
        for arguments in [["on", "--for"], ["on", "--for", "25h"], ["on", "--for", "2h", "--for", "3h"], ["map", "a.example.com", "3000", "--for", "1h"]] {
            #expect(throws: ControlError.self) { _ = try CLIParser.parse(arguments) }
            do { _ = try CLIParser.parse(arguments) } catch { #expect(error.kind == .usage) }
        }
    }

    @Test func theStatusLineSaysTheMinutesLeftRoundedUp() {
        let line = { (timer: JSONValue, done: Bool) in
            PXSCLI.statusLine(.object(["power": .string(timer == .null ? "off" : "on"), "rules": .array([]), "autoOff": timer,
                                       "turnedOffByTimer": .bool(done)]))
        }
        let timer = { (seconds: Int) in JSONValue.object(["lengthMinutes": .int(120), "remainingSeconds": .int(seconds)]) }
        #expect(line(timer(7200), false) == "on · 0/0 rules on · nothing routed · auto off in 2h")
        #expect(line(timer(4301), false) == "on · 0/0 rules on · nothing routed · auto off in 1h12m")
        #expect(line(timer(59), false) == "on · 0/0 rules on · nothing routed · auto off in 1m")
        #expect(line(.null, true) == "off · 0/0 rules on · turned off by the auto-off timer")
        #expect(line(.null, false) == "off · 0/0 rules on")
    }
}

/// `pxs on --for` against an in-process Controller over fakes, one at a
/// time for the reason `CLIRunTests` gives.
@Suite(.serialized) struct AutoOffCLIRunTests {
    final class Seen: Sendable {
        let out = Shared<[String]>([])
        let requests = Shared<[ControlRequest]>([])
    }

    func environment(_ rig: Rig, _ seen: Seen) -> CLIEnvironment {
        let service = ControlService(controller: rig.controller)
        return CLIEnvironment(
            send: { request in
                seen.requests.with { $0.append(request) }
                return .success(blockingAwait { await service.handle(request) })
            },
            ownerIsListening: { true }, launchApp: nil, clock: ScaledClock(),
            readFile: { _ in .failure(ControlError(.usage, "no such file")) },
            restoreWithoutOwner: { .success(RestoreSummary(.success(.empty))) }, runHost: { _ in 0 },
            listeningPorts: FakeListeningPorts(.success([])),
            out: { line in seen.out.with { $0.append(line) } }, err: { _ in })
    }

    @Test func onForStartsTheTimerAndStatusShowsIt() async throws {
        let rig = Rig(rules: [localRule("r-1", "app.example.com")], clock: ManualClock())
        _ = await rig.controller.start()
        let seen = Seen()
        #expect(await PXSCLI.run(["on", "--for", "2h"], environment: environment(rig, seen)) == 0)
        #expect(seen.requests.get.first?.arguments["autoOff"] == .string("2h"))
        #expect(seen.out.get == ["on · 1/1 rules on · app.example.com · auto off in 2h"])

        let json = Seen()
        #expect(await PXSCLI.run(["status", "--json"], environment: environment(rig, json)) == 0)
        let status = try JSONDecoder().decode(JSONValue.self, from: Data(json.out.get.joined().utf8))
        #expect(status["autoOff"] == .object(["lengthMinutes": .int(120), "remainingSeconds": .int(7200)]))
        #expect(status["turnedOffByTimer"] == .bool(false))

        #expect(await PXSCLI.run(["on", "--for", "none"], environment: environment(rig, Seen())) == 0)
        #expect(await rig.controller.status().autoOff == nil)
    }

    @Test func aBadLengthExits40WithoutAskingTheApp() async {
        let rig = Rig(clock: ManualClock())
        _ = await rig.controller.start()
        let seen = Seen()
        #expect(await PXSCLI.run(["on", "--for", "25h"], environment: environment(rig, seen)) == 40)
        #expect(seen.requests.get.isEmpty)
        #expect(await rig.controller.status().power == .off)
    }

    @Test func theSocketRefusesALengthPxsWouldRefuse() async {
        let rig = Rig(clock: ManualClock())
        _ = await rig.controller.start()
        let service = ControlService(controller: rig.controller)
        for value in [JSONValue.string("0m"), .string("1h30"), .int(60)] {
            let response = await service.handle(ControlRequest(command: "on", arguments: ["autoOff": value]))
            guard case .failure(let error) = response else { Issue.record("accepted \(value)"); continue }
            #expect(error.kind == .usage)
        }
        #expect(await rig.controller.status().power == .off)
    }
}

import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication
@testable import ProxySwitchCLI

/// `pxs ports` reads the ports itself and asks an owner only for its status.
@Suite struct PortsCLITests {
    final class Seen: Sendable {
        let out = Shared<[String]>([])
        let err = Shared<[String]>([])
        let requests = Shared<[String]>([])
        let launches = Shared(0)
    }

    static let sockets = [
        ListeningSocket(port: 5173, address: .loopback, pid: 12, process: "node", directory: "/work/shop"),
        ListeningSocket(port: 3000, address: .wildcard, pid: 11, process: "node", directory: "/work/web"),
        ListeningSocket(port: 5000, address: .wildcard, pid: 2, process: "ControlCenter", directory: "/"),
        ListeningSocket(port: 8081, address: .other, pid: 13, process: "node", directory: "/work/lan"),
        ListeningSocket(port: 61000, address: .loopback, pid: 14, process: "pxs", directory: "/work/web"),
    ]

    /// An owner whose engine listens on 61000 and whose rule sends to 3000.
    static var status: ControllerStatus {
        ControllerStatus(power: .on, engine: EngineInfo(pid: 14, port: 61000, pacURL: "http://127.0.0.1:61000/x.pac", engineID: "e", hosts: ["app.example.com"],
                                                        ruleIDs: ["web"], checkedURL: "", appliedServices: [], failedServices: []),
                         rules: [Rule(id: "web", match: .pattern("app.example.com", stripPath: false), target: .local(port: 3000))])
    }

    enum Owner { case none, answers, silent }

    func environment(_ seen: Seen, owner: Owner, scan: Result<[ListeningSocket], ListeningScanFailure> = .success(sockets)) -> CLIEnvironment {
        CLIEnvironment(
            send: { request in
                seen.requests.with { $0.append(request.command) }
                switch owner {
                case .none: return .failure(.noOwner)
                case .silent: return .failure(.failed("timed out"))
                case .answers: return .success(.success(Self.status.json))
                }
            },
            ownerIsListening: { owner != .none },
            launchApp: { seen.launches.with { $0 += 1 }; return true },
            clock: ScaledClock(),
            readFile: { _ in .failure(ControlError(.usage, "no files here")) },
            restoreWithoutOwner: { .success(RestoreSummary(.success(.empty))) },
            runHost: { _ in 0 },
            listeningPorts: FakeListeningPorts(scan),
            out: { line in seen.out.with { $0.append(line) } },
            err: { line in seen.err.with { $0.append(line) } })
    }

    @Test func parses() throws {
        #expect(try CLIParser.parse(["ports"]).command == .ports(all: false))
        #expect(try CLIParser.parse(["ports", "--all", "--json"]) == CLIInvocation(command: .ports(all: true), json: true))
        #expect(throws: ControlError.self) { _ = try CLIParser.parse(["ports", "3000"]) }
        #expect(throws: ControlError.self) { _ = try CLIParser.parse(["ports", "--everything"]) }
    }

    @Test func withoutAnOwnerListsProjectServersAndOpensNothing() async {
        let seen = Seen()
        #expect(await PXSCLI.run(["ports"], environment: environment(seen, owner: .none)) == 0)
        #expect(seen.out.get == ["3000 · node · web\n5173 · node · shop"])
        #expect(seen.requests.get.isEmpty)
        #expect(seen.launches.get == 0)
        // No owner, so no engine of this settings folder: nothing is left out for it.
        let all = Seen()
        #expect(await PXSCLI.run(["ports", "--all"], environment: environment(all, owner: .none)) == 0)
        #expect(all.out.get.first?.hasSuffix("\n61000 · pxs · web") == true)
    }

    @Test func anOwnersStatusLeavesOutItsEngineAndMarksRules() async {
        let seen = Seen()
        #expect(await PXSCLI.run(["ports", "--all"], environment: environment(seen, owner: .answers)) == 0)
        #expect(seen.out.get == ["3000 · node · web · in rule web\n5000 · ControlCenter\n5173 · node · shop\n8081 · node · lan · not reachable at localhost"])
        #expect(seen.requests.get == ["status"])
        #expect(seen.launches.get == 0)
    }

    @Test func allAsJSON() async throws {
        let seen = Seen()
        #expect(await PXSCLI.run(["ports", "--all", "--json"], environment: environment(seen, owner: .answers)) == 0)
        let result = try JSONDecoder().decode(JSONValue.self, from: Data(seen.out.get.joined().utf8))
        #expect(result["rulesChecked"]?.bool == true)
        let ports = result["ports"]?.array ?? []
        #expect(ports.compactMap { $0["port"]?.int } == [3000, 5000, 5173, 8081])
        #expect(ports.first == .object([
            "port": .int(3000), "pid": .int(11), "process": .string("node"), "folder": .string("web"), "directory": .string("/work/web"),
            "localhost": .bool(true), "rules": .array([.string("web")]),
        ]))
        #expect(ports[1]["folder"] == .null)
        #expect(ports[3]["localhost"]?.bool == false)
    }

    @Test func aSilentOwnerLeavesRulesUnmarkedAndSaysSo() async throws {
        let seen = Seen()
        #expect(await PXSCLI.run(["ports"], environment: environment(seen, owner: .silent)) == 0)
        #expect(seen.out.get == ["3000 · node · web\n5173 · node · shop"])
        #expect(seen.err.get == ["pxs: the app did not answer; ports already in a rule are not marked"])
        let json = Seen()
        #expect(await PXSCLI.run(["ports", "--json"], environment: environment(json, owner: .silent)) == 0)
        let result = try JSONDecoder().decode(JSONValue.self, from: Data(json.out.get.joined().utf8))
        #expect(result["rulesChecked"]?.bool == false)
    }

    @Test func aFailedReadIsNotAnEmptyList() async throws {
        let seen = Seen()
        #expect(await PXSCLI.run(["ports"], environment: environment(seen, owner: .none, scan: .failure(.processListFailed(EPERM)))) == 49)
        #expect(seen.out.get.isEmpty)
        #expect(seen.err.get.first?.hasPrefix("pxs: the listening ports did not read") == true)
        let json = Seen()
        #expect(await PXSCLI.run(["ports", "--json"], environment: environment(json, owner: .none, scan: .failure(.processListFailed(EPERM)))) == 49)
        let result = try JSONDecoder().decode(JSONValue.self, from: Data(json.out.get.joined().utf8))
        #expect(result["ports"] == nil)
        #expect(result["error"]?["kind"]?.string == "internalFailure")
    }

    @Test func anEmptyListSaysWhatAllWouldAdd() async {
        let daemon = [ListeningSocket(port: 5000, address: .wildcard, pid: 2, process: "ControlCenter", directory: "/")]
        let seen = Seen()
        #expect(await PXSCLI.run(["ports"], environment: environment(seen, owner: .none, scan: .success(daemon))) == 0)
        #expect(seen.out.get == ["no listening ports in a project folder; pxs ports --all lists 1 more"])
        let none = Seen()
        #expect(await PXSCLI.run(["ports", "--all"], environment: environment(none, owner: .none, scan: .success([]))) == 0)
        #expect(none.out.get == ["no listening ports"])
    }
}

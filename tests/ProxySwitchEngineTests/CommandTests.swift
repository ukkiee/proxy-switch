import Testing
@testable import ProxySwitchEngine

@Suite struct CommandTests {
    @Test func parsesTheEngineCommand() throws {
        #expect(try PXSCommand.parse(["engine", "--config", "/c.json", "--ca-dir", "/ca", "--parent-pid", "42"])
                == .engine(config: "/c.json", caDirectory: "/ca", parentPID: 42, proxyRecord: nil))
        #expect(try PXSCommand.parse(["engine", "--ca-dir", "/ca", "--config", "/c.json"])
                == .engine(config: "/c.json", caDirectory: "/ca", parentPID: nil, proxyRecord: nil))
        #expect(try PXSCommand.parse(["engine", "--config", "/c.json", "--ca-dir", "/ca", "--parent-pid", "42", "--proxy-record", "/r.json"])
                == .engine(config: "/c.json", caDirectory: "/ca", parentPID: 42, proxyRecord: "/r.json"))
        #expect(try PXSCommand.parse(["ca", "create", "--ca-dir", "/ca"]) == .createCA(caDirectory: "/ca"))
    }

    @Test(arguments: [
        ["engine", "--config", "/c.json"],
        ["engine", "--config", "/c.json", "--ca-dir"],
        ["engine", "--config", "/c.json", "--ca-dir", "/ca", "--parent-pid", "1"],
        ["engine", "--config", "/c.json", "--ca-dir", "/ca", "--parent-pid", "abc"],
        ["engine", "--config", "/c.json", "--ca-dir", "/ca", "--config", "/d.json"],
        ["engine", "--config", "/c.json", "--ca-dir", "/ca", "--verbose"],
        ["engine", "--config", "/c.json", "--ca-dir", "/ca", "--proxy-record", "/r.json"],
        ["ca"],
        ["ca", "delete", "--ca-dir", "/ca"],
        ["map"],
        [],
    ])
    func refusesAnythingElse(_ arguments: [String]) {
        #expect(throws: PXSCommand.UsageError.self) { try PXSCommand.parse(arguments) }
    }

    @Test func anOwnerThatIsGoneGetsItsSettingsPutBackBeforeTheEngineStops() {
        var steps: [String] = []
        let shutdown = EngineShutdown(restore: { steps.append("restore") }, stopEngine: { steps.append("stop") })
        #expect(shutdown.run(.ownerGone) == .parentGone)
        #expect(steps == ["restore", "stop"])
    }

    @Test func aSignalFromTheOwnerStopsWithoutRestoring() {
        var steps: [String] = []
        let shutdown = EngineShutdown(restore: { steps.append("restore") }, stopEngine: { steps.append("stop") })
        #expect(shutdown.run(.signal) == .ok)
        #expect(steps == ["stop"])
    }
}

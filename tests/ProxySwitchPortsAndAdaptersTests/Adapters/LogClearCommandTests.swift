import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication
@testable import ProxySwitchCLI

/// `log.clear` through the socket's command layer and `pxs log clear`.
@Suite struct LogClearCommandTests {
    @Test func clearingAsksTheRunningEngineOnItsAdminPath() async throws {
        let rig = Rig(rules: [localRule("a", "a.example.com")])
        _ = await rig.controller.start()
        _ = try await rig.controller.turnOn().get()
        let service = ControlService(controller: rig.controller)
        let ready = try #require(rig.launcher.last?.ready)

        guard case .success(let result) = await service.handle(ControlRequest(command: "log.clear")) else {
            Issue.record("log.clear failed")
            return
        }
        #expect(result["cleared"]?.bool == true)
        let sent = rig.http.requests.get.filter { $0.method == "DELETE" }
        #expect(sent.map(\.url.absoluteString) == [ready.requestsURL])
        #expect(sent.allSatisfy { $0.route == .direct })
    }

    @Test func clearingTakesNoArguments() async {
        let rig = Rig(rules: [])
        let service = ControlService(controller: rig.controller)
        guard case .failure(let error) = await service.handle(ControlRequest(command: "log.clear", arguments: ["all": .bool(true)])) else {
            Issue.record("accepted an argument")
            return
        }
        #expect(error.kind == .usage)
        #expect(rig.http.requests.get.isEmpty)
    }

    /// The log lives in the engine: with none running there is nothing to clear.
    @Test func clearingWithNoEngineSucceedsAndSendsNothing() async {
        let rig = Rig(rules: [])
        _ = await rig.controller.start()
        guard case .success = await ControlService(controller: rig.controller).handle(ControlRequest(command: "log.clear")) else {
            Issue.record("log.clear failed with no engine")
            return
        }
        #expect(rig.http.requests.get.filter { $0.method == "DELETE" }.isEmpty)
    }

    @Test func theCLINamesItLogClear() throws {
        #expect(try CLIParser.parse(["log", "clear"]).command == .request(ControlRequest(command: "log.clear")))
        #expect(try CLIParser.parse(["log"]).command == .request(ControlRequest(command: "log")))
        #expect(ControlService.commands.contains("log.clear"))
        for arguments in [["log", "clear", "now"], ["log", "everything"], ["log", "clear", "--all"]] {
            #expect(throws: ControlError.self, "\(arguments)") { _ = try CLIParser.parse(arguments) }
        }
    }
}

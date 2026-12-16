import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

@Suite struct PortChipsTests {
    func socket(_ port: Int, _ folder: String, pid: Int32 = 100) -> ListeningSocket {
        ListeningSocket(port: port, address: .loopback, pid: pid, process: "node", directory: "/work/" + folder)
    }

    @Test func atMostTheLimitWithPortsWithoutARuleFirst() {
        let status = ControllerStatus(power: .off, rules: [rule("a", "app.example.com", .local(port: 3000))])
        let sockets = [socket(3000, "web"), socket(4000, "api"), socket(5173, "shop"), socket(6006, "book"), socket(8000, "mock")]
        let chips = PortChips.chips(.success(sockets), status: status)
        #expect(PortChips.limit == 3)
        #expect(chips.map(\.port) == [4000, 5173, 6006])
        #expect(chips.map(\.folder) == ["api", "shop", "book"])
        #expect(chips.first?.target == "localhost:4000")
        let few = PortChips.chips(.success([socket(3000, "web"), socket(4000, "api")]), status: status)
        #expect(few.map(\.port) == [4000, 3000])
        #expect(few.map(\.hasRule) == [false, true])
    }

    @Test func projectRulesAndTheEnginePortCount() {
        let engine = EngineInfo(pid: 9, port: 61000, pacURL: "", engineID: "e", hosts: [], ruleIDs: [], checkedURL: "", appliedServices: [],
                                failedServices: [])
        let status = ControllerStatus(power: .on, engine: engine, rules: [],
                                      projectRules: ProjectRules(path: "/work/pxs.json", rules: [rule("p", "app.example.com", .local(port: 4000))]))
        let chips = PortChips.chips(.success([socket(4000, "api"), socket(5173, "shop"), socket(61000, "web", pid: 9)]), status: status)
        #expect(chips.map(\.port) == [5173, 4000])
    }

    @Test func nothingWhenTheReadFailsOrNothingListens() {
        let status = ControllerStatus(power: .off, rules: [])
        #expect(PortChips.chips(.failure(.processListFailed(EPERM)), status: status).isEmpty)
        #expect(PortChips.chips(.success([]), status: status).isEmpty)
    }

    @Test func offeredOnlyWhileAServerTargetIsEmpty() {
        var form = RuleForm()
        #expect(form.suggestsTargetPorts)
        form.target = "  "
        #expect(form.suggestsTargetPorts)
        form.target = "3"
        #expect(!form.suggestsTargetPorts)
        form.target = ""
        form.targetMode = .passthrough
        #expect(!form.suggestsTargetPorts)
    }
}

import Foundation
import ProxySwitchControl
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

/// Findings 10 and 11: the header counts what the confirmed engine runs, says
/// when project rules are in force, and turns a local server that does not
/// answer into the problem state while the answer is fresh.
@Suite struct RunningStateTests {
    func engine(_ ids: [String]) -> EngineInfo {
        EngineInfo(pid: 1, port: 50001, pacURL: "http://127.0.0.1:50001/x.pac", engineID: "e", hosts: [], ruleIDs: ids, checkedURL: "",
                   appliedServices: [], failedServices: [])
    }

    @Test func theOnLineCountsTheConfirmedEnginesRules() {
        let rules = [rule("a", "a.example.com", .local(port: 3000)), rule("b", "b.example.com", .local(port: 3001))]
        var status = ControllerStatus(power: .on, engine: engine(["a"]), rules: rules)
        #expect(HeaderModel(AppSituation(status: status, certificate: .ready)).line == .plain(Copy.statusOn(activeRules: 1)))
        status.engine = engine(["a", "b", "p"])
        #expect(HeaderModel(AppSituation(status: status, certificate: .ready)).line == .plain(Copy.statusOn(activeRules: 3)))
    }

    @Test func projectRulesInForceGetAReadOnlyLine() {
        let project = ProjectRules(path: "/repo/pxs.json", rules: [rule("p", "p.example.com", .local(port: 5173))])
        let status = ControllerStatus(power: .on, engine: engine(["p"]), rules: [], projectRules: project)
        #expect(HeaderModel(AppSituation(status: status, certificate: .ready)).projectLine == Copy.projectRules(count: 1, path: "/repo/pxs.json"))
        #expect(HeaderModel(situation(.on)).projectLine == nil)
    }

    @Test func aLocalServerThatDoesNotAnswerIsAProblemWhileTheAnswerIsFresh() {
        let rules = [rule("a", "a.example.com", .local(port: 3000)), rule("r", "r.example.com", .remote("https://staging.example.com"))]
        let start = Date(timeIntervalSince1970: 1_000_000)
        var watch = LocalTargetWatch()
        watch.record(answers: ["http://localhost:3000/": false, "https://staging.example.com/": false], rules: rules)
        #expect(watch.down(at: start) == ["localhost:3000"])
        var situation = AppSituation(status: ControllerStatus(power: .on, engine: engine(["a", "r"]), rules: rules), certificate: .ready)
        situation.localServersDown = watch.down(at: start)
        #expect(situation.iconState == .problem)
        #expect(HeaderModel(situation).line == .problem(Copy.localServerDown(["localhost:3000"])))

        // Closed panel: the answer goes stale and the state clears.
        watch.panelClosed(at: start)
        #expect(watch.down(at: start.addingTimeInterval(LocalTargetWatch.staleAfter - 1)) == ["localhost:3000"])
        #expect(watch.down(at: start.addingTimeInterval(LocalTargetWatch.staleAfter)) == [])
        // A server that answers again clears it at once.
        watch.record(answers: ["http://localhost:3000/": true], rules: rules)
        #expect(watch.down(at: start) == [])
        // Off: nothing to warn about.
        situation.status.power = .off
        situation.localServersDown = ["localhost:3000"]
        #expect(situation.iconState == .off)
    }

    @Test func theSettingsNoteNamesTheMovedFileAndTheRefusedRule() {
        let read = ConfigRead.invalid(.invalidRules([RuleProblem(index: 1, id: "wide", reason: .pattern(.wildcardTooBroad("*.localhost")))]))
        let issue = ConfigIssue(kind: .setAside, detail: "x", movedTo: "/s/settings.json.bad-2", read: read)
        let text = Copy.configIssue(issue)
        #expect(text.contains("/s/settings.json.bad-2"))
        #expect(text.contains("규칙 wide: " + Copy.patternError(.wildcardTooBroad("*.localhost"))))
        let header = HeaderModel(AppSituation(status: ControllerStatus(power: .off, rules: [], configIssue: issue), certificate: .ready))
        #expect(header.configIssue == text)
    }
}

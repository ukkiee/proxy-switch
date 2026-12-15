import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

/// Findings 10 and 11: the header counts what the confirmed engine runs, says
/// when project rules are in force, and turns a local server that does not
/// answer into the problem state until it answers.
@Suite struct RunningStateTests {
    func engine(_ ids: [String]) -> EngineInfo {
        EngineInfo(pid: 1, port: 50001, pacURL: "http://127.0.0.1:50001/x.pac", engineID: "e", hosts: [], ruleIDs: ids, checkedURL: "",
                   appliedServices: [], failedServices: [])
    }

    @Test func theCountWhileOnIsTheConfirmedEnginesRules() {
        let rules = [rule("a", "a.example.com", .local(port: 3000)), rule("b", "b.example.com", .local(port: 3001))]
        var status = ControllerStatus(power: .on, engine: engine(["a"]), rules: rules)
        #expect(AppSituation(status: status, certificate: .ready).activeRuleCount == 1)
        status.engine = engine(["a", "b", "p"])
        #expect(AppSituation(status: status, certificate: .ready).activeRuleCount == 3)
        // On with no engine routes nothing, whatever the rules say.
        status.engine = nil
        #expect(AppSituation(status: status, certificate: .ready).activeRuleCount == 0)
        #expect(AppSituation(status: status, certificate: .ready).iconState == .on)
    }

    @Test func projectRulesInForceGetAReadOnlyLine() {
        let project = ProjectRules(path: "/repo/pxs.json", rules: [rule("p", "p.example.com", .local(port: 5173))])
        let status = ControllerStatus(power: .on, engine: engine(["p"]), rules: [], projectRules: project)
        #expect(HeaderModel(AppSituation(status: status, certificate: .ready)).projectLine == Copy.projectRules(count: 1, path: "/repo/pxs.json"))
        #expect(HeaderModel(situation(.on)).projectLine == nil)
    }

    @Test func aLocalServerThatDoesNotAnswerIsAProblemUntilItAnswers() {
        let rules = [rule("a", "a.example.com", .local(port: 3000)), rule("r", "r.example.com", .remote("https://staging.example.com"))]
        var watch = LocalTargetWatch()
        watch.record(answers: ["http://localhost:3000/": false, "https://staging.example.com/": false])
        #expect(watch.down(rules: rules) == ["localhost:3000"])
        var situation = AppSituation(status: ControllerStatus(power: .on, engine: engine(["a", "r"]), rules: rules), certificate: .ready)
        situation.localServersDown = watch.down(rules: rules)
        #expect(situation.iconState == .problem)
        #expect(HeaderModel(situation).problem == Copy.localServerDown(["localhost:3000"]))

        // A rule switched off has no server to miss.
        #expect(watch.down(rules: [rule("a", "a.example.com", .local(port: 3000), enabled: false)]) == [])

        // Closed panel: only the server found down is checked on, and its answer joins the rest.
        #expect(watch.downKeys(rules: rules) == ["http://localhost:3000/"])
        watch.update(answers: ["http://localhost:3000/": true])
        #expect(watch.down(rules: rules) == [])
        // Off: nothing to warn about.
        situation.status.power = .off
        situation.localServersDown = ["localhost:3000"]
        #expect(situation.iconState == .off)
    }

    @Test func theSettingsNoteNamesTheMovedFileAndTheRefusedRule() {
        let read = ConfigRead.invalid(.invalidRules([RuleProblem(index: 1, id: "wide", reason: .pattern(.wildcardTooBroad("*.localhost")))]))
        let issue = ConfigIssue(kind: .setAside, detail: "x", movedTo: "/s/settings.json.bad-2", read: read)
        Language.$current.withValue(.korean) {
            let text = Copy.configIssue(issue)
            #expect(text.contains("/s/settings.json.bad-2"))
            #expect(text.contains("규칙 wide: " + Copy.patternError(.wildcardTooBroad("*.localhost"))))
            let header = HeaderModel(AppSituation(status: ControllerStatus(power: .off, rules: [], configIssue: issue), certificate: .ready))
            #expect(header.configIssue == text)
        }
    }

    @Test func theIconPulsesFromTheMomentTheSwitchIsSet() {
        #expect(IconLooks.shown(.off, pendingPower: true) == .turningOn)
        #expect(IconLooks.shown(.on, pendingPower: false) == .turningOff)
        #expect(IconLooks.shown(.turningOn, pendingPower: false) == .turningOff)
        #expect(IconLooks.look(.turningOn).animates)
        #expect(IconLooks.look(.turningOff).animates)
        // Already where the switch points, or a problem that outlasts the switch: nothing to wait for.
        #expect(IconLooks.shown(.on, pendingPower: true) == .on)
        #expect(IconLooks.shown(.off, pendingPower: false) == .off)
        #expect(IconLooks.shown(.problem, pendingPower: true) == .problem)
        #expect(IconLooks.shown(.problem, pendingPower: false) == .problem)
        // The Controller's answer is in: its state, as it is.
        for state in IconState.allCases {
            #expect(IconLooks.shown(state, pendingPower: nil) == state)
        }
    }
}

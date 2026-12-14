import ProxySwitchControl
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

@Suite struct MenuBarTests {
    @Test(arguments: [(PowerState.off, IconState.off), (.turningOn, .turningOn), (.on, .on), (.problem, .problem)])
    func theIconFollowsThePower(power: PowerState, icon: IconState) {
        #expect(situation(power, problem: power == .problem ? .engineExited : nil).iconState == icon)
    }

    @Test func shapeAndColourChangeTogether() {
        let off = IconLooks.look(.off), turning = IconLooks.look(.turningOn), on = IconLooks.look(.on), problem = IconLooks.look(.problem)
        #expect(off.symbol != on.symbol && off.tint != on.tint)
        #expect(problem.symbol != on.symbol && problem.symbol != off.symbol && problem.tint == .orange)
        #expect(on.tint == .accent)
        #expect(off.dimmed && !on.dimmed && !problem.dimmed)
        #expect(turning.animates && !off.animates && !on.animates && !problem.animates)
        #expect(turning.symbol == off.symbol, "turning on keeps the outline")
    }

    @Test func lostTrustShowsAsAProblemButAFreshMacDoesNot() {
        #expect(situation(.on, certificate: .incomplete([.sslTrustMissing])).iconState == .problem)
        #expect(situation(.off, certificate: .incomplete([.certificateNotInKeychain, .sslTrustMissing])).iconState == .problem)
        let fresh = OnboardingGap.allCases
        #expect(situation(.off, certificate: .incomplete(fresh)).iconState == .off)
        #expect(situation(.off, certificate: .unreadable("keychain: -1")).iconState == .off)
        #expect(situation(.off, certificate: nil).iconState == .off)
    }

    @Test func theRuleCountShowsOnlyWhenAskedAndCountsEnabledRules() {
        let rules = [rule("a", "a.example.com", .local(port: 3000)), rule("b", "b.example.com", .local(port: 3001), enabled: false)]
        #expect(situation(.on, rules: rules).menuBarTitle(showRuleCount: false) == nil)
        #expect(situation(.on, rules: rules).menuBarTitle(showRuleCount: true) == "1")
    }

    @Test func everyProblemKindHasItsOwnWordsAndTheHeaderUsesThem() {
        var causes = Set<String>()
        for kind in Problem.Kind.allCases {
            let text = Copy.problem(kind)
            #expect(!text.cause.isEmpty && !text.action.isEmpty)
            causes.insert(text.cause)
            #expect(HeaderModel(situation(.problem, problem: kind)).line == .problem(text))
        }
        #expect(causes.count == Problem.Kind.allCases.count)
    }

    @Test func theStatusLineSaysWhereThingsStand() {
        let on = rule("a", "a.example.com", .local(port: 3000))
        let off = rule("b", "b.example.com", .local(port: 3001), enabled: false)
        #expect(HeaderModel(situation(.off)).line == .plain(Copy.statusOff))
        #expect(HeaderModel(situation(.off, rules: [off])).line == .plain(Copy.statusOffNoRules))
        #expect(HeaderModel(situation(.on, rules: [on, off])).line == .plain(Copy.statusOn(activeRules: 1)))
        #expect(HeaderModel(situation(.turningOn, rules: [on])).switchEnabled == false)
        #expect(HeaderModel(situation(.on, rules: [on], certificate: .incomplete([.sslTrustMissing]))).line == .problem(Copy.trustLost))
    }

    @Test func everyConfigIssueAndFailureKindHasWords() {
        let issues = ConfigIssue.Kind.allCases.map(Copy.configIssue)
        #expect(Set(issues).count == ConfigIssue.Kind.allCases.count)
        for kind in ControlErrorKind.allCases { #expect(!Copy.failure(kind).isEmpty) }
        let status = ControllerStatus(power: .off, rules: [], configIssue: ConfigIssue(kind: .rejectedEdit, detail: "x"))
        #expect(HeaderModel(AppSituation(status: status, certificate: .ready)).configIssue == Copy.configIssue(.rejectedEdit))
    }
}

@Suite struct RuleRowTests {
    @Test func rowsCarryTheSourceTheTargetAndTheDot() {
        let rules = [
            rule("a", "app.example.com", .local(port: 3000)),
            rule("b", "api.example.com", .remote("https://staging.example.com"), source: .cli),
            rule("c", "*.cdn.example.com", .passthrough, enabled: false),
            rule("d", "web.example.com", .local(port: 4000)),
            Rule(id: "e", match: .regex("https://x\\.example\\.com/.*", hosts: ["x.example.com"], stripPrefix: nil), target: .local(port: 3000)),
        ]
        let rows = RuleRows.rows(rules, answers: ["http://localhost:3000/": true, "https://staging.example.com/": false])
        #expect(rows.map(\.isCLI) == [false, true, false, false, false])
        #expect(rows.map(\.reach) == [.up, .down, .none, .unknown, .up])
        #expect(rows.map(\.target) == ["localhost:3000", "https://staging.example.com", Copy.passthroughTarget, "localhost:4000", "localhost:3000"])
        #expect(rows[4].isRegex && !rows[0].isRegex)
        #expect(rows[2].enabled == false)
    }

    @Test func eachTargetIsAskedOnceAndPassthroughNever() {
        let rules = [rule("a", "a.example.com", .local(port: 3000)), rule("b", "b.example.com", .local(port: 3000)),
                     rule("c", "c.example.com", .passthrough), rule("d", "d.example.com", .remote("https://staging.example.com"))]
        #expect(TargetProbe.targets(rules) == ["http://localhost:3000/", "https://staging.example.com/"])
        #expect(TargetProbe.answered(.success(HTTPReply(status: 502, body: .init()))))
        #expect(!TargetProbe.answered(.failure(HTTPFailure(detail: "refused"))))
    }
}

@Suite struct NavigationTests {
    @Test func deeperScreensGoForwardAndBackGoesBack() {
        var navigation = PanelNavigation()
        navigation.push(.settings)
        #expect(navigation.screen == .settings && navigation.isForward)
        navigation.push(.importPreview)
        navigation.pop()
        #expect(navigation.screen == .settings && !navigation.isForward)
        navigation.pop()
        navigation.pop()
        #expect(navigation.screen == .main && navigation.stack == [.main])
        navigation.reset(to: .settings)
        #expect(navigation.stack == [.main, .settings])
    }
}

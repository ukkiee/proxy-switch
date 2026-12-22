import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

@Suite struct MenuBarTests {
    @Test(arguments: [(PowerState.off, IconState.off), (.turningOn, .turningOn), (.on, .on), (.problem, .problem)])
    func theIconFollowsThePower(power: PowerState, icon: IconState) {
        #expect(situation(power, problem: power == .problem ? .engineExited : nil).iconState == icon)
    }

    @Test func offIsTheOutlineAndAProblemIsTheOnMarkInOrange() {
        let off = IconLooks.look(.off), turning = IconLooks.look(.turningOn), on = IconLooks.look(.on), problem = IconLooks.look(.problem)
        #expect(off.symbol != on.symbol && off.tint != on.tint)
        #expect(problem.symbol == on.symbol && problem.tint == .orange && problem.tint != on.tint)
        #expect(on.tint == .brand)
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
        #expect(situation(.off, rules: rules).menuBarTitle(showRuleCount: false) == nil)
        #expect(situation(.off, rules: rules).menuBarTitle(showRuleCount: true) == "1")
    }

    @Test func everyProblemKindHasItsOwnWordsAndTheHeaderUsesThem() {
        var causes = Set<String>()
        for kind in Problem.Kind.allCases {
            let text = Copy.problem(kind)
            #expect(!text.cause.isEmpty && text.action?.isEmpty == false)
            causes.insert(text.cause)
            #expect(HeaderModel(situation(.problem, problem: kind)).problem == text)
        }
        #expect(causes.count == Problem.Kind.allCases.count)
    }

    @Test func theHeaderSaysOnlyWhatIsWrong() {
        let on = rule("a", "a.example.com", .local(port: 3000))
        let off = rule("b", "b.example.com", .local(port: 3001), enabled: false)
        #expect(HeaderModel(situation(.off)).problem == nil)
        #expect(HeaderModel(situation(.off, rules: [off])).problem == nil)
        #expect(HeaderModel(situation(.on, rules: [on, off])).problem == nil)
        #expect(HeaderModel(situation(.turningOn, rules: [on])).problem == nil)
        #expect(HeaderModel(situation(.turningOn, rules: [on])).switchEnabled == false)
        #expect(HeaderModel(situation(.on, rules: [on], certificate: .incomplete([.sslTrustMissing]))).problem == Copy.trustLost)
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
    @Test func aRuleBeingSavedIsListedInThePlaceItWillTake() {
        let rules = [rule("a", "app.example.com", .local(port: 3000)), rule("b", "api.example.com", .local(port: 4000))]
        let added = RuleRows.rows(rules, saving: rule("c", "new.example.com", .local(port: 5000)), answers: [:])
        #expect(added.map(\.id) == ["a", "b", "c"])
        #expect(added.map(\.saving) == [false, false, true])
        let replaced = RuleRows.rows(rules, saving: rule("a", "changed.example.com", .local(port: 3000)), answers: [:])
        #expect(replaced.map(\.pattern) == ["changed.example.com", "api.example.com"])
        #expect(replaced.map(\.saving) == [true, false])
        #expect(RuleRows.rows(rules, answers: [:]).map(\.saving) == [false, false])
        #expect(RuleRows.rows(rules, removing: "a", answers: [:]).map(\.id) == ["b"])
    }

    /// What is said about the whole form is judged again instead (`RuleFormCheck.edited`).
    @Test func editingAFieldDropsWhatWasSaidAboutItAlone() {
        var errors = FormErrors()
        errors.add(.pattern, "p")
        errors.add(.target, "t")
        errors.add(.general, "g")
        errors.edited(.pattern)
        #expect(errors.of(.pattern).isEmpty)
        #expect(errors.of(.target) == ["t"] && errors.of(.general) == ["g"])
    }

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

    /// A refused save's form comes back over the screen the save went to, and
    /// over the main one, where closing the panel puts the log back to.
    @Test(arguments: [PanelScreen.main, .log], [PanelScreen.add, .edit(ruleID: "r-1")])
    func aRefusedFormComesBackUnlessThePersonMovedOn(below: PanelScreen, form: PanelScreen) {
        var left = PanelNavigation()
        left.push(below)
        let under = left.stack

        var stayed = left
        let overStayed = stayed.reopen(form, leftFor: below)
        #expect(overStayed)
        #expect(stayed.stack == under + [form])
        #expect(stayed.isForward)

        var closed = left
        closed.panelClosed()
        let overClosed = closed.reopen(form, leftFor: below)
        #expect(overClosed)
        #expect(closed.stack == [.main, form])

        for elsewhere in [PanelScreen.settings, .add, .edit(ruleID: "other"), .rewrites] {
            var moved = left
            moved.push(elsewhere)
            let before = moved
            let overMoved = moved.reopen(form, leftFor: below)
            #expect(!overMoved, "\(elsewhere)")
            #expect(moved == before)
        }
    }

    @Test func closingThePanelKeepsARuleFormAndLeavesEveryOtherScreen() {
        for form in [PanelScreen.add, .edit(ruleID: "r-1")] {
            var navigation = PanelNavigation()
            navigation.push(form)
            navigation.panelClosed()
            #expect(navigation.stack == [.main, form])
        }
        for other in [PanelScreen.settings, .importPreview, .log] {
            var navigation = PanelNavigation()
            navigation.push(other)
            navigation.panelClosed()
            #expect(navigation.stack == [.main])
        }
    }
}

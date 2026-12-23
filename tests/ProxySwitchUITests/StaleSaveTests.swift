import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import ProxySwitchUI
import Testing

/// A form saved over a rule that changed elsewhere since it was opened, from
/// the form to the settings file. `heard`: the panel had the change before the save.
@MainActor @Suite struct StaleSaveTests {
    static let origin = "http://localhost:5173"

    func rule(_ id: String = "r", _ path: String = "/a", _ change: (inout Rule) -> Void = { _ in }) -> Rule {
        var rule = Rule(id: id, match: .pattern("app.example.com" + path, stripPath: false), target: .local(port: 3000))
        change(&rule)
        return rule
    }

    func opened(_ rules: [Rule], typing: (inout RuleForm) -> Void, elsewhere: (inout Rule) -> Void, heard: Bool) async throws -> PanelSaves {
        let panel = await PanelSaves(rules)
        panel.store.openEdit("r")
        typing(&panel.store.form)
        try await panel.elsewhere("r", elsewhere)
        if heard { await panel.receive() }
        return panel
    }

    /// Refused as a rule changed elsewhere, naming `names`, with the file as it was.
    func expectTold(_ panel: PanelSaves, _ names: [String], not others: [String] = [], sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let before = try panel.file
        guard case .refused(let error) = await panel.save(), error.kind == .ruleConflict, error.matchClash == nil else {
            Issue.record("not told of the change", sourceLocation: sourceLocation)
            return
        }
        #expect(try panel.file == before, sourceLocation: sourceLocation)
        let words = Language.$bound.withValue(.korean) { panel.store.formFailure } ?? ""
        for name in names + ["다시 저장하면"] { #expect(words.contains(name), "\(words)", sourceLocation: sourceLocation) }
        for name in others { #expect(!words.contains(name), "\(words)", sourceLocation: sourceLocation) }
    }

    func expectSaved(_ panel: PanelSaves, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Rule {
        guard case .saved = await panel.save() else { throw ControlError(.usage, "not saved") }
        return try #require(try panel.saved(), sourceLocation: sourceLocation)
    }

    // MARK: Neither side alone sends a body to the real server

    @Test(arguments: [false, true])
    func aBodyTypedHereIsNotSentToTheRealServerSetThere(_ heard: Bool) async throws {
        let panel = try await opened([rule()], typing: { $0.request.body = RewriteBody(replaces: true, text: "typed") },
                                     elsewhere: { $0.target = .passthrough }, heard: heard)
        try await expectTold(panel, ["대상"])
        #expect(panel.store.form.passthroughRequestBodyWarning == nil)
        let rule = try await expectSaved(panel)
        #expect(rule.target == .local(port: 3000) && rule.replaceRequestBody?.text == "typed")
    }

    @Test(arguments: [false, true])
    func aBodySetThereIsNotSentToTheRealServerChosenHere(_ heard: Bool) async throws {
        let panel = try await opened([rule()], typing: { $0.targetMode = .passthrough },
                                     elsewhere: { $0.replaceRequestBody = RequestBodySetting(text: "foreign") }, heard: heard)
        try await expectTold(panel, ["요청 본문"])
        let rule = try await expectSaved(panel)
        #expect(rule.target == .passthrough && rule.replaceRequestBody == nil)
    }

    /// Changed once more after it was told, in another value: asked again, naming what is new to the person.
    @Test func aChangeAfterItWasToldIsToldToo() async throws {
        let panel = try await opened([rule()], typing: { $0.note = "mine" }, elsewhere: { $0.target = .passthrough }, heard: true)
        try await expectTold(panel, ["대상"])
        try await panel.elsewhere { $0.replaceRequestBody = RequestBodySetting(text: "foreign") }
        try await expectTold(panel, ["요청 본문"], not: ["대상"])
        let rule = try await expectSaved(panel)
        #expect(rule.target == .local(port: 3000) && rule.replaceRequestBody == nil && rule.note == "mine")
    }

    /// Back as it was opened, but not as the person was last told.
    @Test(arguments: [false, true])
    func aChangeTakenBackAfterItWasToldIsToldToo(_ heard: Bool) async throws {
        let panel = try await opened([rule()], typing: { $0.target = "5173" }, elsewhere: { $0.target = .local(port: 4000) }, heard: heard)
        try await expectTold(panel, ["대상"])
        try await panel.elsewhere { $0.target = .local(port: 3000) }
        if heard { await panel.receive() }
        try await expectTold(panel, ["대상"])
        #expect(try await expectSaved(panel).target == .local(port: 5173))
    }

    @Test(arguments: [false, true])
    func theSwitchAndNameSetAfterItWasToldAreNoReasonToAskAgain(_ heard: Bool) async throws {
        let panel = try await opened([rule()], typing: { $0.note = "mine" }, elsewhere: { $0.cors = true }, heard: heard)
        try await expectTold(panel, ["CORS"])
        try await panel.elsewhere { ($0.name, $0.enabled, $0.source) = ("api", false, .cli) }
        if heard { await panel.receive() }
        let saved = try await expectSaved(panel)
        #expect(saved == rule { ($0.name, $0.enabled, $0.source, $0.note) = ("api", false, .cli, "mine") })
    }

    /// Back as it was opened before anyone was told, there is nothing to go over.
    @Test func aChangeTakenBackIsNoChange() async throws {
        let panel = try await opened([rule()], typing: { $0.note = "mine" }, elsewhere: { $0.cors = true }, heard: false)
        try await panel.elsewhere { $0.cors = false }
        #expect(try await expectSaved(panel).note == "mine")
    }

    /// What the form has no field for and nothing else depends on is no reason to ask.
    @Test(arguments: [false, true])
    func theSwitchAndNameStayAsSavedThere(_ heard: Bool) async throws {
        let panel = try await opened([rule()], typing: { $0.note = "mine" },
                                     elsewhere: { ($0.name, $0.enabled, $0.source) = ("api", false, .cli) }, heard: heard)
        let saved = try await expectSaved(panel)
        #expect(saved == rule { ($0.name, $0.enabled, $0.source, $0.note) = ("api", false, .cli, "mine") })
    }

    // MARK: The group

    /// The form holds the group, so one set elsewhere is told like any value.
    @Test(arguments: [false, true])
    func aGroupChangedElsewhereIsToldAndThenTheFormsIsSaved(_ heard: Bool) async throws {
        let panel = try await opened([rule { $0.group = "qa" }], typing: { $0.note = "mine" }, elsewhere: { $0.group = "work" }, heard: heard)
        try await expectTold(panel, ["그룹"])
        #expect(try await expectSaved(panel).group == "qa")
    }

    @Test(arguments: [("  work ", "work"), ("", nil), ("   ", nil)] as [(String, String?)])
    func theGroupTypedHereIsSaved(_ typed: String, _ saved: String?) async throws {
        let panel = await PanelSaves([rule { $0.group = "qa" }])
        panel.store.openEdit("r")
        panel.store.form.group = typed
        #expect(try await expectSaved(panel).group == saved)
    }

    /// Moved into a group that already has a rule on this address.
    @Test func aGroupTypedHereIsJudgedInThatGroup() async throws {
        let other = rule("o") { ($0.group, $0.target) = ("work", .local(port: 4000)) }
        let panel = await PanelSaves([rule { $0.enabled = false }, other])
        panel.store.openEdit("r")
        panel.store.form.group = "work"
        let before = try panel.file
        guard case .form(let errors) = await panel.save() else {
            Issue.record("not said on the form")
            return
        }
        #expect(errors.of(.match) == [Copy.matchClash(.sameGroup(other))])
        #expect(try panel.file == before)
        // The Controller judges it too, for a clash that came in after the form's check.
        var moved = rule { ($0.enabled, $0.group) = (false, "work") }
        guard case .failure(let error) = await panel.controller.replace(id: "r", with: moved, opened: rule { $0.enabled = false }) else {
            Issue.record("saved")
            return
        }
        #expect(error.matchClash == .sameGroup(other))
        moved.group = "free"
        _ = try await panel.controller.replace(id: "r", with: moved, opened: rule { $0.enabled = false }).get()
    }

    /// One address in two groups is what groups are for: a copy may keep the
    /// pattern in another group, while the two are not on together.
    @Test func aDuplicateIntoAnotherGroupMayKeepThePattern() async throws {
        let panel = await PanelSaves([rule { ($0.group, $0.enabled) = ("local", false) }])
        panel.store.openEdit("r")
        panel.store.openDuplicate()
        #expect(panel.store.form.group == "local")
        guard case .form(let errors) = await panel.save() else {
            Issue.record("saved on the original's group")
            return
        }
        #expect(!errors.of(.match).isEmpty)
        panel.store.form.group = "staging"
        guard case .saved = await panel.save() else { throw ControlError(.usage, "not saved") }
        #expect(try panel.saved("new")?.group == "staging")
    }

    // MARK: What was typed is what is saved

    /// Read back, both texts of this rule mean another value than the file has.
    var spelled: Rule { rule { ($0.target, $0.note) = (.remote(Self.origin), "  spaced  ") } }

    @Test func aFieldLeftAloneKeepsTheRulesOwnSpelling() async throws {
        let panel = await PanelSaves([spelled])
        panel.store.openEdit("r")
        panel.store.form.cors = true
        let saved = try await expectSaved(panel)
        #expect(saved == rule { ($0.target, $0.note, $0.cors) = (.remote(Self.origin), "  spaced  ", true) })
        panel.store.openEdit("r")
        panel.store.openDuplicate()
        panel.store.form.pattern = "app.example.com/copy"
        guard case .saved = await panel.save() else { throw ControlError(.usage, "not saved") }
        let copy = try #require(try panel.saved("new"))
        #expect(copy.target == .remote(Self.origin) && copy.note == "  spaced  ")
    }

    @Test(arguments: [false, true])
    func aFieldTypedInIsSavedAsTyped(_ duplicate: Bool) async throws {
        let panel = await PanelSaves([spelled])
        panel.store.openEdit("r")
        if duplicate {
            panel.store.openDuplicate()
            panel.store.form.pattern = "app.example.com/copy"
        }
        (panel.store.form.target, panel.store.form.note) = ("5173", "spaced")
        guard case .saved = await panel.save() else { throw ControlError(.usage, "not saved") }
        let saved = try #require(try panel.saved(duplicate ? "new" : "r"))
        #expect(saved.target == .local(port: 5173) && saved.note == "spaced")
    }

    @Test func aFieldTypedInIsAnEditBesideAChangeThere() async throws {
        let panel = try await opened([spelled], typing: { ($0.target, $0.note) = ("5173", "spaced") },
                                     elsewhere: { ($0.target, $0.note) = (.local(port: 4000), "changed") }, heard: true)
        try await expectTold(panel, ["대상", "메모"])
        let saved = try await expectSaved(panel)
        #expect(saved.target == .local(port: 5173) && saved.note == "spaced")
    }

    // MARK: Values that only fit together

    /// A forced status was taken off there with its body: saved again, both are the form's.
    @Test(arguments: [false, true])
    func aForcedAnswerComesBackWhole(_ heard: Bool) async throws {
        let panel = try await opened([rule { ($0.forcedStatus, $0.forcedBody) = (200, "abc") }],
                                     typing: { $0.request.headers = [RewriteRow(name: "X-Test", value: "1")] },
                                     elsewhere: { ($0.forcedStatus, $0.forcedBody, $0.dropHeaders) = (nil, nil, ["x-test"]) }, heard: heard)
        try await expectTold(panel, ["규칙 응답 상태 코드", "규칙 응답 본문", "없앨 요청 헤더"])
        let saved = try await expectSaved(panel)
        #expect(saved.forcedStatus == 200 && saved.forcedBody == "abc" && saved.dropHeaders.isEmpty && saved.headers.map(\.name) == ["X-Test"])
    }

    /// 192 KiB in other rules, 64 set there and 64 typed here: either fits, both do not.
    @Test(arguments: [false, true], [false, true])
    func bodiesThatOnlyFitOneAtATimeAreAskedAbout(_ first: Bool, _ heard: Bool) async throws {
        let body = String(repeating: "a", count: RuleBook.forcedBodyLimit)
        let others = (1...3).map { number in rule("o\(number)", "/\(number)") { $0.replaceResponseBody = body } }
        let panel = try await opened(first ? [rule()] + others : others + [rule()], typing: { $0.response.body = RewriteBody(replaces: true, text: body) },
                                     elsewhere: { $0.replaceRequestBody = RequestBodySetting(text: body) }, heard: heard)
        try await expectTold(panel, ["요청 본문"])
        let saved = try await expectSaved(panel)
        #expect(saved.replaceRequestBody == nil && saved.replaceResponseBody == body)
    }

    /// The new pattern is taken by another group's rule once this one is on.
    @Test(arguments: [false, true])
    func aNewPatternIsJudgedWithTheSwitchSetThere(_ heard: Bool) async throws {
        let other = rule("o", "/b") { ($0.group, $0.target) = ("work", .local(port: 4000)) }
        let panel = try await opened([rule { $0.enabled = false }, other], typing: { $0.pattern = "app.example.com/b" },
                                     elsewhere: { $0.enabled = true }, heard: heard)
        let before = try panel.file
        guard case .refused(let error) = await panel.save() else {
            Issue.record("saved")
            return
        }
        #expect(error.matchClash != nil)
        #expect(try panel.file == before)
    }

    // MARK: A clash while the rule was turned on there

    /// Off as opened, beside a rule of another group that is on and takes POST.
    func besideAPost(_ more: [Rule] = []) async -> PanelSaves {
        let post = rule("o") { ($0.group, $0.methods) = ("work", [.POST]) }
        let panel = await PanelSaves([rule { ($0.enabled, $0.methods) = (false, [.GET]) }, post] + more)
        panel.store.openEdit("r")
        return panel
    }

    /// What the methods menu does.
    func choose(_ methods: Set<RuleMethod>, in panel: PanelSaves) {
        panel.store.form.methods = methods
    }

    @Test func aRefusedClashStaysSaidWhileItIsThere() async throws {
        let panel = await besideAPost()
        choose([.POST], in: panel)
        try await panel.elsewhere { $0.enabled = true }
        guard case .refused(let error) = await panel.save(), error.matchClash != nil else {
            Issue.record("not refused for the clash")
            return
        }
        choose([.POST, .PUT], in: panel)
        #expect(panel.store.formFailure != nil)
        choose([.PUT], in: panel)
        #expect(panel.store.formFailure == nil)
        let saved = try await expectSaved(panel)
        #expect(saved.enabled && saved.methods == [.PUT])
    }

    /// Said by the form's own check, which goes on to the clash there is now, in either language.
    @Test func aClashOnTheFormIsJudgedWithTheSwitchSetThere() async throws {
        let panel = await besideAPost([rule("d") { $0.methods = [.DELETE] }])
        choose([.DELETE], in: panel)
        guard case .form = await panel.save() else {
            Issue.record("not said on the form")
            return
        }
        try await panel.elsewhere { $0.enabled = true }
        await panel.receive()
        for (language, words) in [(Language.korean, "다른 그룹"), (.english, "another group")] {
            Language.$bound.withValue(language) {
                choose([.POST], in: panel)
                panel.store.settings.language = language == .korean ? .korean : .english
            }
            #expect(panel.store.formErrors.of(.match).first?.contains(words) == true, "\(panel.store.formErrors.of(.match))")
        }
        choose([.PUT], in: panel)
        #expect(panel.store.formErrors.isEmpty)
    }

    // MARK: A clash over a rule that changed there

    /// What another program changed that makes the save judge the match.
    enum ChangedThere: CaseIterable { case group, methods, graphQL, enabled }

    /// Opened on /a with the pattern of `b`, its group's, typed; `c` is on in
    /// another group. The two clashes are said in different words.
    func besideTwo(_ changed: ChangedThere, heard: Bool) async throws -> (panel: PanelSaves, c: Rule) {
        func one(_ id: String, _ path: String, _ change: (inout Rule) -> Void = { _ in }) -> Rule {
            rule(id, path) {
                $0.group = "qa"
                switch changed {
                case .group, .enabled: break
                case .methods: $0.methods = [.GET]
                case .graphQL: $0.graphQLOperations = ["GetUser"]
                }
                change(&$0)
            }
        }
        let c = one("c", "/c") { $0.group = "other" }
        let panel = try await opened([one("r", "/a") { $0.enabled = changed != .enabled }, one("b", "/b") { $0.enabled = false }, c],
                                     typing: { $0.pattern = "app.example.com/b" },
                                     elsewhere: {
                                         switch changed {
                                         case .group: $0.group = "work"
                                         case .methods: $0.methods = [.POST]
                                         case .graphQL: $0.graphQLOperations = ["GetCart"]
                                         case .enabled: $0.enabled = true
                                         }
                                     }, heard: heard)
        // The switch is no reason to ask; the others are told before the clash.
        if changed != .enabled { try await expectTold(panel, []) }
        return (panel, c)
    }

    func expectRefusedForAClash(_ panel: PanelSaves, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let before = try panel.file
        guard case .refused(let error) = await panel.save(), error.matchClash != nil else {
            Issue.record("not refused for the clash", sourceLocation: sourceLocation)
            return
        }
        #expect(try panel.file == before, sourceLocation: sourceLocation)
    }

    /// Refused beside `b`, the form says at once that `c` is in the way too.
    @Test(arguments: ChangedThere.allCases, [false, true])
    func theClashSaidIsTheOneTheNextSaveIsRefusedFor(_ changed: ChangedThere, _ heard: Bool) async throws {
        let (panel, c) = try await besideTwo(changed, heard: heard)
        try await expectRefusedForAClash(panel)
        panel.store.form.pattern = "app.example.com/c"
        #expect(panel.store.formFailure == Copy.matchClash(.otherGroups([c])))
        try await expectRefusedForAClash(panel)
        panel.store.form.pattern = "app.example.com/d"
        #expect(panel.store.formFailure == nil)
        #expect(try await expectSaved(panel).match == .pattern("app.example.com/d", stripPath: false))
    }

    /// Two rules of one group on one regex, off; the form gives `r` other sites. The
    /// switch set there has the save judge that, and the sites it was opened with not.
    @Test(arguments: [false, true])
    func aClashOverTheSitesOfARegexIsSaidUntilTheyAreBack(_ heard: Bool) async throws {
        func one(_ id: String) -> Rule { rule(id) { ($0.group, $0.enabled, $0.match) = ("qa", false, .regex("https://.*", hosts: ["a.test"], stripPrefix: nil)) } }
        let panel = try await opened([one("r"), one("b")], typing: { $0.regexHosts = "b.test" }, elsewhere: { $0.enabled = true }, heard: heard)
        try await expectRefusedForAClash(panel)
        // On the way to other sites the field holds none, or one that does not read.
        for typed in ["", "c..", "c.test"] {
            panel.store.form.regexHosts = typed
            #expect(panel.store.formFailure == Copy.matchClash(.sameGroup(one("b"))), "\(typed)")
        }
        try await expectRefusedForAClash(panel)
        panel.store.form.regexHosts = "a.test"
        #expect(panel.store.formFailure == nil)
        let saved = try await expectSaved(panel)
        #expect(saved.enabled && saved.match == .regex("https://.*", hosts: ["a.test"], stripPrefix: nil))
    }

    /// The target decides whether the path is taken off, which is part of the match.
    @Test(arguments: [false, true], [false, true])
    func aClashOverTheStrippedPathIsSaidUntilTheTargetIsBack(_ chosen: Bool, _ heard: Bool) async throws {
        func one(_ id: String) -> Rule { rule(id) { ($0.group, $0.enabled, $0.match) = ("qa", false, .pattern("app.example.com/a", stripPath: true)) } }
        let panel = try await opened([one("r"), one("b")], typing: { if chosen { $0.targetMode = .passthrough } else { $0.target = "passthrough" } },
                                     elsewhere: { $0.enabled = true }, heard: heard)
        try await expectRefusedForAClash(panel)
        // A value that does not read yet leaves the clash where it is.
        for typed in ["soon", "0", ""] {
            panel.store.form.delayText = typed
            #expect(panel.store.formFailure == Copy.matchClash(.sameGroup(one("b"))), "\(typed)")
        }
        if chosen { panel.store.form.targetMode = .server } else { panel.store.form.target = "3000" }
        #expect(panel.store.formFailure == nil)
        #expect(try await expectSaved(panel) == rule { ($0.group, $0.match) = ("qa", .pattern("app.example.com/a", stripPath: true)) })
    }

    @Test(arguments: [false, true])
    func aChangeAfterTheClashIsToldAgain(_ heard: Bool) async throws {
        let (panel, _) = try await besideTwo(.group, heard: heard)
        try await expectRefusedForAClash(panel)
        try await panel.elsewhere { $0.group = "elsewhere" }
        if heard { await panel.receive() }
        try await expectTold(panel, ["그룹"])
    }

    /// Said under the pattern for the methods typed: with those taken back,
    /// the group changed there still has the save judge the match.
    @Test func aClashOnTheFormStaysWithTheChangeThere() async throws {
        let (panel, _) = try await besideTwo(.group, heard: true)
        choose([.POST], in: panel)
        guard case .form = await panel.save() else {
            Issue.record("not said on the form")
            return
        }
        panel.store.form.methods = nil
        #expect(!panel.store.formErrors.of(.match).isEmpty)
        panel.store.settings.language = .english
        #expect(!panel.store.formErrors.of(.match).isEmpty)
        try await expectRefusedForAClash(panel)
    }

    // MARK: Values an export left out

    enum Missing: CaseIterable { case header, cookie, body }

    func fill(_ rule: inout Rule, _ missing: Missing, _ value: String?) {
        switch missing {
        case .header: rule.headers = [HeaderSetting(name: "X-Key", value: value)]
        case .cookie: rule.cookies = [CookieSetting(name: "key", value: value)]
        case .body: rule.replaceRequestBody = RequestBodySetting(text: value)
        }
    }

    /// Filled in and turned on there: the change is told first. Saved all the
    /// same, the form says under the field what it lacks, and takes it.
    @Test(arguments: Missing.allCases, [false, true])
    func aValueFilledInThereIsToldBeforeTheFormIsBlamed(_ missing: Missing, _ heard: Bool) async throws {
        let panel = try await opened([rule { fill(&$0, missing, nil); $0.enabled = false }], typing: { $0.note = "typed" },
                                     elsewhere: { fill(&$0, missing, "filled"); $0.enabled = true }, heard: heard)
        let (name, field): (String, FormField) = switch missing {
        case .header: ("요청 헤더", .headers)
        case .cookie: ("요청 쿠키", .cookies)
        case .body: ("요청 본문", .requestBody)
        }
        try await expectTold(panel, [name])
        guard case .form(let errors) = await panel.save() else {
            Issue.record("not said on the form")
            return
        }
        #expect(!errors.of(field).isEmpty)
        switch missing {
        case .header: panel.store.form.request.headers[0].value = "mine"
        case .cookie: panel.store.form.request.cookies[0].value = "mine"
        case .body: panel.store.form.request.body.text = "mine"
        }
        let saved = try await expectSaved(panel)
        var wanted = rule { ($0.note, $0.enabled) = ("typed", true) }
        fill(&wanted, missing, "mine")
        #expect(saved == wanted)
    }

    // MARK: The import preview

    func importing(_ panel: PanelSaves) throws -> Int {
        panel.store.openSettings()
        panel.store.openImportPreview(try ImportPreview.make(data: ConfigFile(rules: [rule("x", "/x")]).encoded(), current: []).get())
        return panel.store.importNumber
    }

    /// The import ends after the panel was closed over a form: the form and what was typed stay.
    @Test(arguments: [false, true])
    func anImportThatEndsLateLeavesTheForm(_ inBodyEditor: Bool) async throws {
        let panel = await PanelSaves([rule()])
        panel.store.openEdit("r")
        panel.store.form.note = "typed"
        if inBodyEditor { panel.store.openBodyEditor() }
        let stack = panel.store.navigation.stack
        let number = try importing(panel)
        panel.store.panelClosed()
        panel.store.importEnded(number)
        #expect(panel.store.navigation.stack == stack && panel.store.form.note == "typed")
    }

    @Test func anImportClosesOnlyItsOwnPreview() async throws {
        let panel = await PanelSaves([rule()])
        let first = try importing(panel)
        panel.store.back()
        panel.store.back()
        let second = try importing(panel)
        panel.store.importEnded(first)
        #expect(panel.store.navigation.stack == [.main, .settings, .importPreview] && panel.store.importPreview != nil)
        panel.store.importEnded(second)
        #expect(panel.store.navigation.stack == [.main, .settings] && panel.store.importPreview == nil)
    }
}

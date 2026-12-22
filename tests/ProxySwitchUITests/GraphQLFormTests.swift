import AppKit
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import ProxySwitchUI
import SwiftUI
import Testing

/// The GraphQL names' field on the add and edit screens, in a window that is never shown.
@MainActor @Suite(.serialized) struct GraphQLFormTests {
    func named(_ id: String, _ names: Set<String>?) -> Rule {
        Rule(id: id, match: .pattern("api.example.com/graphql", stripPath: false), target: .local(port: 3000), graphQLOperations: names)
    }

    /// The field the keys go to: its editor is the first responder, with the field as its delegate.
    func keys(_ window: EditorWindow) -> NSTextField? { (window.firstResponder as? NSTextView)?.delegate as? NSTextField }

    @Test func theFieldComesRightUnderThePatternWithTheKeysOnlyOnceAskedFor() async throws {
        let window = EditorWindow()
        window.store.openAdd(pattern: "api.example.com/graphql")
        await window.settle()
        let before = window.fields.map(\.placeholderString)
        #expect(!before.contains(Copy.graphQLPlaceholder))

        window.store.askForGraphQLNames()
        await window.settle()
        let fields = window.fields
        #expect(fields.count == before.count + 1)
        #expect(fields[0].stringValue == "api.example.com/graphql")
        #expect(fields[1].placeholderString == Copy.graphQLPlaceholder)
        #expect(keys(window) === fields[1])

        // Asked for again from another field, the keys come back to it.
        window.focus(fields[0])
        #expect(keys(window) === fields[0])
        window.store.askForGraphQLNames()
        await window.settle()
        #expect(keys(window) === window.fields[1])
        #expect(window.fields.count == before.count + 1)
    }

    @Test func whatIsTypedIsSavedAndTheNextFormStartsWithoutTheField() async throws {
        let window = EditorWindow()
        window.store.openAdd(pattern: "api.example.com/graphql")
        window.store.form.target = "3000"
        window.store.askForGraphQLNames()
        await window.settle()
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("GetUser SaveCart", replacementRange: NSRange(location: NSNotFound, length: 0))
        await window.settle()
        #expect(try window.store.checkForm(newID: { "new" }).get().rule.graphQLOperations == ["GetUser", "SaveCart"])
        window.store.back()
        window.store.openAdd()
        await window.settle()
        #expect(!window.fields.contains { $0.placeholderString == Copy.graphQLPlaceholder })
    }

    @Test func aRuleWithNamesOpensWithItsFieldAndTheKeysLeftAlone() async throws {
        let window = EditorWindow(rules: [named("a", ["SaveCart", "GetUser"]), named("b", nil)])
        window.store.openEdit("a")
        await window.settle()
        let field = try #require(window.field(holding: "GetUser, SaveCart"))
        #expect(window.fields[1] === field)
        #expect(keys(window) !== field)
        window.store.form.graphQLNames = ""
        await window.settle()
        // Cleared while editing, the field stays for as long as the form does.
        #expect(window.fields[1].placeholderString == Copy.graphQLPlaceholder && window.fields[1].stringValue.isEmpty)
        window.store.back()
        window.store.openEdit("b")
        await window.settle()
        #expect(!window.fields.contains { $0.placeholderString == Copy.graphQLPlaceholder })
    }

    /// Long names, two methods, a target and a changed answer on one line:
    /// something is cut, and the panel keeps its width, so its switches stay in place.
    @Test(arguments: [Language.korean, .english])
    func aRowWithLongNamesStaysWithinThePanel(_ language: Language) {
        let long: Set<String> = ["CheckoutSummaryWithShippingOptionsAndDiscounts", "CheckoutTotals"]
        var short = named("a", ["GetUser"])
        (short.methods, short.target, short.replaceResponseBody) = ([.POST], .passthrough, "{}")
        var real = named("b", long)
        (real.methods, real.target, real.replaceResponseBody, real.note) = ([.GET, .POST], .passthrough, "{}", "note")
        var remote = named("c", long)
        (remote.methods, remote.target, remote.delayMilliseconds) = ([.GET, .POST], .remote("https://orders-staging.acme.test"), 1500)
        var forced = named("d", ["SaveOrder", "CancelOrder", "RefundOrder"])
        (forced.forcedStatus, forced.note) = (500, "note")
        Language.$bound.withValue(language) {
            @MainActor func edges(_ rules: [Rule]) -> Set<CGFloat> {
                let status = ControllerStatus(power: .on, rules: rules)
                let store = PanelStore(situation: AppSituation(status: status, certificate: .ready), surface: .standIn)
                let host = NSHostingView(rootView: PanelRootView(store: store, reduceMotion: true, animatesHeight: { false }))
                host.frame = NSRect(x: 0, y: 0, width: PanelLook.width, height: PanelLook.maxHeight)
                host.layoutSubtreeIfNeeded()
                func switches(_ view: NSView) -> [NSView] { (view is NSSwitch ? [view] : []) + view.subviews.flatMap(switches) }
                return Set(switches(host).map { $0.convert($0.bounds, to: host).maxX })
            }
            let plain = edges([named("plain", nil)])
            #expect(plain.count == 1)
            for rule in [short, real, remote, forced] { #expect(edges([rule]) == plain, "\(rule.id)") }
        }
    }

    /// The Controller refused the save for a shared name: other names take the words away.
    @Test func aNameChangeThatEndsTheClashTakesTheFailureAway() {
        let user = named("a", ["GetUser"]), cart = named("c", ["GetCart"])
        let store = PanelStore(situation: AppSituation(status: ControllerStatus(power: .off, rules: [user, cart]), certificate: nil))
        store.form = RuleForm(duplicating: user)
        store.form.graphQLNames = "GetCart, GetMe"
        store.formRefusal = FormRefusal(save: .add(user, duplicate: true), error: ControlError(.ruleConflict, "refused", matchClash: .sameGroup(cart)))
        #expect(store.formFailure?.contains("GraphQL") == true)
        store.form.graphQLNames = "GetMe"
        #expect(store.formFailure == nil)
    }

    /// Still a clash of the same kind, but with another rule: a rule without names is not told about by them.
    @Test func theFailureTakesTheWordsOfTheRuleInTheWayNow() {
        let user = named("a", ["GetUser"]), cart = named("c", ["GetCart"]), rest = named("r", nil)
        let store = PanelStore(situation: AppSituation(status: ControllerStatus(power: .off, rules: [user, cart, rest]), certificate: nil))
        store.form = RuleForm(duplicating: user)
        store.form.graphQLNames = "GetCart"
        store.formRefusal = FormRefusal(save: .add(user, duplicate: true), error: ControlError(.ruleConflict, "refused", matchClash: .sameGroup(cart)))
        #expect(store.formFailure == Copy.matchClash(.sameGroup(cart)))
        store.form.graphQLNames = ""
        #expect(store.formFailure == Copy.matchClash(.sameGroup(rest)))
        store.form.graphQLNames = "GetCart"
        #expect(store.formFailure == Copy.matchClash(.sameGroup(cart)))
    }

    /// The clash is with a rule of the pattern typed, so another pattern, or the same text as a regex, is judged anew.
    @Test func aPatternChangeIsJudgedLikeANameChange() {
        let user = named("a", ["GetUser"]), cart = named("c", ["GetCart"])
        var next = named("n", ["GetCart"])
        (next.match, next.group) = (.pattern("api.example.com/next", stripPath: false), "work")
        let store = PanelStore(situation: AppSituation(status: ControllerStatus(power: .off, rules: [user, cart, next]), certificate: nil))
        func refuse() {
            store.form = RuleForm(duplicating: user)
            store.form.graphQLNames = "GetCart"
            store.formRefusal = FormRefusal(save: .add(user, duplicate: true), error: ControlError(.ruleConflict, "refused", matchClash: .sameGroup(cart)))
        }
        refuse()
        store.form.note = "typed"
        #expect(store.formFailure == Copy.matchClash(.sameGroup(cart)))
        store.form.pattern = "api.example.com/next"
        #expect(store.formFailure == Copy.matchClash(.otherGroups([next])))
        store.form.pattern = "api.example.com/free"
        #expect(store.formFailure == nil)
        refuse()
        store.form.useRegex = true
        #expect(store.formFailure == nil)
    }

    /// Saved again, the form says the clash there is now under the pattern: the refusal's words are not said beside it.
    @Test func aClashTheFormSaysTakesTheRefusalsPlace() async throws {
        var next = named("n", ["GetCart"])
        (next.match, next.group) = (.pattern("api.example.com/next", stripPath: false), "work")
        let panel = await PanelSaves([named("a", ["GetUser"]), named("c", ["Other"]), next])
        let store = panel.store
        store.openEdit("a")
        store.openDuplicate()
        store.form.graphQLNames = "GetCart"
        try await panel.elsewhere("c") { $0.graphQLOperations = ["GetCart"] }
        guard case .refused(let error) = await panel.save(), error.matchClash != nil else {
            Issue.record("not refused for the clash")
            return
        }
        store.form.pattern = "api.example.com/next"
        guard case .form(let errors) = await panel.save() else {
            Issue.record("not said on the form")
            return
        }
        #expect(errors.of(.match) == [Copy.matchClash(.otherGroups([next]))])
        #expect(store.formFailure == nil)
        store.form.pattern = "api.example.com/free"
        #expect(store.formFailure == nil && store.formErrors.of(.match).isEmpty)
        guard case .saved = await panel.save() else {
            Issue.record("not saved")
            return
        }
    }

    @Test func aRequestInTheLogFillsTheNewRulesName() throws {
        let row = try #require(RequestLog.rows(.array([.object([
            "method": .string("POST"), "url": .string("https://api.example.com/graphql"), "kind": .string("noMatch"), "status": .int(200),
            "graphqlOperation": .string("GetUser"),
        ])]), rules: [], timeZone: .gmt).first)
        let store = PanelStore(situation: AppSituation(status: ControllerStatus(power: .off, rules: []), certificate: nil))
        store.addRule(from: row)
        #expect(store.form.showsGraphQL && store.form.graphQLNames == "GetUser")
        #expect(store.form.pattern == "api.example.com/graphql")
    }

    /// The name field shows only while the answer hangs on a name, and follows the rules as they change.
    @Test func theAddressTestAsksForANameWhereARuleNeedsOne() async throws {
        let window = EditorWindow(rules: [named("a", ["GetUser"])])
        let store = window.store
        store.openSettings()
        store.addressTestText = "https://api.example.com/graphql"
        store.addressTestMethod = .POST
        store.runAddressTest()
        await window.settle()
        #expect(window.fields.contains { $0.placeholderString == Copy.addressTestGraphQLPlaceholder })
        store.addressTestGraphQL = "GetUser"
        store.runAddressTest()
        guard case .lines(let lines)? = store.addressTestShown else {
            Issue.record("no answer")
            return
        }
        #expect(lines.verdict == .taken)
        store.situation = AppSituation(status: ControllerStatus(power: .off, rules: [named("b", nil)]), certificate: nil)
        await window.settle()
        #expect(!window.fields.contains { $0.placeholderString == Copy.addressTestGraphQLPlaceholder })
    }
}

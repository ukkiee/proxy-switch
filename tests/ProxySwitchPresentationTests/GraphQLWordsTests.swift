import Foundation
import ProxySwitchApplication
import ProxySwitchCore
@testable import ProxySwitchPresentation
import Testing

/// How the panel shows and edits a rule limited to some GraphQL names.
@Suite struct GraphQLWordsTests {
    func named(_ id: String, _ names: Set<String>?, methods: Set<RuleMethod>? = nil, group: String? = nil) -> Rule {
        Rule(id: id, match: .pattern("api.example.com/graphql", stripPath: false), target: .local(port: 3000), group: group, methods: methods,
             graphQLOperations: names)
    }

    func saved(_ form: RuleForm, id: String = "n", others: [Rule] = []) throws -> Rule {
        try RuleFormCheck.check(form, id: id, source: .app, others: others).get()
    }

    func errors(_ form: RuleForm, id: String = "n", others: [Rule] = []) -> FormErrors {
        guard case .failure(let errors) = RuleFormCheck.check(form, id: id, source: .app, others: others) else { return FormErrors() }
        return errors
    }

    // MARK: Row

    @Test func theRowShortensTheNamesAndVoiceOverReadsThemAll() throws {
        let rules = [named("a", ["SaveCart", "GetUser", "GetMe"], methods: [.POST]), named("b", ["GetCart"]), named("c", nil)]
        for (language, short) in [(Language.korean, "GetMe 외 2"), (.english, "GetMe +2")] {
            let rows = Language.$bound.withValue(language) { RuleRows.rows(rules, answers: [:]) }
            #expect(rows.map(\.graphQLShown) == [short, "GetCart", nil])
            #expect(rows.map(\.spokenPattern) == ["POST GetMe, GetUser, SaveCart api.example.com/graphql",
                                                  "GetCart api.example.com/graphql", "api.example.com/graphql"])
        }
        #expect(RuleRows.matchText(rules[0]) == "POST GetMe, GetUser, SaveCart api.example.com/graphql")
    }

    /// Where the Controller will put it, so the row does not jump once saved.
    @Test func aRuleBeingSavedIsShownAboveTheOneThatTakesEveryName() {
        let rows = RuleRows.rows([named("rest", nil)], saving: named("new", ["GetUser"]), answers: [:])
        #expect(rows.map(\.id) == ["new", "rest"])
        #expect(rows.map(\.saving) == [true, false])
    }

    // MARK: Form

    @Test func namesTypedAreSavedAndBlankTakesEveryRequest() throws {
        var form = RuleForm(rule: named("n", nil))
        #expect(!form.showsGraphQL)
        form.graphQLNames = " GetUser, SaveCart  GetMe "
        #expect(try saved(form).graphQLOperations == ["GetUser", "SaveCart", "GetMe"])
        for blank in ["", "  ", "\t"] {
            form.graphQLNames = blank
            #expect(try saved(form).graphQLOperations == nil, "\(blank.debugDescription)")
        }
        var opened = RuleForm(rule: named("n", ["SaveCart", "GetUser"]))
        #expect(opened.showsGraphQL && opened.graphQLNames == "GetUser, SaveCart")
        #expect(try saved(opened) == named("n", ["SaveCart", "GetUser"]))
        opened.graphQLNames = ""
        #expect(try saved(opened).graphQLOperations == nil)
    }

    /// A comma alone too: read as blank, it would save a rule that takes every request.
    @Test(arguments: [("Get-User", "Get-User"), ("GetUser,,GetMe", nil), (",", nil), (" , ", nil), ("GetUser,", nil), (", GetUser", nil), ("GetUser 9a", "9a")] as [(String, String?)])
    func whatIsNoNameIsSaidUnderTheField(_ typed: String, _ named: String?) {
        for language in [Language.korean, .english] {
            Language.$bound.withValue(language) {
                var form = RuleForm(rule: self.named("n", nil))
                form.graphQLNames = typed
                let said = errors(form)
                #expect(said.of(.graphQL).count == 1)
                if let named { #expect(said.of(.graphQL).first?.contains(named) == true) }
                // Typing on takes it away.
                var fixed = form
                fixed.graphQLNames = "GetUser"
                #expect(RuleFormCheck.edited(said, from: form, to: fixed, id: "n", source: .app, others: []).isEmpty)
            }
        }
    }

    @Test func tooManyNamesAreRefusedUnderTheField() {
        var form = RuleForm(rule: named("n", nil))
        form.graphQLNames = (0..<33).map { "Op\($0)" }.joined(separator: " ")
        #expect(errors(form).of(.graphQL) == [Copy.ruleProblem(.graphQLOperations(.tooMany))])
    }

    /// A duplicate starts on its original's names; other names, or none, are another rule.
    @Test func aDuplicateIsSavedOnceItsNamesDiffer() throws {
        let original = named("a", ["GetUser"])
        var copy = RuleForm(duplicating: original)
        #expect(errors(copy, others: [original]).of(.match) == [Copy.duplicateSamePattern])
        copy.graphQLNames = "GetUser, GetCart"
        #expect(!errors(copy, others: [original]).of(.match).isEmpty)
        copy.graphQLNames = "GetCart"
        #expect(try saved(copy, others: [original]).graphQLOperations == ["GetCart"])
        copy.graphQLNames = ""
        #expect(try saved(copy, others: [original]).graphQLOperations == nil)
    }

    @Test func anEditOntoAnotherRulesNamesIsRefusedInWordsAboutNames() {
        let user = named("a", ["GetUser"]), cart = named("b", ["GetCart"])
        var form = RuleForm(rule: cart)
        form.graphQLNames = "GetCart, GetUser"
        for language in [Language.korean, .english] {
            let said = Language.$bound.withValue(language) { errors(form, id: "b", others: [user]).of(.match) }
            #expect(said.count == 1 && said.first?.contains("GraphQL") == true)
        }
        // Clearing the names makes it the rule for the rest, which a named one is not in the way of.
        form.graphQLNames = ""
        #expect(errors(form, id: "b", others: [user]).isEmpty)
        #expect(!errors(form, id: "b", others: [named("c", nil)]).of(.match).isEmpty)
    }

    // MARK: Requests

    func record(_ more: [String: JSONValue]) -> JSONValue {
        .object(["time": .string("2026-12-16T00:00:00Z"), "method": .string("POST"), "url": .string("https://api.example.com/graphql"),
                 "status": .int(200), "durationMilliseconds": .int(3)].merging(more) { _, new in new })
    }

    @Test func aRequestShowsItsNameAndHandsItToANewRule() throws {
        let rows = RequestLog.rows(.array([record(["kind": .string("noMatch"), "graphqlOperation": .string("GetUser")]), record(["kind": .string("noMatch")])]),
                                   rules: [], timeZone: .gmt)
        let plain = rows[0], named = rows[1]
        #expect(named.graphQL == "GetUser" && plain.graphQL == nil)
        #expect(named.accessibilityLabel.contains("POST GetUser api.example.com/graphql"))
        #expect(!plain.accessibilityLabel.contains("GetUser"))
        // With names the pattern keeps the path: only the GraphQL address is read for one.
        #expect(named.newRulePattern == "api.example.com/graphql")
        #expect(plain.newRulePattern == "api.example.com")
    }

    // MARK: Import and address test

    @Test func theAddressTestAsksForANameOnlyWhereTheAnswerHangsOnIt() throws {
        let status = ControllerStatus(power: .off, rules: [named("user", ["GetUser"]), named("rest", nil),
                                                           rule("web", "app.example.com", .local(port: 3000))])
        func lines(_ url: String, _ method: RuleMethod = .POST, _ typed: String = "") throws -> AddressTestLines {
            let shown = AddressTestShown.run(url, method: method, graphQL: typed, status: status)
            guard case .lines(let lines) = shown else { throw AddressTestWordsTests.Mismatch(shown: shown) }
            return lines
        }
        let url = "https://api.example.com/graphql"
        try Language.$bound.withValue(.english) {
            #expect(try !lines("https://app.example.com/", .POST, "GetUser").asksGraphQLName)
            #expect(try !lines(url, .GET).asksGraphQLName)
            let open = try lines(url)
            #expect(open.asksGraphQLName && open.verdict == .dependsOnGraphQLName && open.passedOver == nil)
            #expect(open.headline.contains("GetUser"))
            let taken = try lines(url, .POST, " GetUser ")
            #expect(taken.verdict == .taken && taken.headline.hasPrefix("Rule 1 (GetUser api.example.com/graphql) takes it"))
            // The field stays, so another name can be tried.
            #expect(taken.asksGraphQLName && taken.graphQLNameError == nil)
            let other = try lines(url, .POST, "GetCart")
            #expect(other.headline.hasPrefix("Rule 2"))
            #expect(other.passedOver == "Other GraphQL names only: Rule 1 (GetUser api.example.com/graphql)")
            let wrong = try lines(url, .POST, "Get-User")
            #expect(wrong.verdict == .dependsOnGraphQLName && wrong.asksGraphQLName)
            #expect(wrong.graphQLNameError == Copy.ruleProblem(.graphQLOperations(.notAllowed("Get-User"))))
        }
    }

    /// The rule above takes it whatever its name is, so no name is asked for.
    @Test func theAddressTestSaysARuleBelowTheOneForTheRestIsHidden() throws {
        func lines(_ rules: [Rule]) throws -> AddressTestLines {
            let shown = AddressTestShown.run("https://api.example.com/graphql", method: .POST, status: ControllerStatus(power: .off, rules: rules))
            guard case .lines(let lines) = shown else { throw AddressTestWordsTests.Mismatch(shown: shown) }
            return lines
        }
        let user = named("user", ["GetUser"]), rest = named("rest", nil)
        for language in [Language.korean, .english] {
            try Language.$bound.withValue(language) {
                let hidden = try lines([rest, user])
                #expect(hidden.verdict == .taken && !hidden.asksGraphQLName)
                #expect(hidden.passedOver == language.text("1번 규칙(api.example.com/graphql)에 가려짐: 2번 규칙(GetUser api.example.com/graphql)",
                                                           "Below Rule 1 (api.example.com/graphql), which takes it first: Rule 2 (GetUser api.example.com/graphql)"))
                #expect(try lines([user, rest]).asksGraphQLName)
            }
        }
    }

    @Test func aValueChangedElsewhereIsNamed() {
        for language in [Language.korean, .english] {
            #expect(Language.$bound.withValue(language) { Copy.staleEdit(StaleEdit(opened: named("a", nil), now: named("a", ["GetUser"]))) }.contains("GraphQL"))
        }
    }
}

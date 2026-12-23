import Foundation
import Testing
@testable import ProxySwitchCore

/// Rules limited to some GraphQL names: matched, compared with other rules,
/// placed among them and stored.
@Suite struct GraphQLRuleTests {
    let address = "https://api.example.com/graphql"

    func named(_ id: String, _ names: Set<String>?, methods: Set<RuleMethod>? = nil, pattern: String = "api.example.com/graphql",
               port: Int = 3000, group: String? = nil) -> Rule {
        var one = patternRule(id, pattern, .local(port: port))
        one.graphQLOperations = names
        one.methods = methods
        one.group = group
        return one
    }

    func ruleID(_ decision: Decision) -> String? {
        switch decision {
        case .forward(let forwarding): forwarding.rule.id
        case .passthrough(let taken): taken.rule.id
        case .needsGraphQLName(let ref): "needs " + ref.id
        case .noMatch: nil
        case .undecidable(let ref, _): "undecidable " + ref.id
        }
    }

    // MARK: Deciding

    @Test func aRequestGoesToTheRuleWithItsNameElseOnToTheNext() throws {
        let rules = try book([named("user", ["GetUser", "GetMe"]), named("cart", ["GetCart"]), named("rest", nil)])
        let url = try request(address)
        func taker(_ name: GraphQLRequestName) -> String? { ruleID(rules.decide(url, method: "POST", headers: [], graphQL: name)) }
        #expect(taker(.named("GetMe")) == "user")
        #expect(taker(.named("GetCart")) == "cart")
        #expect(taker(.named("getuser")) == "rest")
        #expect(taker(.absent) == "rest")
        #expect(taker(.unread) == "needs user")
        // Not sent on, not even to a rule that takes every name.
        for why in GraphQLUnreadable.allCases {
            #expect(rules.decide(url, method: "POST", headers: [], graphQL: .unreadable(why))
                == .undecidable(RuleRef(index: 0, id: "user", name: nil), .graphQL(why)))
        }
        #expect(ruleID(try book([named("user", ["GetUser"])]).decide(url, method: "POST", headers: [], graphQL: .absent)) == nil)
    }

    /// The name is asked for only when a rule that needs it is reached:
    /// every other request is sent on without its body being held.
    @Test func theNameIsNeededOnlyWhereARuleWithNamesIsReached() throws {
        var off = named("off", ["GetUser"])
        off.enabled = false
        let rules = try book([off, named("gets", ["GetUser"], methods: [.GET]), named("all", nil), named("below", ["GetUser"]),
                              named("other", ["GetUser"], pattern: "other.example.com")])
        #expect(ruleID(rules.decide(try request(address), method: "POST", headers: [])) == "all")
        #expect(ruleID(rules.decide(try request(address), method: "GET", headers: [])) == "needs gets")
        #expect(ruleID(rules.decide(try request("https://api.example.com/rest"), method: "POST", headers: [])) == nil)
        #expect(ruleID(rules.decide(try request("https://other.example.com/"), method: "POST", headers: [])) == "needs other")
    }

    /// A preflight and a WebSocket have no operation to read, now or later.
    @Test func aPreflightAndAWebSocketPassARuleWithNamesBy() throws {
        let rules = try book([named("user", ["GetUser"], methods: [.POST, .GET]), named("rest", nil)])
        let url = try request(address)
        let preflight = [HTTPHeaderField(name: "Origin", value: "https://app.example.com"),
                         HTTPHeaderField(name: "Access-Control-Request-Method", value: "POST")]
        #expect(ruleID(rules.decide(url, method: "OPTIONS", headers: preflight)) == "rest")
        #expect(ruleID(rules.decide(try request("wss://api.example.com/graphql"), method: "GET", headers: [])) == "rest")
    }

    /// The one asking about OPTIONS too, whose own method is the asked one:
    /// waiting for a name in it would hold a request that has none.
    @Test func aPreflightForAnOptionsRequestPassesARuleWithNamesBy() throws {
        let rules = try book([named("user", ["GetUser"]), named("rest", nil)])
        let url = try request(address)
        func asking(_ values: [String]) -> [HTTPHeaderField] { values.map { HTTPHeaderField(name: "Access-Control-Request-Method", value: $0) } }
        #expect(ruleID(rules.decide(url, method: "OPTIONS", headers: asking(["OPTIONS"]))) == "rest")
        let test = rules.test(url, method: .OPTIONS, preflight: true)
        #expect(test.verdict == .taken && test.rule?.id == "rest")
        // An OPTIONS request that asks about no method, or about no one method, is not a preflight.
        for headers in [asking([]), asking(["POST", "GET"]), asking(["P T"])] {
            #expect(ruleID(rules.decide(url, method: "OPTIONS", headers: headers)) == "needs user")
        }
    }

    /// A regex that cannot be run stops only the requests that could be its rule's.
    @Test func aRuleTheNameRulesOutDoesNotStopTheRequestByItsRegex() throws {
        func longest(_ name: String, regex: String = "https://.*") -> Rule {
            Rule(id: name, match: .regex(regex, hosts: ["api.example.com"], stripPrefix: nil), target: .local(port: 3000), graphQLOperations: ["GetUser"])
        }
        let rules = try book([longest("regex"), named("rest", nil)])
        let tail = "/graphql?a=" + String(repeating: "a", count: RuleBook.regexInputLimit)
        let url = try request("https://api.example.com" + tail)
        func taker(_ name: GraphQLRequestName) -> String? { ruleID(rules.decide(url, method: "POST", headers: [], graphQL: name)) }
        #expect(taker(.named("GetCart")) == "rest")
        #expect(taker(.absent) == "rest")
        #expect(taker(.named("GetUser")) == "undecidable regex")
        // Before a body is read for its name: that would hold a request the regex may stop anyway.
        #expect(taker(.unread) == "undecidable regex")
        let preflight = [HTTPHeaderField(name: "Access-Control-Request-Method", value: "POST")]
        #expect(ruleID(rules.decide(url, method: "OPTIONS", headers: preflight)) == "rest")
        #expect(ruleID(rules.decide(try request("wss://api.example.com" + tail), method: "GET", headers: [])) == "rest")
        #expect(rules.test(url, method: .GET).rule?.id == "rest")
        #expect(rules.test(url, method: .POST, graphQL: "GetCart").rule?.id == "rest")
        #expect(rules.test(url, method: .POST).verdict == .undecidable)
    }

    /// A redirect is followed with a GET, whose name is only what the new
    /// address says, or with the request's own method, body and name.
    @Test func aLocationIsRewrittenOnlyWhenTheFollowUpKeepsAName() throws {
        let sent = { (to: String) in [HTTPHeaderField(name: "Location", value: "http://localhost:3000" + to)] }
        func location(_ rules: RuleBook, _ to: String, status: Int, name: String) throws -> String? {
            let plan = try forwarding(rules.decide(try request(address), method: "POST", headers: [], graphQL: .named(name))).response
            return rules.responseHead(sent(to), status: status, plan: plan, requestHeaders: []).headers.first?.value
        }
        let one = try book([named("user", ["GetUser"])])
        #expect(try location(one, "/graphql", status: 303, name: "GetUser") == "http://localhost:3000/graphql")
        #expect(try location(one, "/graphql", status: 307, name: "GetUser") == "http://localhost:3000/graphql")
        #expect(try location(one, "/graphql?operationName=GetUser", status: 303, name: "GetUser")
            == "https://api.example.com/graphql?operationName=GetUser")
        // The GET would go to another rule.
        let two = try book([named("cart", ["GetCart"], port: 4000), named("user", ["GetUser"])])
        #expect(try location(two, "/graphql?operationName=GetUser", status: 307, name: "GetUser")
            == "https://api.example.com/graphql?operationName=GetUser")
        #expect(try location(two, "/graphql?operationName=GetCart", status: 303, name: "GetUser")
            == "http://localhost:3000/graphql?operationName=GetCart")
    }

    // MARK: Beside other rules

    @Test(arguments: [
        (["GetUser"], ["GetUser", "GetCart"], true),
        (["GetUser"], ["GetCart"], false),
        (["GetUser"], ["getUser"], false),
        (nil, ["GetUser"], false),
        (["GetUser"], nil, false),
        (nil, nil, true),
    ] as [(Set<String>?, Set<String>?, Bool)])
    func rulesOnOneMatchClashOnlyWhenTheirNamesDo(one: Set<String>?, other: Set<String>?, clash: Bool) throws {
        let first = named("a", one), second = named("b", other, port: 4000)
        #expect(RuleBook.sameMatch(first, second) == clash)
        #expect(!RuleBook.sameMatch(named("a", one, methods: [.GET]), named("b", other, methods: [.POST])))
        let plan = try ImportPlan.make(importing: ConfigFile(rules: [second]).encoded(), into: [first], mode: .append, newID: { "n" })
        #expect(plan.conflicts.map(\.reason) == (clash ? [.sameMatchDifferentRule] : []))
        #expect(plan.additions.count == (clash ? 0 : 1))
        let elsewhere = named("b", other, port: 4000, group: "staging")
        #expect(RuleGroups.onInOtherGroups(sameMatchAs: first, in: [first, elsewhere]).map(\.id) == (clash ? ["b"] : []))
    }

    /// Below the rule that takes everything, a rule with names would never be reached.
    @Test func aNewRuleWithNamesGoesRightAboveTheFirstThatTakesEveryName() {
        let list = [named("top", nil, pattern: "app.example.com"), named("cart", ["GetCart"]), named("gets", nil, methods: [.GET]),
                    named("rest", nil), named("end", nil, pattern: "end.example.com")]
        func ids(_ rule: Rule) -> [String] { RuleBook.adding(rule, to: list).map(\.id) }
        #expect(ids(named("new", ["GetUser"])) == ["top", "cart", "new", "gets", "rest", "end"])
        #expect(ids(named("new", ["GetUser"], methods: [.POST])) == ["top", "cart", "gets", "new", "rest", "end"])
        #expect(ids(named("new", ["GetUser"], pattern: "new.example.com")).last == "new")
        #expect(ids(named("new", nil)).last == "new")
    }

    @Test func anImportPutsRulesWithNamesAboveTheOneThatTakesEveryName() throws {
        let rest = named("rest", nil), other = named("other", nil, pattern: "app.example.com")
        let incoming = [named("q1", ["GetUser"], port: 4000), named("q2", ["GetCart"], port: 4001), named("last", nil, pattern: "z.example.com")]
        let plan = try ImportPlan.make(importing: ConfigFile(rules: incoming).encoded(), into: [rest, other], mode: .append, newID: { "n" })
        let after = plan.result
        #expect(after.map(\.graphQLOperations) == [["GetUser"], ["GetCart"], nil, nil, nil])
        // Imported again it is the same list.
        let again = try ImportPlan.make(importing: ConfigFile(rules: incoming).encoded(), into: after, mode: .append, newID: { "n" })
        #expect(again.duplicates.count == 3 && again.additions.isEmpty && again.conflicts.isEmpty)
    }

    // MARK: Address test

    @Test func theAddressTestSaysItHangsOnTheNameUntilOneIsGiven() throws {
        let rules = try book([named("user", ["GetUser"]), named("rest", nil)])
        let url = try request(address)
        let open = rules.test(url, method: .POST)
        #expect(open.verdict == .dependsOnGraphQLName)
        #expect(open.rule?.id == "user")
        // What the rules below do is not known either, so nothing is said of them.
        #expect(open.passedOver.isEmpty && open.sentTo == nil)
        let taken = rules.test(url, method: .POST, graphQL: "GetUser")
        #expect(taken.verdict == .taken && taken.rule?.id == "user")
        let other = rules.test(url, method: .POST, graphQL: "GetCart")
        #expect(other.verdict == .taken && other.rule?.id == "rest")
        #expect(other.passedOver.map(\.reason) == [.graphQL(["GetUser"])])
        // A GET's name is in the address asked about, and a preflight has none.
        #expect(rules.test(url, method: .GET).rule?.id == "rest")
        #expect(rules.test(try request(address + "?operationName=GetUser"), method: .GET).rule?.id == "user")
        #expect(rules.test(url, method: .POST, preflight: true).rule?.id == "rest")
    }

    /// Below a rule that takes every name, a rule with names gets no request
    /// whatever the name is, so the name is not what kept it from this one.
    @Test func aRuleWithNamesBelowTheOneForTheRestIsHiddenWhileTheNameIsNotKnown() throws {
        let rules = try book([named("rest", nil), named("user", ["GetUser"])])
        let url = try request(address)
        let hidden = [AddressTest.Reason.hidden(by: RuleRef(index: 0, id: "rest", name: nil))]
        #expect(rules.test(url, method: .POST).passedOver.map(\.reason) == hidden)
        #expect(rules.test(url, method: .POST, graphQL: "GetUser").passedOver.map(\.reason) == hidden)
        // Known to be another, or to be none.
        #expect(rules.test(url, method: .POST, graphQL: "GetCart").passedOver.map(\.reason) == [.graphQL(["GetUser"])])
        #expect(rules.test(url, method: .GET).passedOver.map(\.reason) == [.graphQL(["GetUser"])])
        #expect(rules.test(url, method: .POST, preflight: true).passedOver.map(\.reason) == [.graphQL(["GetUser"])])
    }

    // MARK: Stored

    func file(names: String) -> Data {
        Data(#"{"version":1,"rules":[{"id":"a","enabled":true,"match":{"kind":"pattern","pattern":"api.example.com"},"target":{"kind":"local","port":3000},"keepHost":false,"rewriteOrigin":false,"headers":[],"graphqlOperations":\#(names)}]}"#.utf8)
    }

    @Test func namesAreStoredOnlyWhenSetSortedAndReadBack() throws {
        let rule = named("a", ["SaveUser", "GetUser"])
        let data = ConfigFile(rules: [rule]).encoded()
        let stored = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(stored["version"] as? Int == 1)
        #expect((stored["rules"] as? [[String: Any]])?.first?["graphqlOperations"] as? [String] == ["GetUser", "SaveUser"])
        #expect(try ConfigFile.parse(data).rules == [rule])
        #expect(!String(decoding: ConfigFile(rules: [named("a", nil)]).encoded(), as: UTF8.self).contains("graphqlOperations"))
    }

    @Test func aFileCountsRepeatsOnceAndRefusesWhatIsNoName() throws {
        #expect(try ConfigFile.parse(file(names: #"["GetUser","GetUser","getUser"]"#)).rules.first?.graphQLOperations == ["GetUser", "getUser"])
        #expect(throws: ConfigFileError.unknownValue(at: "rules[0].graphqlOperations[1]", value: "Get-User")) {
            try ConfigFile.parse(file(names: #"["GetUser","Get-User"]"#))
        }
        #expect(throws: ConfigFileError.self) { try ConfigFile.parse(file(names: #""GetUser""#)) }
        #expect(RuleBook.problems(in: try ConfigFile.parse(file(names: "[]"))).map(\.reason) == [.graphQLOperations(.empty)])
        let many = "[" + (0..<33).map { "\"Op\($0)\"" }.joined(separator: ",") + "]"
        #expect(RuleBook.problems(in: try ConfigFile.parse(file(names: many))).map(\.reason) == [.graphQLOperations(.tooMany)])
    }
}

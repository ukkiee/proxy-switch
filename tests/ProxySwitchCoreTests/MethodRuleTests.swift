import Foundation
import Testing
@testable import ProxySwitchCore

/// Rules limited to some request methods: how they are read, matched,
/// compared with other rules and stored.
@Suite struct MethodRuleTests {
    func limited(_ id: String, _ pattern: String, _ target: RuleTarget, _ methods: Set<RuleMethod>?, group: String? = nil) -> Rule {
        var one = patternRule(id, pattern, target)
        one.methods = methods
        one.group = group
        return one
    }

    func ruleID(_ decision: Decision) -> String? {
        switch decision {
        case .forward(let forwarding): forwarding.rule.id
        case .passthrough(let taken): taken.rule.id
        case .noMatch, .undecidable, .needsGraphQLName: nil
        }
    }

    @Test func typedMethodsReadWithoutCaseAndOtherWordsAreRefused() {
        #expect(RuleMethod.parse(["post, Get", "POST"]) == .success([.GET, .POST]))
        #expect(RuleMethod.parse(["options"]) == .success([.OPTIONS]))
        #expect(RuleMethod.parse(["TRACE"]) == .failure(.notAllowed("TRACE")))
        #expect(RuleMethod.parse(["GET", "connect"]) == .failure(.notAllowed("connect")))
        #expect(RuleMethod.parse(["PROPFIND"]) == .failure(.notAllowed("PROPFIND")))
        #expect(RuleMethod.parse(["GET,"]) == .failure(.empty))
        #expect(RuleMethod.parse([]) == .failure(.empty))
        #expect(RuleMethod.text([.DELETE, .GET, .POST]) == "GET, POST, DELETE")
    }

    /// Two rules on one path: reads go to the dev server, writes get a forced
    /// failure; a method neither takes is no rule's and reaches the real server.
    @Test func aRequestWhoseMethodARuleDoesNotTakeGoesOnToTheNextRule() throws {
        var writes = limited("writes", "app.example.com/api", .local(port: 4000), [.POST, .PUT])
        writes.forcedStatus = 500
        let rules = try book([writes, limited("reads", "app.example.com/api", .local(port: 3000), [.GET])])
        let url = try request("https://app.example.com/api/orders")
        #expect(ruleID(rules.decide(url, method: "POST", headers: [])) == "writes")
        #expect(try forwarding(rules.decide(url, method: "POST", headers: [])).forcedStatus == 500)
        #expect(ruleID(rules.decide(url, method: "GET", headers: [])) == "reads")
        #expect(rules.decide(url, method: "DELETE", headers: []) == .noMatch)
        // Methods are case-sensitive: "post" is not POST (RFC 9110 9.1).
        #expect(rules.decide(url, method: "post", headers: []) == .noMatch)
        #expect(rules.decide(url, method: "PROPFIND", headers: []) == .noMatch)
    }

    @Test func aRuleForEveryMethodTakesAnyMethodBelowALimitedOne() throws {
        let rules = try book([limited("post", "app.example.com", .local(port: 4000), [.POST]),
                              limited("rest", "app.example.com/api", .local(port: 3000), nil)])
        let url = try request("https://app.example.com/api")
        #expect(ruleID(rules.decide(url, method: "POST", headers: [])) == "post")
        #expect(ruleID(rules.decide(url, method: "PROPFIND", headers: [])) == "rest")
        #expect(ruleID(rules.decide(url, method: "GET", headers: [])) == "rest")
    }

    /// A browser sends OPTIONS before a cross-origin POST; a POST-only rule
    /// that missed it would never see the POST.
    @Test func aPreflightIsMatchedByTheMethodItAsksAbout() throws {
        let rules = try book([limited("post", "app.example.com/api", .local(port: 4000), [.POST]),
                              limited("options", "app.example.com/api", .local(port: 3000), [.OPTIONS])])
        let url = try request("https://app.example.com/api")
        let origin = HTTPHeaderField(name: "Origin", value: "https://web.example.com")
        let asks = { (method: String) in HTTPHeaderField(name: "Access-Control-Request-Method", value: method) }
        #expect(ruleID(rules.decide(url, method: "OPTIONS", headers: [origin, asks("POST")])) == "post")
        #expect(rules.decide(url, method: "OPTIONS", headers: [origin, asks("DELETE")]) == .noMatch)
        // Not a preflight: matched by its own method.
        #expect(ruleID(rules.decide(url, method: "OPTIONS", headers: [origin])) == "options")
        #expect(ruleID(rules.decide(url, method: "OPTIONS", headers: [asks("POST"), asks("PUT")])) == "options")
        #expect(ruleID(rules.decide(url, method: "OPTIONS", headers: [asks("POST, PUT")])) == "options")
        // Only an OPTIONS asks: a POST carrying the header is still a POST.
        #expect(ruleID(rules.decide(url, method: "POST", headers: [asks("OPTIONS")])) == "post")
    }

    @Test(arguments: [
        (nil, nil, true),
        (nil, [RuleMethod.POST], true),
        ([RuleMethod.GET], nil, true),
        ([RuleMethod.GET], [RuleMethod.POST], false),
        ([RuleMethod.GET, .POST], [RuleMethod.POST, .PUT], true),
        ([RuleMethod.HEAD], [RuleMethod.GET], false),
    ] as [(Set<RuleMethod>?, Set<RuleMethod>?, Bool)])
    func rulesOnOneMatchClashOnlyWhenTheirMethodsOverlap(one: Set<RuleMethod>?, other: Set<RuleMethod>?, clash: Bool) throws {
        let first = limited("a", "app.example.com/api", .local(port: 3000), one)
        let second = limited("b", "app.example.com/api/", .local(port: 4000), other)
        #expect(RuleBook.sameMatch(first, second) == clash)
        #expect(!RuleBook.sameMatch(first, limited("c", "app.example.com/web", .local(port: 3000), one)))
        // Import: the same match in one group is a conflict only on a shared method.
        let plan = try ImportPlan.make(importing: ConfigFile(rules: [second]).encoded(), into: [first], mode: .append, newID: { "n" })
        #expect(plan.conflicts.map(\.reason) == (clash ? [.sameMatchDifferentRule] : []))
        #expect(plan.additions.count == (clash ? 0 : 1))
        // Groups: a rule on in another group blocks only on a shared method.
        let elsewhere = limited("b", "app.example.com/api", .local(port: 4000), other, group: "staging")
        #expect(RuleGroups.onInOtherGroups(sameMatchAs: first, in: [first, elsewhere]).map(\.id) == (clash ? ["b"] : []))
    }

    /// QUERY (RFC 10008) is last, so lists stored and printed before it keep their order.
    @Test func queryReadsLikeTheOthersAndComesLast() throws {
        #expect(RuleMethod.allCases.map(\.rawValue) == ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS", "QUERY"])
        #expect(RuleMethod.parse(["query, post"]) == .success([.POST, .QUERY]))
        #expect(RuleMethod.text([.QUERY, .OPTIONS, .GET]) == "GET, OPTIONS, QUERY")
        #expect(try ConfigFile.parse(file(methods: #"["Query","get"]"#)).rules.first?.methods == [.GET, .QUERY])
        let rules = try book([limited("q", "app.example.com/search", .local(port: 3000), [.QUERY])])
        let url = try request("https://app.example.com/search")
        #expect(ruleID(rules.decide(url, method: "QUERY", headers: [])) == "q")
        // fetch upper-cases only the methods it knows, so "query" arrives as written and is another method.
        #expect(rules.decide(url, method: "query", headers: []) == .noMatch)
    }

    @Test func importingTheSameRuleWithOtherMethodsIsNotADuplicate() throws {
        let get = limited("a", "app.example.com", .local(port: 3000), [.GET])
        let again = try ImportPlan.make(importing: ConfigFile(rules: [get]).encoded(), into: [get], mode: .append, newID: { "n" })
        #expect(again.duplicates.map(\.id) == ["a"])
        let headOnly = limited("a", "app.example.com", .local(port: 3000), [.HEAD])
        let other = try ImportPlan.make(importing: ConfigFile(rules: [headOnly]).encoded(), into: [get], mode: .append, newID: { "n" })
        #expect(other.duplicates.isEmpty)
        #expect(other.additions.map(\.methods) == [[.HEAD]])
    }

    @Test func methodsAreStoredOnlyWhenSetInTheirOwnOrderAndReadBack() throws {
        let rule = limited("a", "app.example.com", .local(port: 3000), [.DELETE, .POST, .GET])
        let data = ConfigFile(rules: [rule]).encoded()
        let stored = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let first = try #require((stored["rules"] as? [[String: Any]])?.first)
        #expect(first["methods"] as? [String] == ["GET", "POST", "DELETE"])
        #expect(try ConfigFile.parse(data).rules == [rule])
        let plain = String(decoding: ConfigFile(rules: [patternRule("a", "app.example.com", .local(port: 3000))]).encoded(), as: UTF8.self)
        #expect(!plain.contains("methods"))
    }

    func file(methods: String) -> Data {
        Data(#"{"version":1,"rules":[{"id":"a","enabled":true,"match":{"kind":"pattern","pattern":"app.example.com"},"target":{"kind":"local","port":3000},"keepHost":false,"rewriteOrigin":false,"headers":[],"methods":\#(methods)}]}"#.utf8)
    }

    @Test func aFileIsReadWithoutCaseAndRefusesOtherMethods() throws {
        #expect(try ConfigFile.parse(file(methods: #"["post","Get","POST"]"#)).rules.first?.methods == [.GET, .POST])
        #expect(throws: ConfigFileError.unknownValue(at: "rules[0].methods[1]", value: "TRACE")) {
            try ConfigFile.parse(file(methods: #"["GET","TRACE"]"#))
        }
        let empty = try ConfigFile.parse(file(methods: "[]"))
        #expect(RuleBook.problems(in: empty).map(\.reason) == [.methodsEmpty])
    }

    /// A method list only narrows what a rule takes: a passthrough rule may
    /// carry one, as "only POST to the real server".
    @Test func aPassthroughRuleMayTakeOnlySomeMethods() throws {
        let rules = try book([limited("real", "app.example.com/api", .passthrough, [.POST]),
                              limited("dev", "app.example.com", .local(port: 3000), nil)])
        let url = try request("https://app.example.com/api")
        #expect(ruleID(rules.decide(url, method: "POST", headers: [])) == "real")
        #expect(ruleID(rules.decide(url, method: "GET", headers: [])) == "dev")
    }

    /// A redirect is followed with GET or the request's own method, so a
    /// POST-only rule's Location is left as sent: the GET after a 303 would
    /// not come back to it.
    @Test func aLocationIsRewrittenOnlyWhenEveryFollowUpComesBackToTheRule() throws {
        let rules = try book([limited("post", "app.example.com", .local(port: 3000), [.POST])])
        let forward = try forwarding(rules.decide(try request("https://app.example.com/form"), method: "POST", headers: []))
        let sent = [HTTPHeaderField(name: "Location", value: "http://localhost:3000/done")]
        #expect(rules.responseHead(sent, status: 303, plan: forward.response, requestHeaders: []).headers == sent)
        let both = try book([limited("rw", "app.example.com", .local(port: 3000), [.GET, .POST])])
        let again = try forwarding(both.decide(try request("https://app.example.com/form"), method: "POST", headers: []))
        #expect(both.responseHead(sent, status: 303, plan: again.response, requestHeaders: []).headers.first?.value == "https://app.example.com/done")
    }
}

/// The sum of every forced body in one list, checked at save.
@Suite struct ForcedBodyTotalTests {
    func bodied(_ id: String, bytes: Int) -> Rule {
        var one = patternRule(id, "\(id).example.com", .local(port: 3000))
        one.forcedStatus = 503
        one.forcedBody = String(repeating: "x", count: bytes)
        return one
    }

    @Test func aSaveOverTheTotalIsRefusedOnTheRuleThatTakesItOver() {
        let each = RuleBook.forcedBodyLimit
        let fits = (0..<(RuleBook.forcedBodyTotalLimit / each)).map { bodied("r\($0)", bytes: each) }
        #expect(RuleBook.saveProblems(in: ConfigFile(rules: fits)).isEmpty)
        let over = fits + [patternRule("plain", "plain.example.com", .local(port: 3000)), bodied("last", bytes: 1)]
        #expect(RuleBook.saveProblems(in: ConfigFile(rules: over)) == [RuleProblem(index: over.count - 1, id: "last", reason: .forcedBodiesTooLarge)])
        // Apart from one body over its own limit.
        #expect(RuleBook.problems(in: ConfigFile(rules: [bodied("big", bytes: each + 1)])).map(\.reason) == [.forcedBody(.tooLarge)])
        // A file saved before the total existed still loads and routes.
        #expect(RuleBook.problems(in: ConfigFile(rules: over)).isEmpty)
        #expect((try? RuleBook(ConfigFile(rules: over))) != nil)
    }

    @Test func theStoreRefusesASaveOverTheTotalAndReadsOneBack() throws {
        let fs = FakeFileSystem()
        let store = ConfigStore(fileSystem: fs, path: "/s/settings.json")
        let over = (0...(RuleBook.forcedBodyTotalLimit / RuleBook.forcedBodyLimit)).map { bodied("r\($0)", bytes: RuleBook.forcedBodyLimit) }
        #expect(throws: ConfigSaveError.invalidRules([RuleProblem(index: over.count - 1, id: "r\(over.count - 1)", reason: .forcedBodiesTooLarge)])) {
            try store.save(ConfigFile(rules: over))
        }
        #expect(fs.file("/s/settings.json") == nil)
        fs.put(String(decoding: ConfigFile(rules: over).encoded(), as: UTF8.self), at: "/s/settings.json")
        guard case .loaded(let read) = store.load() else {
            Issue.record("a file over the total did not load")
            return
        }
        #expect(read.rules.count == over.count)
    }
}

import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

/// Every setting away from its default, and together still passing the checks,
/// but `replaceResponseBody`: the checks refuse it beside a forced status.
let fullRule = Rule(
    id: "full", name: "staging-api", note: "payments on staging", enabled: false, source: .cli,
    match: .pattern("api.example.com/v1", stripPath: true), target: .remote("https://staging.example.com"),
    keepHost: true, rewriteOrigin: true, headers: [HeaderSetting(name: "X-Debug", value: "1")],
    cors: true, cacheOff: true, responseHeaders: [ResponseHeader(name: "X-Frame-Options", value: "DENY")],
    keepResponseAddresses: true, delayMilliseconds: 1500, forcedStatus: 503,
    forcedBody: #"{"error":"maintenance"}"#, group: "staging", methods: [.POST], graphQLOperations: ["SaveOrder"],
    dropHeaders: ["X-Old"], dropResponseHeaders: ["Server"], cookies: [CookieSetting(name: "flag", value: "on")],
    dropCookies: ["tracking"], responseCookies: ["seen=1; Path=/"], dropResponseCookies: ["ads"],
    replaceRequestBody: RequestBodySetting(text: #"{"amount":1}"#))

/// The stored properties of `rule` that still hold `Rule`'s defaults: a
/// fixture with none of them shows a copy that drops a setting, including
/// one added to `Rule` later.
func settingsAtDefault(_ rule: Rule) -> [String] {
    let plain = Rule(id: "", match: .pattern("", stripPath: false), target: .local(port: 0))
    let defaults = Dictionary(uniqueKeysWithValues: Mirror(reflecting: plain).children.compactMap { child in
        child.label.map { ($0, String(describing: child.value)) }
    })
    return Mirror(reflecting: rule).children.compactMap { child in
        guard let label = child.label, defaults[label] == String(describing: child.value) else { return nil }
        return label
    }
}

/// The stored properties outside `except` whose values differ between the two rules.
func differingSettings(_ one: Rule, _ other: Rule, except: Set<String>) -> [String] {
    let theirs = Dictionary(uniqueKeysWithValues: Mirror(reflecting: other).children.compactMap { child in
        child.label.map { ($0, String(describing: child.value)) }
    })
    return Mirror(reflecting: one).children.compactMap { child in
        guard let label = child.label, !except.contains(label), theirs[label] != String(describing: child.value) else { return nil }
        return label
    }
}

/// The edit screen's "복제": the add form it opens and the rule that form saves.
@Suite struct RuleDuplicateTests {
    @Test func theFixtureSetsEverySetting() {
        #expect(settingsAtDefault(fullRule) == ["replaceResponseBody"])
        #expect(RuleBook.problems(in: ConfigFile(rules: [fullRule])) == [])
    }

    @Test func theFormCarriesEverySettingButTheName() {
        let form = RuleForm(duplicating: fullRule)
        #expect(form.pattern == "api.example.com/v1")
        #expect(form.name == nil)
        #expect(form.duplicating == fullRule)
        #expect(form.setWithPxsNote != nil)
        #expect(form.showsAdvanced)
    }

    @Test func savedOnANewPatternItIsTheSameRuleUnderANewID() throws {
        var form = RuleForm(duplicating: fullRule)
        form.pattern = "api.example.com/v2"
        let saved = try RuleFormCheck.check(form, id: "new", source: .app, others: [fullRule]).get()
        #expect(differingSettings(fullRule, saved, except: ["id", "match", "name", "source"]) == [])
        #expect(saved.id == "new")
        #expect(saved.match == .pattern("api.example.com/v2", stripPath: true))
        #expect(saved.name == nil)
        #expect(saved.source == .app)
    }

    @Test func theOriginalsPatternIsRefusedUnderThePatternField() {
        var form = RuleForm(duplicating: fullRule)
        guard case .failure(let errors) = RuleFormCheck.check(form, id: "new", source: .app, others: [fullRule]) else {
            Issue.record("saved a duplicate on the original's pattern")
            return
        }
        #expect(errors.of(.match) == [Copy.duplicateSamePattern])
        #expect(errors.of(.pattern) == [])
        #expect(errors.of(.general) == [])
        // Written another way that reads the same is the same pattern.
        form.pattern = "API.example.com/v1"
        if RuleBook.sameMatch(fullRule, Rule(id: "x", match: .pattern(form.pattern, stripPath: true), target: .local(port: 1))) {
            guard case .failure(let again) = RuleFormCheck.check(form, id: "new", source: .app, others: [fullRule]) else {
                Issue.record("saved a duplicate on the original's pattern written another way")
                return
            }
            #expect(again.of(.match) == [Copy.duplicateSamePattern])
        }
    }

    @Test func editingStillSavesTheRuleAsItWas() throws {
        let saved = try RuleFormCheck.check(RuleForm(rule: fullRule), id: fullRule.id, source: fullRule.source, others: []).get()
        #expect(saved == fullRule)
    }

    @Test func theAddScreenTakesTheEditScreensPlace() {
        var navigation = PanelNavigation()
        navigation.push(.log)
        navigation.push(.edit(ruleID: "full"))
        navigation.replaceTop(with: .add)
        #expect(navigation.stack == [.main, .log, .add])
        #expect(navigation.isForward)
        navigation.pop()
        #expect(navigation.screen == .log)
    }
}

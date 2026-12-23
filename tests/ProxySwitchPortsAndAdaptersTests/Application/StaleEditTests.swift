import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchApplication

private extension Rule {
    func inGroup(_ name: String) -> Rule {
        var rule = self
        rule.group = name
        return rule
    }
}

/// An edit screen saves over a rule that changed since it was opened: the
/// change is told before the screen's rule goes over it. The whole way from
/// the form is in ProxySwitchUITests (`StaleSaveTests`).
@Suite struct StaleEditTests {
    /// Every value an edit screen shows or writes back, away from what `localRule` has.
    let full = Rule(id: "r", note: "n", match: .pattern("app.example.com/b", stripPath: true), target: .local(port: 1), keepHost: true, rewriteOrigin: true,
                    headers: [HeaderSetting(name: "A", value: "1")], cors: true, cacheOff: true, responseHeaders: [ResponseHeader(name: "B", value: "1")],
                    keepResponseAddresses: true, delayMilliseconds: 1, forcedStatus: 200, forcedBody: "f", methods: [.GET], graphQLOperations: ["Q"], dropHeaders: ["C"],
                    dropResponseHeaders: ["D"], cookies: [CookieSetting(name: "E", value: "1")], dropCookies: ["F"], responseCookies: ["G=1"],
                    dropResponseCookies: ["H"], replaceRequestBody: RequestBodySetting(text: "q"), replaceResponseBody: "s")
        .inGroup("g")

    /// A setting added to `Rule` is compared as it is; this fails until it also has a name to be told by.
    @Test func everyValueOfARuleHasAName() {
        let undecided: Set = ["id", "name", "enabled", "source"]
        let stored = Set(Mirror(reflecting: full).children.compactMap(\.label))
        // The names are the stored keys, which one property spells otherwise.
        let keys = Set(stored.subtracting(undecided).map { $0 == "graphQLOperations" ? "graphqlOperations" : $0 })
        #expect(keys == Set(RuleValue.allCases.map(\.rawValue)))
        #expect(StaleEdit(opened: localRule("r", "app.example.com/a"), now: full).values == RuleValue.allCases)
    }

    /// A list that leaves a change out would say the rest is the same.
    @Test func aChangeWithoutANameLeavesNoList() {
        var other = localRule("other", "app.example.com/a")
        other.note = "n"
        #expect(other.values(changedFrom: localRule("r", "app.example.com/a")).isEmpty)
    }

    /// The same syllable in other bytes is another note.
    @Test func aChangeOfBytesAloneIsAChange() async throws {
        var opened = localRule("r", "app.example.com")
        opened.note = "\u{AC00}"
        let rig = Rig(rules: [opened])
        _ = await rig.controller.start()
        var there = opened
        there.note = "\u{1100}\u{1161}"
        _ = try await rig.controller.replace(id: "r", with: there).get()
        var edited = opened
        edited.cors = true
        guard case .failure(let error) = await rig.controller.replace(id: "r", with: edited, opened: opened) else {
            Issue.record("saved")
            return
        }
        #expect(error.staleEdit?.values == [.note])
    }

    /// Not on the wire: what a socket client is sent stays as it was.
    @Test func whatChangedStaysInTheProcess() throws {
        let error = ControlError(.ruleConflict, "changed", staleEdit: StaleEdit(opened: localRule("r", "app.example.com"), now: full))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(try encoder.encode(error) == encoder.encode(ControlError(.ruleConflict, "changed")))
    }
}

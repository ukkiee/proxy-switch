import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication
@testable import ProxySwitchCLI

extension CLIRunTests {
    /// The panel's duplicate passed the form's judgment against the list it
    /// saw; a rule on the same pattern and method saved before it reaches the
    /// Controller makes it a clash there: 43, the list as it was. A plain add
    /// is not judged, as `pxs` does not judge one.
    @Test func aDuplicateIsJudgedAgainstTheRulesAtItsSave() async throws {
        var original = localRule("r", "app.example.com/api")
        original.methods = [.GET]
        let rig = Rig(rules: [original])
        _ = await rig.controller.start()
        var duplicate = original
        duplicate.id = "c"
        duplicate.methods = [.POST]
        // What the form judged: no clash with the list it had.
        #expect(RuleEdits.clash(duplicate, in: [original, duplicate]) == nil)
        #expect(await PXSCLI.run(["rules", "copy", "r", "app.example.com/api", "--method", "POST"], environment: environment(rig, output: Output())) == 0)
        let before = try storedRules(rig)
        #expect(before.count == 2)

        let result = await rig.controller.add(duplicate, duplicate: true)
        guard case .failure(let error) = result else {
            Issue.record("the duplicate was saved")
            return
        }
        #expect(error.kind == .ruleConflict)
        guard case .sameGroup(let holder)? = error.matchClash else {
            Issue.record("no match clash: \(String(describing: error.matchClash))")
            return
        }
        #expect(holder.methods == [.POST])
        #expect(try storedRules(rig).map(\.id) == before.map(\.id))

        var plain = duplicate
        plain.id = "p"
        if case .failure(let error) = await rig.controller.add(plain) { Issue.record("a plain add was refused: \(error)") }
        #expect(try storedRules(rig).map(\.id) == before.map(\.id) + ["p"])
    }

    /// The match judgment's type stays in the process: the socket carries
    /// kind, message and detail, as before.
    @Test func theMatchClashIsNotOnTheWire() throws {
        let error = ControlError(.ruleConflict, "x", detail: .string("d"), matchClash: .otherGroups([]))
        let data = try JSONEncoder().encode(error)
        let object = try JSONDecoder().decode(JSONValue.self, from: data)
        #expect(object["matchClash"] == nil)
        let back = try JSONDecoder().decode(ControlError.self, from: data)
        #expect(back.kind == .ruleConflict && back.message == "x" && back.detail == .string("d") && back.matchClash == nil)
    }
}

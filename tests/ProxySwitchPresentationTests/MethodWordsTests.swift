import ProxySwitchCore
import ProxySwitchPresentation
import Testing

/// How the panel shows a rule limited to some methods: set with pxs, shown only.
@Suite struct MethodWordsTests {
    func limited(_ id: String, _ methods: Set<RuleMethod>?) -> Rule {
        Rule(id: id, match: .pattern("app.example.com/api", stripPath: false), target: .local(port: 3000), methods: methods)
    }

    @Test func twoRulesOnOnePatternReadApartInTheRowAndItsNames() {
        let rows = RuleRows.rows([limited("w", [.PUT, .POST]), limited("r", nil)], answers: [:])
        #expect(rows[0].methods == "POST, PUT")
        #expect(rows[1].methods == nil)
        #expect(rows[0].targetLine == "localhost:3000")
        #expect(Language.$bound.withValue(.korean) { Copy.ruleEditLabel(rows[0].spokenPattern, note: nil) } == "POST, PUT app.example.com/api 규칙 편집")
        #expect(Language.$bound.withValue(.english) { Copy.ruleSwitchLabel(rows[1].spokenPattern, note: nil) }
            == Language.$bound.withValue(.english) { Copy.ruleSwitchLabel("app.example.com/api", note: nil) })
    }

    @Test func theFormSaysTheMethodsAreSetWithPxs() {
        let form = RuleForm(rule: limited("w", [.POST]))
        #expect(Language.$bound.withValue(.korean) { form.setWithPxsNote } == "POST 요청에만 적용해요 (pxs 로 설정)")
        #expect(Language.$bound.withValue(.english) { form.setWithPxsNote } == "Only for POST requests (set with pxs)")
        var delayed = limited("d", [.GET])
        delayed.delayMilliseconds = 2000
        #expect(Language.$bound.withValue(.english) { RuleForm(rule: delayed).setWithPxsNote } == "Set with pxs: GET only, 2s delay")
        #expect(RuleForm(rule: limited("a", nil)).setWithPxsNote == nil)
    }

    /// A duplicate made in the panel copies the body: the list can go over
    /// the total, and the form says so before the save.
    @Test func aDuplicateTakingTheBodiesOverTheTotalIsRefusedInTheForm() {
        var bodied = Rule(id: "b0", match: .pattern("b0.example.com", stripPath: false), target: .local(port: 3000), forcedStatus: 503,
                          forcedBody: String(repeating: "x", count: RuleBook.forcedBodyLimit))
        let others = (0..<(RuleBook.forcedBodyTotalLimit / RuleBook.forcedBodyLimit)).map { index -> Rule in
            bodied.id = "b\(index)"
            bodied.match = .pattern("b\(index).example.com", stripPath: false)
            return bodied
        }
        var form = RuleForm(duplicating: others[0])
        form.pattern = "copy.example.com"
        guard case .failure(let errors) = RuleFormCheck.check(form, id: "new", source: .app, others: others) else {
            Issue.record("saved a duplicate over the total")
            return
        }
        #expect(errors.of(.general) == [Copy.ruleProblem(.forcedBodiesTooLarge)])
    }
}

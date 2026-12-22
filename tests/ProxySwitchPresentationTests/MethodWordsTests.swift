import ProxySwitchCore
import ProxySwitchPresentation
import Testing

/// How the panel shows and edits a rule limited to some methods.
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

    /// The menu's choices reach the saved rule, QUERY included; taking the
    /// last one out means every method, never the empty list Core refuses.
    @Test func theMethodsChosenInTheFormAreSaved() throws {
        var form = RuleForm(rule: limited("w", nil))
        form.toggle(.POST)
        form.toggle(.QUERY)
        #expect(try RuleFormCheck.check(form, id: "w", source: .app, others: []).get().methods == [.POST, .QUERY])
        form.toggle(.POST)
        form.toggle(.QUERY)
        #expect(form.methods == nil)
        #expect(try RuleFormCheck.check(form, id: "w", source: .app, others: []).get().methods == nil)
        // The field shows them; the pxs line no longer does.
        #expect(RuleForm(rule: limited("w", [.POST])).setWithPxsNote == nil)
        var delayed = limited("d", [.GET])
        delayed.delayMilliseconds = 2000
        #expect(Language.$bound.withValue(.english) { RuleForm(rule: delayed).setWithPxsNote } == "Waits 2s before asking the target (set with pxs)")
    }

    /// Core judges the methods with the rest of the rule: a kept request body
    /// that no chosen method sends is refused under the form.
    @Test func methodsThatSendNoBodyAreRefusedForAReplacedRequestBody() {
        var rule = limited("b", [.POST])
        rule.replaceRequestBody = RequestBodySetting(text: "{}")
        var form = RuleForm(rule: rule)
        form.toggle(.POST)
        form.toggle(.GET)
        guard case .failure(let errors) = RuleFormCheck.check(form, id: "b", source: .app, others: []) else {
            Issue.record("saved a request body no method sends")
            return
        }
        #expect(errors.of(.general) == [Copy.ruleProblem(.requestBody(.noMethodSendsBody))])
    }

    /// A duplicate may keep its original's pattern once the methods no longer
    /// overlap: the same judgment as `pxs rules copy --method`.
    @Test func aDuplicateOnTheSamePatternIsSavedForOtherMethods() {
        let original = limited("w", [.POST])
        var copy = RuleForm(duplicating: original)
        guard case .failure(let errors) = RuleFormCheck.check(copy, id: "c", source: .app, others: [original]) else {
            Issue.record("saved a duplicate on the same pattern and methods")
            return
        }
        #expect(errors.of(.match) == [Copy.duplicateSamePattern])
        copy.toggle(.POST)
        copy.toggle(.GET)
        #expect((try? RuleFormCheck.check(copy, id: "c", source: .app, others: [original]).get())?.methods == [.GET])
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

    /// A method missing from the menus could be set only with pxs; one listed twice would show twice.
    @Test func theMenusOfferEveryMethodOnce() {
        #expect(Copy.methodMenuGroups.flatMap { $0 }.sorted() == RuleMethod.allCases)
    }
}

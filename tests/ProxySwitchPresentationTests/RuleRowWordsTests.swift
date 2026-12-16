import ProxySwitchCore
import ProxySwitchPresentation
import Testing

/// The names VoiceOver reads for a rule row's edit button.
@Suite struct RuleRowWordsTests {
    private func row(_ rule: Rule) -> RuleRow {
        RuleRows.rows([rule], answers: [:])[0]
    }

    @Test func editLabelNamesThePattern() {
        #expect(Language.$bound.withValue(.korean) { Copy.ruleEditLabel("app.example.com", note: nil) } == "app.example.com 규칙 편집")
        #expect(Language.$bound.withValue(.english) { Copy.ruleEditLabel("app.example.com", note: nil) } == "Edit app.example.com")
    }

    @Test func editLabelPutsTheNoteBeforeThePattern() {
        #expect(Language.$bound.withValue(.korean) { Copy.ruleEditLabel("api.example.com", note: "결제 확인") }
            == "결제 확인, api.example.com 규칙 편집")
        #expect(Language.$bound.withValue(.english) { Copy.ruleEditLabel("api.example.com", note: "Payments") }
            == "Edit Payments, api.example.com")
    }

    @Test func detailsReadTheTargetAlone() {
        let plain = row(Rule(id: "r-1", match: .pattern("app.example.com", stripPath: false), target: .local(port: 3000)))
        #expect(Language.$bound.withValue(.english) { Copy.ruleRowDetails(plain) } == "localhost:3000")
        // The row names a passthrough target in the language it is made in.
        let passthrough = Rule(id: "r-2", match: .pattern("cdn.example.com", stripPath: false), target: .passthrough)
        #expect(Language.$bound.withValue(.english) { Copy.ruleRowDetails(row(passthrough)) } == "Original server")
    }

    /// The badges have no words of their own on screen, only tooltips, so
    /// the value carries what they mean.
    @Test func detailsReadTheAnswerGroupAndSource() {
        let rule = Rule(id: "r-3", source: .cli, match: .pattern("auth.acme.test", stripPath: false), target: .local(port: 3000),
                        forcedStatus: 401, group: "local")
        #expect(Language.$bound.withValue(.english) { Copy.ruleRowDetails(row(rule)) }
            == "localhost:3000 · forced 401, Group: local, Added from the CLI")
        #expect(Language.$bound.withValue(.korean) { Copy.ruleRowDetails(row(rule)) }
            == "localhost:3000 · 401 응답 강제, 묶음: local, CLI로 추가됨")
    }
}

import Testing
@testable import ProxySwitchCore

@Suite struct RuleCheckTests {
    let fine = patternRule("a", "a.test", .local(port: 3000))

    func with(_ change: (inout Rule) -> Void) -> Rule {
        var rule = fine
        change(&rule)
        return rule
    }

    @Test func idsAndNamesAreUnique() {
        let problems = RuleBook.problems(in: ConfigFile(rules: [
            patternRule("a", "a.test", .local(port: 3000), name: "web"),
            patternRule("a", "b.test", .local(port: 3001), name: "web"),
        ]))
        #expect(problems == [
            RuleProblem(index: 1, id: "a", reason: .idDuplicate),
            RuleProblem(index: 1, id: "a", reason: .nameDuplicate),
        ])
        #expect(reasons([with { $0.id = "" }]) == [.idEmpty])
    }

    @Test func namesAreShortPrintableText() {
        #expect(reasons([with { $0.name = "" }]) == [.nameInvalid])
        #expect(reasons([with { $0.name = "   " }]) == [.nameInvalid])
        #expect(reasons([with { $0.name = "a\tb" }]) == [.nameInvalid])
        #expect(reasons([with { $0.name = String(repeating: "가", count: 81) }]) == [.nameInvalid])
        #expect(reasons([with { $0.name = String(repeating: "가", count: 80) }]) == [])
    }

    @Test func notesAreOneLineOfBoundedTextAndMayRepeat() {
        #expect(reasons([with { $0.note = String(repeating: "가", count: RuleBook.noteLimit) }]) == [])
        #expect(reasons([with { $0.note = String(repeating: "가", count: RuleBook.noteLimit + 1) }]) == [.noteInvalid])
        #expect(reasons([with { $0.note = "a\nb" }]) == [.noteInvalid])
        #expect(reasons([with { $0.note = "a\u{2028}b" }]) == [.noteInvalid])
        #expect(reasons([with { $0.note = "" }]) == [.noteInvalid])
        #expect(RuleBook.problems(in: ConfigFile(rules: [
            patternRule("a", "a.test", .local(port: 3000)), patternRule("b", "b.test", .local(port: 3001)),
        ].map { var rule = $0; rule.note = "same"; return rule })) == [])
        #expect(RuleBook.normalizedNote("  front end \n") == "front end")
        #expect(RuleBook.normalizedNote(" \t ") == nil)
        #expect(RuleBook.normalizedNote(nil) == nil)
    }

    @Test func targetsAreChecked() {
        #expect(reasons([with { $0.target = .local(port: 0) }]) == [.localPortOutOfRange])
        #expect(reasons([with { $0.target = .local(port: 65536) }]) == [.localPortOutOfRange])
        #expect(reasons([with { $0.target = .local(port: 65535) }]) == [])
        for bad in ["https://staging.test/path", "ftp://staging.test", "https://user@staging.test", "staging.test", "https://staging.test?x=1", "https://staging.test:0"] {
            #expect(reasons([with { $0.target = .remote(bad) }]) == [.remoteURLInvalid], "\(bad)")
        }
        #expect(reasons([with { $0.target = .remote("https://staging.test/") }]) == [])
    }

    @Test func stripPathNeedsAPathToStrip() {
        #expect(reasons([patternRule("a", "a.test", .local(port: 3000), stripPath: true)]) == [.stripPathWithoutPath])
    }

    @Test func aBadPatternIsAProblemNotACrash() {
        #expect(reasons([patternRule("a", "ftp://a.test", .local(port: 3000))]) == [.pattern(.unsupportedScheme("ftp"))])
        #expect(throws: RuleProblems.self) { try book([patternRule("a", "", .local(port: 3000))]) }
    }

    @Test func disabledRulesAreCheckedToo() {
        #expect(reasons([patternRule("a", "*.*.x", .local(port: 3000), enabled: false)]) == [.pattern(.hostInvalid("*.*.x"))])
    }
}

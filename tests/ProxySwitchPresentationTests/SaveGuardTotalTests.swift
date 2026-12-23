import Foundation
@testable import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

extension PanelGuardTests {
    func carrying(_ id: String, _ host: String, bytes: Int) -> Rule {
        var rule = Rule(id: id, match: .pattern(host, stripPath: false), target: .local(port: 3000))
        rule.replaceResponseBody = String(repeating: "x", count: bytes)
        return rule
    }

    /// The saved rules' bodies: four full ones, the last a few bytes short, so
    /// a form rule of `room` bytes meets the total.
    func savedBodies(room: Int) -> [Rule] {
        let count = RuleBook.forcedBodyTotalLimit / RuleBook.forcedBodyLimit
        return (0..<count).map { index in
            carrying("s\(index)", "s\(index).example.com", bytes: RuleBook.forcedBodyLimit - (index == count - 1 ? room : 0))
        }
    }

    /// The saved list alone: at the total the form saves, one byte over it
    /// says the total under the form.
    @Test func theSavedRulesAloneAreHeldToTheTotal() throws {
        let others = savedBodies(room: 2)
        #expect(refused(RuleForm(rule: carrying("f", "f.example.com", bytes: 2)), id: "f", others: others) == nil)
        let over = try #require(refused(RuleForm(rule: carrying("f", "f.example.com", bytes: 3)), id: "f", others: others))
        #expect(over.of(.general).count == 1)
    }

    /// With project rules in force, their bodies count too, as the
    /// Controller's save counts them: under the saved total alone, over it
    /// with the project, the form says so under the form.
    @Test func theProjectRulesInForceCountTowardTheTotal() throws {
        let others = savedBodies(room: 4)
        let project = [carrying("p", "p.example.com", bytes: 2)]
        func check(_ bytes: Int) -> FormErrors? {
            let form = RuleForm(rule: carrying("f", "f.example.com", bytes: bytes))
            guard case .failure(let errors) = RuleFormCheck.check(form, id: "f", source: .app, others: others, project: project) else { return nil }
            return errors
        }
        #expect(check(2) == nil)
        // The words are picked when the check runs, so each language runs its own.
        for (language, project) in [(Language.korean, "프로젝트"), (.english, "project")] {
            let over = try #require(Language.$bound.withValue(language) { check(3) })
            #expect(over.of(.general).count == 1)
            #expect(over.of(.match).isEmpty)
            let words = over.of(.general).first ?? ""
            #expect(words.contains(project) && words.contains("256"), "\(language)")
        }
        #expect(refused(RuleForm(rule: carrying("f", "f.example.com", bytes: 3)), id: "f", others: others) == nil)
    }

    /// A project rule is in the total, not in the match judgment: a duplicate
    /// on a project rule's pattern and method is the Controller's own check
    /// against the saved list, which it does not take part in.
    @Test func aProjectRuleIsNotInTheMatchJudgment() {
        let original = onAPI("r", [.GET])
        var copy = RuleForm(duplicating: original)
        copy.methods = [.POST]
        guard case .success = RuleFormCheck.check(copy, id: "c", source: .app, others: [original], project: [onAPI("p", [.POST])]) else {
            Issue.record("refused for a project rule")
            return
        }
    }

    /// A save the form passed and the Controller refused for the total says
    /// the limit, and whose bodies are over it, wherever the panel says it.
    @Test func theControllersTotalRefusalSaysTheLimit() throws {
        let over = savedBodies(room: 0) + [carrying("n", "n.example.com", bytes: 1)]
        let saved = try #require(Controller.totalError(over, withProject: false))
        let project = try #require(Controller.totalError(over, withProject: true))
        for (language, bodies, projectWord) in [(Language.korean, ["규칙 응답", "요청 본문", "응답 본문", "256"], "프로젝트"),
                                                (.english, ["ule response", "request", "response", "256"], "project")] {
            Language.$bound.withValue(language) {
                for words in [Copy.failure(saved), Copy.failure(project), Copy.groupFailure(saved, rules: over)] {
                    #expect(bodies.allSatisfy { words.contains($0) }, "\(words)")
                }
                #expect(!Copy.failure(saved).contains(projectWord))
                #expect(Copy.failure(project).contains(projectWord))
                // Any other refused rule keeps the general words.
                #expect(!Copy.failure(ControlError(.invalidRule, "x")).contains("256"))
            }
        }
    }

    /// 43 names the methods only when the Controller says it is the match
    /// judgment; an id, a name or a project clash is not about methods.
    @Test func theConflictWordsNameMethodsOnlyForAMatchClash() {
        for language in [Language.english, .korean] {
            let general = Language.$bound.withValue(language) { Copy.failure(ControlError(.ruleConflict, "another rule has this name")) }
            let clash = Language.$bound.withValue(language) {
                Copy.failure(ControlError(.ruleConflict, "x", matchClash: .sameGroup(onAPI("w", [.POST]))))
            }
            let other = Language.$bound.withValue(language) { Copy.failure(ControlError(.ruleConflict, "x", matchClash: .otherGroups([]))) }
            let method = language == .english ? "method" : "메서드"
            #expect(!general.contains(method))
            #expect(clash.contains(method))
            #expect(other.contains(method))
            #expect(clash != other)
        }
    }
}

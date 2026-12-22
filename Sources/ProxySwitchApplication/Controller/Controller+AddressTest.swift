import Foundation
import ProxySwitchCore

/// An address test over the rules the engine runs while on, or would run on
/// turning on, with the list and position of each rule it names.
public struct AddressTestReport: Equatable, Sendable {
    public let test: AddressTest
    /// The rules judged, as `ProjectRules.effective` lists them.
    public let rules: [Rule]
    /// How many of `rules` are saved ones; the rest come from `projectPath`.
    public let savedCount: Int
    public let projectPath: String?

    public enum List: String, Equatable, Sendable {
        case saved, project
    }

    public struct Place: Equatable, Sendable {
        public let list: List
        /// From 1, within its own list: `pxs rules list` numbers the saved rules so.
        public let position: Int
        public let rule: Rule
    }

    public func place(_ ref: RuleRef) -> Place {
        ref.index < savedCount
            ? Place(list: .saved, position: ref.index + 1, rule: rules[ref.index])
            : Place(list: .project, position: ref.index - savedCount + 1, rule: rules[ref.index])
    }

    /// The test over `status`'s saved rules and `project`, or the project
    /// rules in force when none is given. Fails only when the two lists
    /// together do not pass the checks, as turning on with them would.
    public static func make(_ url: RequestURL, method: RuleMethod, preflight: Bool, graphQL: String? = nil, status: ControllerStatus,
                            project given: ProjectRules? = nil) -> Result<AddressTestReport, ControlError> {
        let project = given ?? status.projectRules
        let effective = ProjectRules.effective(ConfigFile(rules: status.rules, language: status.language), project)
        let book: RuleBook
        do { book = try RuleBook(effective) } catch {
            return .failure(ControlError(.ruleConflict, project == nil ? "the saved rules do not pass the checks" : "the project rules clash with the saved rules",
                                         detail: .array(error.problems.map { .string("\($0.id): \($0.reason)") })))
        }
        return .success(AddressTestReport(test: book.test(url, method: method, preflight: preflight, graphQL: graphQL), rules: effective.rules,
                                          savedCount: status.rules.count, projectPath: project?.path))
    }
}

extension Controller {
    /// Changes nothing and starts nothing, so it answers with routing off as
    /// well; like `currentStatus()` it does not wait for a change in progress.
    public func testAddress(_ url: RequestURL, method: RuleMethod, preflight: Bool, graphQL: String? = nil,
                            project: ProjectRules? = nil) async -> Result<AddressTestReport, ControlError> {
        AddressTestReport.make(url, method: method, preflight: preflight, graphQL: graphQL, status: await currentStatus(), project: project)
    }
}

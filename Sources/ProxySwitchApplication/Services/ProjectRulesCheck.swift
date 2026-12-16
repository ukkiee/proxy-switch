import Foundation
import ProxySwitchCore

extension ProjectRules {
    /// A rules file from a repository can send this Mac's requests, cookies
    /// included, to another server, add headers to them or to the answers,
    /// or answer on a real site's origin with a body the file wrote. Each
    /// needs its own allowance: a body served as HTML on that origin runs
    /// its script there, with the site's cookies, and no server the person
    /// runs had a say in it. Rules for local targets and the real server
    /// need none, nor do CORS and cache off, which open only to the rule
    /// hosts and loopback, nor the address fixes, which only narrow toward
    /// the request's own host, nor a delay or a bodiless forced status, which
    /// send nothing anywhere and answer no more than a local target could,
    /// nor a method list, which only leaves requests to the rules below.
    package static func checkConsent(_ project: ProjectRules, allowRemote: Bool, allowHeaders: Bool, allowBody: Bool = false) throws(ControlError) {
        let scopes = project.rules.map(RuleScope.init)
        let remote = allowRemote ? [] : scopes.filter(\.sendsToOtherRemote)
        let headed = allowHeaders ? [] : scopes.filter { !$0.headerNames.isEmpty || !$0.responseHeaderNames.isEmpty }
        let bodied = allowBody ? [] : scopes.filter { $0.forcedBodyBytes != nil }
        guard remote.isEmpty, headed.isEmpty, bodied.isEmpty else {
            var flags: [String] = []
            if !remote.isEmpty { flags.append("--allow-remote") }
            if !headed.isEmpty { flags.append("--allow-headers") }
            if !bodied.isEmpty { flags.append("--allow-body") }
            throw ControlError(.projectNeedsApproval, "the project rules need " + flags.joined(separator: " and "), detail: .object([
                "otherRemote": .array(remote.map(RuleScopeText.json)),
                "headers": .array(headed.map(RuleScopeText.json)),
                "body": .array(bodied.map(RuleScopeText.json)),
            ]))
        }
    }

    /// A project rules file: the settings format, read and checked, never written.
    package static func projectRules(path: String, contents: String) throws(ControlError) -> ProjectRules {
        do throws(ConfigFileError) {
            let file = try ConfigFile.parse(Data(contents.utf8))
            let problems = RuleBook.problems(in: file)
            guard problems.isEmpty else { throw ConfigFileError.invalidRules(problems) }
            return ProjectRules(path: path, rules: file.rules)
        } catch {
            throw ControlError(.invalidRule, "the project rules file does not read or pass the checks", detail: .string("\(error)"))
        }
    }
}

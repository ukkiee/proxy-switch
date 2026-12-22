import Foundation
import ProxySwitchCore

/// One allowance `pxs on --config` gives a project rules file. Each is its
/// own flag rather than a widening of another: a command that already passes
/// one flag must not take a new kind of rule without knowing it. The flag,
/// the socket argument, the key in the refusal's detail and the words that
/// list a refused rule all come from here.
public enum ProjectConsent: String, CaseIterable, Sendable {
    /// Requests, cookies included, go to a server that is neither this Mac nor the real one.
    case remote
    /// Request or response headers set or taken out, request cookies set or
    /// taken out, Set-Cookie lines taken out.
    case headers
    /// A body the file wrote answers on the site's origin: a forced body or a
    /// replaced response body. Served as HTML it runs there with the site's cookies.
    case body
    /// A body the file wrote goes to a server as the signed-in person.
    case requestBody
    /// Set-Cookie lines the file wrote: they stay on the site after the rule
    /// is off and can overwrite a production cookie of the same name.
    case responseCookies

    public var flag: String {
        switch self {
        case .remote: "--allow-remote"
        case .headers: "--allow-headers"
        case .body: "--allow-body"
        case .requestBody: "--allow-request-body"
        case .responseCookies: "--allow-response-cookies"
        }
    }

    /// The `on` command's socket argument.
    public var argument: String {
        switch self {
        case .remote: "allowRemote"
        case .headers: "allowHeaders"
        case .body: "allowBody"
        case .requestBody: "allowRequestBody"
        case .responseCookies: "allowResponseCookies"
        }
    }

    /// The key of `ControlError.detail` listing the rules that need this.
    public var detailKey: String {
        switch self {
        case .remote: "otherRemote"
        case .headers: "headers"
        case .body: "body"
        case .requestBody: "requestBody"
        case .responseCookies: "responseCookies"
        }
    }

    /// What a refused rule does, in `pxs` output.
    public var label: String {
        switch self {
        case .remote: "sends to another server"
        case .headers: "changes headers or cookies"
        case .body: "answers with a set body"
        case .requestBody: "sends a set request body"
        case .responseCookies: "sets cookies that stay on the site"
        }
    }

    public func isNeeded(by scope: RuleScope) -> Bool {
        switch self {
        case .remote:
            scope.sendsToOtherRemote
        case .headers:
            !scope.headerNames.isEmpty || !scope.responseHeaderNames.isEmpty || !scope.dropHeaderNames.isEmpty
                || !scope.dropResponseHeaderNames.isEmpty || !scope.cookieNames.isEmpty || !scope.dropCookieNames.isEmpty
                || !scope.dropResponseCookieNames.isEmpty
        case .body:
            scope.forcedBodyBytes != nil || scope.responseBodyBytes != nil
        case .requestBody:
            scope.requestBody != nil
        case .responseCookies:
            !scope.responseCookieNames.isEmpty
        }
    }
}

extension ProjectRules {
    /// A rules file from a repository can send this Mac's requests, cookies
    /// included, to another server, change their headers, cookies and bodies
    /// or the answers', or answer on a real site's origin with a body the file
    /// wrote. Each needs its own allowance (`ProjectConsent`). Rules for local
    /// targets and the real server need none for that alone, nor do CORS and
    /// cache off, which open only to the rule hosts and loopback, nor the
    /// address fixes, which only narrow toward the request's own host, nor a
    /// delay or a bodiless forced status, which send nothing anywhere and
    /// answer no more than a local target could, nor a method list, which
    /// only leaves requests to the rules below.
    package static func checkConsent(_ project: ProjectRules, allowed: Set<ProjectConsent>) throws(ControlError) {
        let scopes = project.rules.map(RuleScope.init)
        let missing = ProjectConsent.allCases.map { consent in
            (consent, allowed.contains(consent) ? [] : scopes.filter(consent.isNeeded))
        }
        let needed = missing.filter { !$0.1.isEmpty }.map(\.0)
        guard needed.isEmpty else {
            throw ControlError(.projectNeedsApproval, "the project rules need " + needed.map(\.flag).joined(separator: " and "),
                               detail: .object(Dictionary(uniqueKeysWithValues: missing.map { ($0.0.detailKey, .array($0.1.map(RuleScopeText.json))) })))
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

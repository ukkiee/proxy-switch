import Foundation
import ProxySwitchControl
import ProxySwitchCore

public struct HeaderField: Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var value: String

    public init(id: UUID = UUID(), name: String = "", value: String = "") {
        self.id = id
        self.name = name
        self.value = value
    }
}

/// The add and edit screens' fields as typed. Nothing is checked here; `check` does.
public struct RuleForm: Equatable, Sendable {
    /// The pattern, or the regex source when `useRegex` is on.
    public var pattern = ""
    public var target = ""
    public var showsAdvanced = false
    public var useRegex = false
    public var regexHosts = ""
    public var strip = false
    public var stripPrefix = ""
    public var keepHost = false
    public var rewriteOrigin = false
    public var headers: [HeaderField] = []
    /// Kept from the rule being edited; the panel has no name field.
    public var name: String?
    public var enabled = true

    public init() {}

    public init(rule: Rule) {
        switch rule.match {
        case .pattern(let text, let stripPath):
            pattern = text
            strip = stripPath
        case .regex(let source, let hosts, let prefix):
            pattern = source
            useRegex = true
            regexHosts = hosts.joined(separator: ", ")
            stripPrefix = prefix ?? ""
        }
        target = switch rule.target {
        case .local(let port): "localhost:\(port)"
        case .remote(let origin): origin
        case .passthrough: "passthrough"
        }
        keepHost = rule.keepHost
        rewriteOrigin = rule.rewriteOrigin
        headers = rule.headers.map { HeaderField(name: $0.name, value: $0.value ?? "") }
        name = rule.name
        enabled = rule.enabled
        showsAdvanced = useRegex || strip || keepHost || rewriteOrigin || !headers.isEmpty
    }
}

public enum FormField: Hashable, Sendable {
    case pattern, target, regexHosts, stripPrefix, headers, general
}

public struct FormErrors: Error, Equatable, Sendable {
    public var messages: [FormField: [String]] = [:]

    public init() {}

    public mutating func add(_ field: FormField, _ message: String) {
        messages[field, default: []].append(message)
    }

    public var isEmpty: Bool { messages.isEmpty }
    public func of(_ field: FormField) -> [String] { messages[field] ?? [] }
}

public enum RuleFormCheck {
    /// The rule the form describes, checked by Core together with `others`
    /// (the rest of the list), so a duplicate name is caught too.
    public static func check(_ form: RuleForm, id: String, source: RuleSource, others: [Rule]) -> Result<Rule, FormErrors> {
        var errors = FormErrors()
        let target: RuleTarget?
        do throws(ControlError) {
            target = try RuleEdits.target(form.target.trimmingCharacters(in: .whitespaces))
        } catch {
            target = nil
            errors.add(.target, Copy.targetInvalid)
        }
        let match: RuleMatch
        if form.useRegex {
            let hosts = form.regexHosts.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
            let prefix = form.stripPrefix.trimmingCharacters(in: .whitespaces)
            match = .regex(form.pattern, hosts: hosts, stripPrefix: prefix.isEmpty ? nil : prefix)
        } else {
            match = .pattern(form.pattern, stripPath: form.strip)
        }
        let headers = form.headers
            .filter { !($0.name.isEmpty && $0.value.isEmpty) }
            .map { HeaderSetting(name: $0.name.trimmingCharacters(in: .whitespaces), value: $0.value) }
        // A placeholder target lets the other checks run while the target is wrong.
        let rule = Rule(id: id, name: form.name, enabled: form.enabled, source: source, match: match, target: target ?? .passthrough,
                        keepHost: form.keepHost, rewriteOrigin: form.rewriteOrigin, headers: headers)
        let candidate = others.count
        for problem in RuleBook.problems(in: ConfigFile(rules: others + [rule])) where problem.index == candidate {
            let (field, message) = describe(problem.reason)
            errors.add(field, message)
        }
        return errors.isEmpty ? .success(rule) : .failure(errors)
    }

    public static func describe(_ reason: RuleProblem.Reason) -> (FormField, String) {
        switch reason {
        case .idEmpty, .idDuplicate: (.general, Copy.idProblem)
        case .nameInvalid: (.general, Copy.nameInvalid)
        case .nameDuplicate: (.general, Copy.nameDuplicate)
        case .pattern(let error): (.pattern, Copy.patternError(error))
        case .regexDoesNotCompile: (.pattern, Copy.regexDoesNotCompile)
        case .regexHostsEmpty: (.regexHosts, Copy.regexHostsEmpty)
        case .regexHost(_, let error): (.regexHosts, Copy.patternError(error))
        case .stripPathWithoutPath: (.pattern, Copy.stripPathWithoutPath)
        case .stripPrefixInvalid: (.stripPrefix, Copy.stripPrefixInvalid)
        case .localPortOutOfRange: (.target, Copy.localPortOutOfRange)
        case .remoteURLInvalid: (.target, Copy.remoteURLInvalid)
        case .headerNameInvalid(let name): (.headers, Copy.headerNameInvalid(name))
        case .headerForbidden(let name): (.headers, Copy.headerForbidden(name))
        case .headerDuplicate(let name): (.headers, Copy.headerDuplicate(name))
        case .headerValueInvalid(let name): (.headers, Copy.headerValueInvalid(name))
        case .headerValueMissing(let name): (.headers, Copy.headerValueMissing(name))
        }
    }
}

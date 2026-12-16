import Foundation
import ProxySwitchCore

/// `RuleScope` on the wire and in `pxs` output.
public enum RuleScopeText {
    public static func json(_ scope: RuleScope) -> JSONValue {
        .object([
            "id": .string(scope.id),
            "name": scope.name.map(JSONValue.string) ?? .null,
            "hosts": .array(scope.hosts.map { .object(["host": .string($0.text), "wildcard": .bool($0.isWildcard)]) }),
            "match": .string(scope.match),
            "regex": .bool(scope.isRegex),
            "methods": scope.methods.map { .array($0.sorted().map { .string($0.rawValue) }) } ?? .null,
            "target": .string(RuleEdits.targetText(scope.target)),
            "otherRemote": .bool(scope.sendsToOtherRemote),
            "headerNames": .array(scope.headerNames.map(JSONValue.string)),
            "keepHost": .bool(scope.keepHost),
            "rewriteOrigin": .bool(scope.rewriteOrigin),
            "cors": .bool(scope.cors),
            "cacheOff": .bool(scope.cacheOff),
            "responseHeaderNames": .array(scope.responseHeaderNames.map(JSONValue.string)),
            "keepResponseAddresses": .bool(scope.keepResponseAddresses),
            "delayMilliseconds": scope.delayMilliseconds.map(JSONValue.int) ?? .null,
            "forcedStatus": scope.forcedStatus.map(JSONValue.int) ?? .null,
            "forcedBodyBytes": scope.forcedBodyBytes.map(JSONValue.int) ?? .null,
            "stripPath": scope.stripPath.map(JSONValue.string) ?? .null,
            "enabled": .bool(scope.enabled),
            "group": scope.group.map(JSONValue.string) ?? .null,
        ])
    }

    public static func json(_ rule: Rule) -> JSONValue { json(RuleScope(rule)) }

    /// One line from the JSON above: the hosts first, never shortened, then
    /// where they go and what else changes.
    public static func line(_ scope: JSONValue) -> String {
        let hosts = (scope["hosts"]?.array ?? []).map { host in
            (host["host"]?.string ?? "") + (host["wildcard"]?.bool == true ? " (wildcard)" : "")
        }
        var line = hosts.joined(separator: ", ") + " → " + (scope["target"]?.string ?? "")
        if scope["otherRemote"]?.bool == true { line += " (another server)" }
        var details: [String] = []
        details.append((scope["regex"]?.bool == true ? "regex " : "match ") + (scope["match"]?.string ?? ""))
        let methods = (scope["methods"]?.array ?? []).compactMap(\.string)
        if !methods.isEmpty { details.append("only " + methods.joined(separator: ", ")) }
        let headers = (scope["headerNames"]?.array ?? []).compactMap(\.string)
        if !headers.isEmpty { details.append("sets headers " + headers.joined(separator: ", ") + " (values hidden)") }
        if scope["keepHost"]?.bool == true { details.append("keeps Host") }
        if scope["rewriteOrigin"]?.bool == true { details.append("rewrites Origin") }
        let responseHeaders = (scope["responseHeaderNames"]?.array ?? []).compactMap(\.string)
        if !responseHeaders.isEmpty { details.append("sets response headers " + responseHeaders.joined(separator: ", ")) }
        if scope["cors"]?.bool == true { details.append("answers CORS for rule hosts and localhost") }
        if scope["cacheOff"]?.bool == true { details.append("cache off") }
        if scope["keepResponseAddresses"]?.bool == true { details.append("keeps response addresses") }
        if let delay = scope["delayMilliseconds"]?.int { details.append("waits \(delay)ms") }
        if let status = scope["forcedStatus"]?.int { details.append("answers \(status) without the target") }
        if let bytes = scope["forcedBodyBytes"]?.int { details.append("with a set body of \(bytes) bytes") }
        if let strip = scope["stripPath"]?.string { details.append("strips " + strip) }
        if let group = scope["group"]?.string { details.append("group " + group) }
        details.append(scope["enabled"]?.bool == true ? "on" : "off")
        return line + " · " + details.joined(separator: " · ")
    }
}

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
            "dropHeaderNames": .array(scope.dropHeaderNames.map(JSONValue.string)),
            "dropResponseHeaderNames": .array(scope.dropResponseHeaderNames.map(JSONValue.string)),
            "cookieNames": .array(scope.cookieNames.map(JSONValue.string)),
            "dropCookieNames": .array(scope.dropCookieNames.map(JSONValue.string)),
            "responseCookieNames": .array(scope.responseCookieNames.map(JSONValue.string)),
            "dropResponseCookieNames": .array(scope.dropResponseCookieNames.map(JSONValue.string)),
            "requestBody": requestBodyJSON(scope.requestBody),
            "responseBodyBytes": scope.responseBodyBytes.map(JSONValue.int) ?? .null,
            "stripPath": scope.stripPath.map(JSONValue.string) ?? .null,
            "enabled": .bool(scope.enabled),
            "group": scope.group.map(JSONValue.string) ?? .null,
        ])
    }

    public static func json(_ rule: Rule) -> JSONValue { json(RuleScope(rule)) }

    /// null without a replaced request body, `{"bytes": N}` with one, and
    /// `{"leftOut": true}` when an export left its text out.
    static func requestBodyJSON(_ body: RuleScope.RequestBody?) -> JSONValue {
        switch body {
        case nil: .null
        case .bytes(let count)?: .object(["bytes": .int(count)])
        case .leftOut?: .object(["leftOut": .bool(true)])
        }
    }

    /// The request and response rewrites of the JSON above, one phrase each.
    /// `pxs rules list` adds the same phrases to its rule line.
    public static func rewriteDetails(_ scope: JSONValue) -> [String] {
        let names = { (key: String) in (scope[key]?.array ?? []).compactMap(\.string) }
        var details: [String] = []
        if !names("dropHeaderNames").isEmpty { details.append("drops headers " + names("dropHeaderNames").joined(separator: ", ")) }
        if !names("cookieNames").isEmpty { details.append("sets cookies " + names("cookieNames").joined(separator: ", ") + " (values hidden)") }
        if !names("dropCookieNames").isEmpty { details.append("drops cookies " + names("dropCookieNames").joined(separator: ", ")) }
        if let body = scope["requestBody"], body != .null {
            if let bytes = body["bytes"]?.int {
                details.append("replaces the request body with \(bytes) bytes")
            } else {
                details.append("replaces the request body (text left out of the export)")
            }
        }
        if !names("dropResponseHeaderNames").isEmpty {
            details.append("drops response headers " + names("dropResponseHeaderNames").joined(separator: ", "))
        }
        if !names("responseCookieNames").isEmpty {
            details.append("sets response cookies " + names("responseCookieNames").joined(separator: ", ") + " (they stay after the rule is off)")
        }
        if !names("dropResponseCookieNames").isEmpty {
            details.append("drops response cookies " + names("dropResponseCookieNames").joined(separator: ", "))
        }
        if let bytes = scope["responseBodyBytes"]?.int { details.append("replaces the response body with \(bytes) bytes") }
        return details
    }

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
        details += rewriteDetails(scope)
        if let strip = scope["stripPath"]?.string { details.append("strips " + strip) }
        if let group = scope["group"]?.string { details.append("group " + group) }
        details.append(scope["enabled"]?.bool == true ? "on" : "off")
        return line + " · " + details.joined(separator: " · ")
    }
}

import Foundation

/// A value of a rule by the name the settings file has for it: what is said
/// to have changed when a rule was saved elsewhere under an edit screen. What
/// no edit screen decides (id, name, on or off, source) is not here.
public enum RuleValue: String, CaseIterable, Sendable {
    case match, target, methods, graphqlOperations, note, group
    case keepHost, rewriteOrigin, cors, cacheOff
    case headers, dropHeaders, cookies, dropCookies, replaceRequestBody
    case responseHeaders, dropResponseHeaders, responseCookies, dropResponseCookies, replaceResponseBody
    case keepResponseAddresses, delayMilliseconds, forcedStatus, forcedBody
}

extension Rule {
    /// The values the two would save differently, byte for byte. None when one
    /// that differs has no name here: a list with a gap would say the rest is the same.
    public func values(changedFrom other: Rule) -> [RuleValue] {
        let (mine, theirs) = (savedValues, other.savedValues)
        let changed = Set(mine.keys).union(theirs.keys).filter { mine[$0] != theirs[$0] }
        let named = changed.compactMap(RuleValue.init(rawValue:))
        return named.count == changed.count ? RuleValue.allCases.filter(named.contains) : []
    }

    private var savedValues: [String: Data] {
        // Strings, booleans and integers only: neither step can fail.
        let object = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as! [String: Any]
        return object.mapValues { try! JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys, .fragmentsAllowed]) }
    }
}

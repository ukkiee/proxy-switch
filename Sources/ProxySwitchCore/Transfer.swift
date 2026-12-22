import Foundation

/// Whether an export keeps the request values (`Rule.carriesRequestValues`):
/// request header and cookie values and request bodies, what goes to a
/// server as the person. Response values stay either way: they reach the
/// browser anyway.
public enum HeaderValues: Sendable {
    case include
    /// Names stay, values become null: the receiver fills them in.
    case omit
}

public enum RuleExport {
    /// Whether any rule carries a request value, the cue to warn before an
    /// export and offer `HeaderValues.omit`.
    public static func carriesHeaderValues(_ rules: [Rule]) -> Bool {
        rules.contains(where: \.carriesRequestValues)
    }

    /// The rules alone, in the settings file format, so import and `--config`
    /// read it with the same parser. Certificates and keys never live in this
    /// file, so nothing else has to be left out.
    public static func export(_ rules: [Rule], headerValues: HeaderValues) -> Data {
        ConfigFile(rules: headerValues == .omit ? rules.map { $0.withoutRequestValues() } : rules).encoded()
    }
}

public enum ImportMode: Sendable {
    /// Added after the current rules, or where `RuleBook.position` puts them;
    /// duplicates skipped, conflicts held back.
    case append
    /// `--replace`: the imported rules become the whole list, in the file's
    /// order: an export put back is the list it came from, moves by hand included.
    case replace
}

public struct ImportConflict: Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        /// Same pattern or regex and group, different target, options or headers.
        case sameMatchDifferentRule
        /// A different rule already uses this name.
        case nameTaken
    }

    public let incoming: Rule
    public let existing: Rule
    public let reason: Reason
}

/// The preview shown before an import, and the list it leads to.
public struct ImportPlan: Equatable, Sendable {
    public let mode: ImportMode
    /// As they will be added: a clashing id replaced, and switched off when an
    /// export left a request value out.
    public let additions: [Rule]
    /// Already there with the same match, group, target, options and headers.
    /// Name, note, id and on/off are not compared.
    public let duplicates: [Rule]
    /// Not added; the person decides.
    public let conflicts: [ImportConflict]
    /// Ids of additions switched off for want of request values (`Rule.lacksRequestValues`).
    public let needHeaderValues: [String]
    /// What `--replace` takes away: every current rule.
    public let removed: [Rule]
    public let result: [Rule]
    /// The rules of `result` that another one above keeps requests from.
    public var shadowed: [RuleBook.Shadowed] { RuleBook.shadowed(in: result) }

    /// Reads `data` with the settings file parser and the same rule checks,
    /// except that request values may be missing. `newID` names an addition
    /// whose id a current rule already has.
    public static func make(importing data: Data, into existing: [Rule], mode: ImportMode, newID: () -> String) throws(ConfigFileError) -> ImportPlan {
        let incoming = try ConfigFile.parse(data).rules
        let (compiledIncoming, problems) = RuleBook.compileAll(incoming, allowingMissingHeaderValues: true)
        guard problems.isEmpty else { throw .invalidRules(problems) }

        if mode == .replace {
            let additions = incoming.map(switchedOffWithoutValues)
            return ImportPlan(mode: mode, additions: additions, duplicates: [], conflicts: [],
                              needHeaderValues: additions.filter(\.lacksRequestValues).map(\.id), removed: existing, result: additions)
        }

        // The current list passed its checks when it was saved; a rule that does
        // not compile now cannot be compared and is left out of the comparison.
        var kept = RuleBook.compileAll(existing, allowingMissingHeaderValues: true).0
        var ids = Set(existing.map(\.id))
        var names = Set(existing.compactMap(\.name))
        var additions: [Rule] = []
        var duplicates: [Rule] = []
        var conflicts: [ImportConflict] = []
        for candidate in compiledIncoming {
            if kept.contains(where: { sameRule($0, candidate) }) {
                duplicates.append(candidate.rule)
                continue
            }
            // Rules in different groups may share a match: switching groups is
            // how one site is sent to one target or another.
            if let clash = kept.first(where: {
                $0.matchKey == candidate.matchKey && RuleBook.conditionsOverlap($0.rule, candidate.rule)
                    && $0.rule.group == candidate.rule.group
            }) {
                conflicts.append(ImportConflict(incoming: candidate.rule, existing: clash.rule, reason: .sameMatchDifferentRule))
                continue
            }
            if let name = candidate.rule.name, names.contains(name), let holder = kept.first(where: { $0.rule.name == name }) {
                conflicts.append(ImportConflict(incoming: candidate.rule, existing: holder.rule, reason: .nameTaken))
                continue
            }
            var rule = switchedOffWithoutValues(candidate.rule)
            while ids.contains(rule.id) { rule.id = newID() }
            ids.insert(rule.id)
            if let name = rule.name { names.insert(name) }
            additions.append(rule)
            // Compared from here on as it will be in the list: a later conflict
            // must name this id and on/off, not the file's.
            kept.append(CompiledRule(index: candidate.index, rule: rule, matcher: candidate.matcher, matchKey: candidate.matchKey,
                                     pacHosts: candidate.pacHosts, stripPrefix: candidate.stripPrefix, target: candidate.target,
                                     headers: candidate.headers))
        }
        return ImportPlan(mode: mode, additions: additions, duplicates: duplicates, conflicts: conflicts,
                          needHeaderValues: additions.filter(\.lacksRequestValues).map(\.id), removed: [], result: additions.reduce(existing) { RuleBook.adding($1, to: $0) })
    }
}

/// Names compare without case, as HTTP reads them; the checks allow no
/// name twice, so a set loses nothing.
private func responseHeaderSet(_ rule: Rule) -> Set<[[UInt8]]> {
    Set(rule.responseHeaders.map { [$0.name.lowercased().bytes, $0.value.bytes] })
}

extension String {
    /// What goes on the wire. `==` on strings takes texts of the same
    /// letters in different code points (U+AC00, U+1100 U+1161) as equal.
    var bytes: [UInt8] { Array(utf8) }
}

private func headerNameSet(_ names: [String]) -> Set<String> {
    Set(names.map { $0.lowercased() })
}

private func switchedOffWithoutValues(_ rule: Rule) -> Rule {
    var rule = rule
    if rule.lacksRequestValues { rule.enabled = false }
    return rule
}

/// Same match, methods, GraphQL names, group, target, path stripping, PAC hosts, Host and Origin
/// options, headers, CORS, cache off, response headers, kept response
/// addresses, delay, forced status, forced body, and every rewrite: headers
/// and cookies taken out, cookies set, Set-Cookie lines and replaced bodies.
/// A request value (header, cookie, body) the incoming rule has none for
/// matches any value; response values are always there. Values compare by
/// their bytes, which are what the rule sends.
private func sameRule(_ current: CompiledRule, _ incoming: CompiledRule) -> Bool {
    guard current.matchKey == incoming.matchKey,
          current.rule.methods == incoming.rule.methods,
          current.rule.graphQLOperations == incoming.rule.graphQLOperations,
          current.rule.group == incoming.rule.group,
          current.target == incoming.target,
          current.stripPrefix == incoming.stripPrefix,
          Set(current.pacHosts) == Set(incoming.pacHosts),
          current.rule.keepHost == incoming.rule.keepHost,
          current.rule.rewriteOrigin == incoming.rule.rewriteOrigin,
          current.rule.cors == incoming.rule.cors,
          current.rule.cacheOff == incoming.rule.cacheOff,
          current.rule.keepResponseAddresses == incoming.rule.keepResponseAddresses,
          current.rule.delayMilliseconds == incoming.rule.delayMilliseconds,
          current.rule.forcedStatus == incoming.rule.forcedStatus,
          current.rule.forcedBody?.bytes == incoming.rule.forcedBody?.bytes,
          responseHeaderSet(current.rule) == responseHeaderSet(incoming.rule),
          headerNameSet(current.rule.dropHeaders) == headerNameSet(incoming.rule.dropHeaders),
          headerNameSet(current.rule.dropResponseHeaders) == headerNameSet(incoming.rule.dropResponseHeaders),
          Set(current.rule.dropCookies) == Set(incoming.rule.dropCookies),
          Set(current.rule.responseCookies.map(\.bytes)) == Set(incoming.rule.responseCookies.map(\.bytes)),
          Set(current.rule.dropResponseCookies) == Set(incoming.rule.dropResponseCookies),
          current.rule.replaceResponseBody?.bytes == incoming.rule.replaceResponseBody?.bytes,
          sameRequestBody(current.rule.replaceRequestBody, incoming.rule.replaceRequestBody),
          current.rule.headers.count == incoming.rule.headers.count,
          current.rule.cookies.count == incoming.rule.cookies.count
    else { return false }
    let headers = incoming.rule.headers.allSatisfy { header in
        current.rule.headers.contains { other in
            other.name.lowercased() == header.name.lowercased() && (header.value == nil || header.value?.bytes == other.value?.bytes)
        }
    }
    let cookies = incoming.rule.cookies.allSatisfy { cookie in
        current.rule.cookies.contains { other in other.name == cookie.name && (cookie.value == nil || cookie.value?.bytes == other.value?.bytes) }
    }
    return headers && cookies
}

/// Both without a replaced body, or both with one whose text matches; text
/// an export left out matches any.
private func sameRequestBody(_ current: RequestBodySetting?, _ incoming: RequestBodySetting?) -> Bool {
    switch (current, incoming) {
    case (nil, nil): true
    case (let current?, let incoming?): incoming.text == nil || incoming.text?.bytes == current.text?.bytes
    default: false
    }
}

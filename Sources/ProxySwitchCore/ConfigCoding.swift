import Foundation

/// Why a settings or import file did not read. Each case says where, as a
/// path like "rules[2].target.kind", so a caller can point at the spot.
public enum ConfigFileError: Error, Equatable, Sendable {
    case notJSON
    case missingField(at: String)
    case wrongType(at: String)
    /// A field with a fixed set of values held another one.
    case unknownValue(at: String, value: String)
    case unsupportedVersion(Int)
    /// It read, and some rules failed the checks a save makes.
    case invalidRules([RuleProblem])
}

extension ConfigFile {
    /// Reads the file strictly: a missing required field, a wrong type or a
    /// value outside a field's fixed set is an error, never a default. Does not
    /// run the rule checks; `ConfigStore` and `ImportPlan` do.
    public static func parse(_ data: Data) throws(ConfigFileError) -> ConfigFile {
        do {
            let probe = try JSONDecoder().decode(VersionProbe.self, from: data)
            guard probe.version == currentVersion else { throw ConfigFileError.unsupportedVersion(probe.version) }
            return try JSONDecoder().decode(ConfigFile.self, from: data)
        } catch let error as ConfigFileError {
            throw error
        } catch let error as DecodingError {
            throw ConfigFileError(error)
        } catch {
            throw .notJSON
        }
    }

    /// Pretty-printed with sorted keys, so a hand edit or a diff reads well.
    public func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // Strings, booleans and integers only: encoding cannot fail.
        return try! encoder.encode(self)
    }

    /// Equal down to the bytes of every text. `==` alone takes a body or
    /// value rewritten in other code points of the same letters as no change.
    public func isIdentical(to other: ConfigFile) -> Bool { self == other && encoded() == other.encoded() }
}

private struct VersionProbe: Decodable {
    let version: Int
}

extension ConfigFileError {
    init(_ error: DecodingError) {
        switch error {
        case .keyNotFound(let key, let context):
            self = .missingField(at: codingPathText(context.codingPath + [key]))
        case .typeMismatch(_, let context), .valueNotFound(_, let context):
            self = .wrongType(at: codingPathText(context.codingPath))
        case .dataCorrupted(let context):
            self = context.codingPath.isEmpty ? .notJSON : .wrongType(at: codingPathText(context.codingPath))
        @unknown default:
            self = .notJSON
        }
    }
}

func codingPathText(_ path: [any CodingKey]) -> String {
    var text = ""
    for key in path {
        if let index = key.intValue {
            text += "[\(index)]"
        } else {
            text += text.isEmpty ? key.stringValue : "." + key.stringValue
        }
    }
    return text
}

/// A string field with a fixed set of values; anything else is rejected with
/// where it was and what it held.
private func decodeChoice<T: RawRepresentable, K: CodingKey>(_ type: T.Type, in container: KeyedDecodingContainer<K>, forKey key: K) throws -> T where T.RawValue == String {
    let raw = try container.decode(String.self, forKey: key)
    guard let value = T(rawValue: raw) else {
        throw ConfigFileError.unknownValue(at: codingPathText(container.codingPath + [key]), value: raw)
    }
    return value
}

extension ConfigFile: Codable {
    enum Keys: String, CodingKey { case version, rules, language }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        rules = try container.decode([Rule].self, forKey: .rules)
        language = container.contains(.language) ? try decodeChoice(LanguageChoice.self, in: container, forKey: .language) : .system
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(Self.currentVersion, forKey: .version)
        try container.encode(rules, forKey: .rules)
        // Written only when picked: a file that follows the system reads the
        // same as before the field existed, byte for byte.
        if language != .system { try container.encode(language.rawValue, forKey: .language) }
    }
}

extension Rule: Codable {
    enum Keys: String, CodingKey {
        case id, name, note, enabled, source, match, target, keepHost, rewriteOrigin, headers
        case cors, cacheOff, responseHeaders, keepResponseAddresses, delayMilliseconds, forcedStatus, forcedBody, group, methods
        case graphQLOperations = "graphqlOperations"
        case dropHeaders, dropResponseHeaders, cookies, dropCookies, responseCookies, dropResponseCookies
        case replaceRequestBody, replaceResponseBody
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        note = try container.decodeIfPresent(String.self, forKey: .note)
        enabled = try container.decode(Bool.self, forKey: .enabled)
        source = container.contains(.source) ? try decodeChoice(RuleSource.self, in: container, forKey: .source) : .app
        match = try container.decode(RuleMatch.self, forKey: .match)
        target = try container.decode(RuleTarget.self, forKey: .target)
        keepHost = try container.decodeIfPresent(Bool.self, forKey: .keepHost) ?? false
        rewriteOrigin = try container.decodeIfPresent(Bool.self, forKey: .rewriteOrigin) ?? false
        headers = try container.decodeIfPresent([HeaderSetting].self, forKey: .headers) ?? []
        cors = try container.decodeIfPresent(Bool.self, forKey: .cors) ?? false
        cacheOff = try container.decodeIfPresent(Bool.self, forKey: .cacheOff) ?? false
        responseHeaders = try container.decodeIfPresent([ResponseHeader].self, forKey: .responseHeaders) ?? []
        keepResponseAddresses = try container.decodeIfPresent(Bool.self, forKey: .keepResponseAddresses) ?? false
        delayMilliseconds = try container.decodeIfPresent(Int.self, forKey: .delayMilliseconds)
        forcedStatus = try container.decodeIfPresent(Int.self, forKey: .forcedStatus)
        forcedBody = try container.decodeIfPresent(String.self, forKey: .forcedBody)
        group = try container.decodeIfPresent(String.self, forKey: .group)
        methods = try container.decodeIfPresent([String].self, forKey: .methods).map { words in
            // Read without case, as `RuleMethod.parse` reads typed ones. An empty
            // list stays empty, so the checks name it rather than the reader.
            var found = Set<RuleMethod>()
            for (index, word) in words.enumerated() {
                guard let method = RuleMethod(rawValue: word.uppercased()) else {
                    throw ConfigFileError.unknownValue(at: codingPathText(container.codingPath + [Keys.methods]) + "[\(index)]", value: word)
                }
                found.insert(method)
            }
            return found
        }
        graphQLOperations = try container.decodeIfPresent([String].self, forKey: .graphQLOperations).map { names in
            // An empty list and too long a one are left to the checks, as for the methods.
            for (index, name) in names.enumerated() where !GraphQLOperation.isName(name) {
                throw ConfigFileError.unknownValue(at: codingPathText(container.codingPath + [Keys.graphQLOperations]) + "[\(index)]", value: name)
            }
            return Set(names)
        }
        dropHeaders = try container.decodeIfPresent([String].self, forKey: .dropHeaders) ?? []
        dropResponseHeaders = try container.decodeIfPresent([String].self, forKey: .dropResponseHeaders) ?? []
        cookies = try container.decodeIfPresent([CookieSetting].self, forKey: .cookies) ?? []
        dropCookies = try container.decodeIfPresent([String].self, forKey: .dropCookies) ?? []
        responseCookies = try container.decodeIfPresent([String].self, forKey: .responseCookies) ?? []
        dropResponseCookies = try container.decodeIfPresent([String].self, forKey: .dropResponseCookies) ?? []
        replaceRequestBody = try container.decodeIfPresent(RequestBodySetting.self, forKey: .replaceRequestBody)
        replaceResponseBody = try container.decodeIfPresent(String.self, forKey: .replaceResponseBody)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encodeIfPresent(note, forKey: .note)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(source, forKey: .source)
        try container.encode(match, forKey: .match)
        try container.encode(target, forKey: .target)
        try container.encode(keepHost, forKey: .keepHost)
        try container.encode(rewriteOrigin, forKey: .rewriteOrigin)
        try container.encode(headers, forKey: .headers)
        // Written only when set: a file that uses none of them reads the same
        // as before they existed, byte for byte.
        if cors { try container.encode(cors, forKey: .cors) }
        if cacheOff { try container.encode(cacheOff, forKey: .cacheOff) }
        if !responseHeaders.isEmpty { try container.encode(responseHeaders, forKey: .responseHeaders) }
        if keepResponseAddresses { try container.encode(keepResponseAddresses, forKey: .keepResponseAddresses) }
        try container.encodeIfPresent(delayMilliseconds, forKey: .delayMilliseconds)
        try container.encodeIfPresent(forcedStatus, forKey: .forcedStatus)
        try container.encodeIfPresent(forcedBody, forKey: .forcedBody)
        try container.encodeIfPresent(group, forKey: .group)
        try container.encodeIfPresent(methods.map { $0.sorted().map(\.rawValue) }, forKey: .methods)
        try container.encodeIfPresent(graphQLOperations.map { $0.sorted() }, forKey: .graphQLOperations)
        if !dropHeaders.isEmpty { try container.encode(dropHeaders, forKey: .dropHeaders) }
        if !dropResponseHeaders.isEmpty { try container.encode(dropResponseHeaders, forKey: .dropResponseHeaders) }
        if !cookies.isEmpty { try container.encode(cookies, forKey: .cookies) }
        if !dropCookies.isEmpty { try container.encode(dropCookies, forKey: .dropCookies) }
        if !responseCookies.isEmpty { try container.encode(responseCookies, forKey: .responseCookies) }
        if !dropResponseCookies.isEmpty { try container.encode(dropResponseCookies, forKey: .dropResponseCookies) }
        try container.encodeIfPresent(replaceRequestBody, forKey: .replaceRequestBody)
        try container.encodeIfPresent(replaceResponseBody, forKey: .replaceResponseBody)
    }
}

extension RuleMatch: Codable {
    enum Kind: String { case pattern, regex }
    enum Keys: String, CodingKey { case kind, pattern, stripPath, regex, hosts, stripPrefix }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        switch try decodeChoice(Kind.self, in: container, forKey: .kind) {
        case .pattern:
            self = .pattern(
                try container.decode(String.self, forKey: .pattern),
                stripPath: try container.decodeIfPresent(Bool.self, forKey: .stripPath) ?? false
            )
        case .regex:
            self = .regex(
                try container.decode(String.self, forKey: .regex),
                hosts: try container.decode([String].self, forKey: .hosts),
                stripPrefix: try container.decodeIfPresent(String.self, forKey: .stripPrefix)
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        switch self {
        case .pattern(let pattern, let stripPath):
            try container.encode(Kind.pattern.rawValue, forKey: .kind)
            try container.encode(pattern, forKey: .pattern)
            try container.encode(stripPath, forKey: .stripPath)
        case .regex(let regex, let hosts, let stripPrefix):
            try container.encode(Kind.regex.rawValue, forKey: .kind)
            try container.encode(regex, forKey: .regex)
            try container.encode(hosts, forKey: .hosts)
            try container.encodeIfPresent(stripPrefix, forKey: .stripPrefix)
        }
    }
}

extension RuleTarget: Codable {
    enum Kind: String { case local, remote, passthrough }
    enum Keys: String, CodingKey { case kind, port, url }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        switch try decodeChoice(Kind.self, in: container, forKey: .kind) {
        case .local: self = .local(port: try container.decode(Int.self, forKey: .port))
        case .remote: self = .remote(try container.decode(String.self, forKey: .url))
        case .passthrough: self = .passthrough
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        switch self {
        case .local(let port):
            try container.encode(Kind.local.rawValue, forKey: .kind)
            try container.encode(port, forKey: .port)
        case .remote(let url):
            try container.encode(Kind.remote.rawValue, forKey: .kind)
            try container.encode(url, forKey: .url)
        case .passthrough:
            try container.encode(Kind.passthrough.rawValue, forKey: .kind)
        }
    }
}

extension ResponseHeader: Codable {
    enum Keys: String, CodingKey { case name, value }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        name = try container.decode(String.self, forKey: .name)
        value = try container.decode(String.self, forKey: .value)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(name, forKey: .name)
        try container.encode(value, forKey: .value)
    }
}

extension HeaderSetting: Codable {
    enum Keys: String, CodingKey { case name, value }

    /// "value" must be there; null is how an export without values says so.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        name = try container.decode(String.self, forKey: .name)
        value = try decodeLeftOut(String.self, in: container, forKey: .value)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(name, forKey: .name)
        try encodeLeftOut(value, in: &container, forKey: .value)
    }
}

extension CookieSetting: Codable {
    enum Keys: String, CodingKey { case name, value }

    /// Read as `HeaderSetting` is: "value" must be there, null when an export left it out.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        name = try container.decode(String.self, forKey: .name)
        value = try decodeLeftOut(String.self, in: container, forKey: .value)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(name, forKey: .name)
        try encodeLeftOut(value, in: &container, forKey: .value)
    }
}

extension RequestBodySetting: Codable {
    enum Keys: String, CodingKey { case text }

    /// Read as `HeaderSetting` is: "text" must be there, null when an export left it out.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        text = try decodeLeftOut(String.self, in: container, forKey: .text)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try encodeLeftOut(text, in: &container, forKey: .text)
    }
}

/// A request value an export may leave out: the key must be there, and null
/// says it was left out, so a file that lost the key by mistake is not read
/// as one that left the value out on purpose.
private func decodeLeftOut<T: Decodable, K: CodingKey>(_ type: T.Type, in container: KeyedDecodingContainer<K>, forKey key: K) throws -> T? {
    guard container.contains(key) else {
        throw ConfigFileError.missingField(at: codingPathText(container.codingPath + [key]))
    }
    return try container.decodeNil(forKey: key) ? nil : try container.decode(T.self, forKey: key)
}

private func encodeLeftOut<T: Encodable, K: CodingKey>(_ value: T?, in container: inout KeyedEncodingContainer<K>, forKey key: K) throws {
    if let value { try container.encode(value, forKey: key) } else { try container.encodeNil(forKey: key) }
}

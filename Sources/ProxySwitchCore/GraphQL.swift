import Foundation

/// GraphQL requests of a site all go to one address, so a rule may also be
/// limited to some operation names (`Rule.graphQLOperations`). What a name is, how a
/// typed one is read and how a request's is found live here alone.
public enum GraphQLOperation {
    /// Our own limits, not GraphQL's: longer than any generated name, and
    /// few enough that a pasted file cannot grow every rule list without bound.
    public static let nameLimit = 128
    public static let countLimit = 32
    /// The most request body, in bytes, the engine holds to read a name from.
    /// Our own limit: a request with a name in it is a query and its
    /// variables; files go as multipart, which is never held.
    public static let bodyLimit = 1024 * 1024

    /// A GraphQL Name (spec 2.1.9: a letter or _, then letters, digits and _),
    /// at most `nameLimit` long. Judged by bytes: Swift compares strings by
    /// canonical equivalence, which takes the Kelvin sign as the letter K.
    public static func isName(_ text: String) -> Bool {
        let bytes = text.utf8
        guard let first = bytes.first, isNameStart(first), bytes.count <= nameLimit else { return false }
        return bytes.allSatisfy(isNameByte)
    }

    /// Typed names, split at commas and spaces: "GetUser, SaveUser". Repeats
    /// count once and case counts. Nothing between commas, a text that is no
    /// name and too many of them are refused, before anything runs.
    public static func parse(_ words: [String]) -> Result<Set<String>, GraphQLNameError> {
        var found = Set<String>()
        for word in words {
            for piece in word.split(separator: ",", omittingEmptySubsequences: false) {
                let names = piece.split(whereSeparator: \.isWhitespace).map(String.init)
                guard !names.isEmpty else { return .failure(.empty) }
                for name in names {
                    guard isName(name) else { return .failure(.notAllowed(name)) }
                    found.insert(name)
                }
            }
        }
        if let problem = problem(found) { return .failure(problem) }
        return .success(found)
    }

    /// Why a rule cannot hold these names, or nil when it can.
    public static func problem(_ names: Set<String>) -> GraphQLNameError? {
        if names.isEmpty { return .empty }
        if let wrong = names.sorted().first(where: { !isName($0) }) { return .notAllowed(wrong) }
        return names.count > countLimit ? .tooMany : nil
    }

    /// "GetUser, SaveUser": a set as people read it and as it is stored, sorted.
    public static func text(_ names: Set<String>) -> String { names.sorted().joined(separator: ", ") }

    // MARK: A request's name

    /// Whether a request with this method carries its operation in the
    /// address (GraphQL over HTTP 6.2) rather than in its body.
    public static func isInAddress(method: String) -> Bool {
        method == RuleMethod.GET.rawValue || method == RuleMethod.HEAD.rawValue
    }

    /// The name a GET's address carries: operationName, or the one named
    /// operation of its query parameter.
    public static func name(inAddress url: RequestURL) -> String? {
        var values: [String: String] = [:]
        for pair in (url.query ?? "").split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, let key = formDecoded(parts[0]), key == "operationName" || key == "query", values[key] == nil else { continue }
            values[key] = formDecoded(parts[1])
        }
        return name(operationName: values["operationName"], query: values["query"])
    }

    /// + is a space in a query string (application/x-www-form-urlencoded).
    private static func formDecoded(_ text: Substring) -> String? {
        text.replacingOccurrences(of: "+", with: " ").removingPercentEncoding
    }

    /// The name a whole request body carries, if it is one JSON object with
    /// one. A batch (an array), another format and a request without a name have none.
    public static func name(inBody body: [UInt8]) -> String? {
        // JSON is UTF-8 throughout (RFC 8259 8.1); below, wrong bytes in a text would pass as U+FFFD.
        guard String(validating: body, as: UTF8.self) != nil else { return nil }
        var reader = JSONObjectReader(body)
        guard let members = reader.strings(of: ["operationName", "query"]) else { return nil }
        switch members["operationName"] {
        case .other: return nil
        case .text(let text): return name(operationName: text, query: members["query"]?.text)
        case .null, nil: return name(operationName: nil, query: members["query"]?.text)
        }
    }

    private static func name(operationName: String?, query: String?) -> String? {
        if let operationName, !operationName.isEmpty { return isName(operationName) ? operationName : nil }
        return query.flatMap(name(inQuery:))
    }

    /// The name of a query document's one operation; nil when it is unnamed
    /// or there are more, since the server is then told which by operationName alone.
    public static func name(inQuery query: String) -> String? {
        guard let names = operations(inQuery: query), names.count == 1, let name = names[0] else { return nil }
        return isName(name) ? name : nil
    }

    /// The names of a query document's operations in order, nil for an unnamed
    /// one; empty when it holds fragments alone. Nil when `query` does not
    /// read as a document a request may carry.
    public static func operations(inQuery query: String) -> [String?]? {
        var reader = GraphQLDocumentReader(Array(query.utf8))
        return reader.operations()
    }

    /// What the start of a body says about the rest.
    enum BodyStart: Equatable, Sendable {
        /// Only spaces so far.
        case unknown
        /// Starts as a JSON object: a name may be in it.
        case object
        /// Anything else: no name, whatever follows.
        case other
    }

    /// Looks past a byte order mark and JSON's white space.
    static func start(ofBody body: [UInt8]) -> BodyStart {
        let mark: [UInt8] = [0xEF, 0xBB, 0xBF]
        if body.count < mark.count, mark.starts(with: body) { return .unknown }
        guard let first = body.dropFirst(body.starts(with: mark) ? mark.count : 0).first(where: { !isJSONSpace($0) }) else { return .unknown }
        return first == UInt8(ascii: "{") ? .object : .other
    }

    fileprivate static func isJSONSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D }
    fileprivate static func isNameStart(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) || byte == UInt8(ascii: "_")
    }
    fileprivate static func isNameByte(_ byte: UInt8) -> Bool {
        isNameStart(byte) || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    }
}

/// Why names cannot be a rule's.
public enum GraphQLNameError: Error, Equatable, Sendable {
    /// No name at all, or none between commas.
    case empty
    /// Not a name (`GraphQLOperation.isName`), as given.
    case notAllowed(String)
    /// More than `GraphQLOperation.countLimit`.
    case tooMany
}

/// What is known of the operation name of the request being judged.
public enum GraphQLRequestName: Equatable, Sendable {
    /// Not looked for yet. `RuleBook.decide` asks for it when a rule needs it.
    case unread
    /// The request has none: a rule with names is not its rule.
    case absent
    case named(String)
    /// The request may have one, but its body cannot be read.
    case unreadable(GraphQLUnreadable)

    init(read name: String?) { self = name.map(GraphQLRequestName.named) ?? .absent }

    /// What a request whose body needs no reading has: a GET's from its address.
    public static func read(inAddress url: RequestURL) -> GraphQLRequestName { GraphQLRequestName(read: GraphQLOperation.name(inAddress: url)) }
    /// From a whole body.
    public static func read(inBody body: [UInt8]) -> GraphQLRequestName { GraphQLRequestName(read: GraphQLOperation.name(inBody: body)) }

    public var name: String? {
        if case .named(let name) = self { return name }
        return nil
    }

    /// Whether a rule for `names` is not the request's, whatever its URL
    /// says. False while the name is not known.
    func rulesOut(_ names: Set<String>) -> Bool {
        switch self {
        case .unread, .unreadable: false
        case .absent: true
        case .named(let name): !names.contains(name)
        }
    }
}

/// Reads the name from a body as it arrives, holding no more of it than the
/// answer needs: a body that does not start as a JSON object is settled by
/// its first character, and one over `GraphQLOperation.bodyLimit` by its size.
/// The answer is the same however the body is cut into parts.
public struct GraphQLBodyReader: Sendable {
    private var bytes: [UInt8] = []
    private var start = GraphQLOperation.BodyStart.unknown

    public init() {}

    /// nil while more is needed. Once settled, nothing after it changes the answer.
    public mutating func take(_ more: some Collection<UInt8>) -> GraphQLRequestName? {
        // Only what came since matters once a byte order mark cannot begin
        // any more, so white space in many small parts is not read again each time.
        let settled = bytes.count >= 3 ? bytes.count : 0
        bytes += more
        if start == .unknown {
            // Not past the limit: a first character there comes too late when
            // the parts are small, so it does not count when they are large.
            let end = min(bytes.count, GraphQLOperation.bodyLimit), from = min(settled, end)
            start = GraphQLOperation.start(ofBody: from == 0 ? Array(bytes[..<end]) : [0x20] + bytes[from..<end])
        }
        if start == .other { return .absent }
        return bytes.count > GraphQLOperation.bodyLimit ? .unreadable(.tooLarge) : nil
    }

    /// The answer once the body is whole.
    public func end() -> GraphQLRequestName {
        start == .object ? .read(inBody: bytes) : .absent
    }
}

/// Why the engine could not look for a name in a request body.
public enum GraphQLUnreadable: Equatable, Sendable, CaseIterable {
    /// Starts as a JSON object and is longer than `GraphQLOperation.bodyLimit`.
    case tooLarge
    /// Content-Encoding: the bytes are not the JSON itself.
    case encoded
}

/// Reads the text members of one JSON object by name. JSONSerialization is
/// not used here: it takes the first of a repeated key where JSON.parse and
/// most servers take the last, and refuses an unpaired surrogate and deep
/// nesting that they accept. Either would call a named mutation nameless and
/// let it through to the real server.
private struct JSONObjectReader {
    enum Member {
        case text(String), null, other

        var text: String? {
            if case .text(let text) = self { return text }
            return nil
        }
    }

    private let bytes: [UInt8]
    private var at = 0

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { at = 3 }
    }

    /// nil when the bytes are not one JSON object, a value nobody asked for
    /// included: a server refuses the whole body for it.
    mutating func strings(of wanted: Set<String>) -> [String: Member]? {
        guard take("{") else { return nil }
        var found: [String: Member] = [:]
        if !take("}") {
            repeat {
                skipSpace()
                guard let key = string(), take(":") else { return nil }
                skipSpace()
                guard at < bytes.count else { return nil }
                if bytes[at] == UInt8(ascii: "\"") {
                    guard let value = string() else { return nil }
                    if wanted.contains(key) { found[key] = .text(value) }
                } else {
                    let start = at
                    guard skipValue() else { return nil }
                    if wanted.contains(key) { found[key] = bytes[start..<at].elementsEqual("null".utf8) ? .null : .other }
                }
            } while take(",")
            guard take("}") else { return nil }
        }
        skipSpace()
        return at == bytes.count ? found : nil
    }

    private mutating func skipSpace() {
        while at < bytes.count, GraphQLOperation.isJSONSpace(bytes[at]) { at += 1 }
    }

    private mutating func take(_ character: Unicode.Scalar) -> Bool {
        skipSpace()
        guard at < bytes.count, bytes[at] == UInt8(ascii: character) else { return false }
        at += 1
        return true
    }

    /// A value to its end, by JSON's grammar. What is open is kept in a list:
    /// one call for each level would run out of stack on deep nesting.
    private mutating func skipValue() -> Bool {
        var closers: [Unicode.Scalar] = []
        value: while true {
            skipSpace()
            guard at < bytes.count else { return false }
            switch bytes[at] {
            case UInt8(ascii: "{"):
                at += 1
                if !take("}") {
                    guard skipKey() else { return false }
                    closers.append("}")
                    continue value
                }
            case UInt8(ascii: "["):
                at += 1
                if !take("]") {
                    closers.append("]")
                    continue value
                }
            case UInt8(ascii: "\""):
                guard string() != nil else { return false }
            case UInt8(ascii: "t"):
                guard skipWord("true") else { return false }
            case UInt8(ascii: "f"):
                guard skipWord("false") else { return false }
            case UInt8(ascii: "n"):
                guard skipWord("null") else { return false }
            default:
                guard skipNumber() else { return false }
            }
            while let closer = closers.last {
                if take(",") {
                    if closer == "}" { guard skipKey() else { return false } }
                    continue value
                }
                guard take(closer) else { return false }
                closers.removeLast()
            }
            return true
        }
    }

    private mutating func skipKey() -> Bool {
        skipSpace()
        return string() != nil && take(":")
    }

    private mutating func skipWord(_ word: StaticString) -> Bool {
        let end = at + word.utf8CodeUnitCount
        guard end <= bytes.count, bytes[at..<end].elementsEqual(UnsafeBufferPointer(start: word.utf8Start, count: word.utf8CodeUnitCount)) else { return false }
        at = end
        return true
    }

    private mutating func skipNumber() -> Bool {
        func isDigit(_ index: Int) -> Bool { index < bytes.count && (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[index]) }
        func skipDigits() -> Bool {
            let start = at
            while isDigit(at) { at += 1 }
            return at > start
        }
        if at < bytes.count, bytes[at] == UInt8(ascii: "-") { at += 1 }
        if at < bytes.count, bytes[at] == UInt8(ascii: "0") {
            // No digit may follow: what comes next must end the value.
            at += 1
        } else {
            guard skipDigits() else { return false }
        }
        if at < bytes.count, bytes[at] == UInt8(ascii: ".") {
            at += 1
            guard skipDigits() else { return false }
        }
        if at < bytes.count, bytes[at] | 0x20 == UInt8(ascii: "e") {
            at += 1
            if at < bytes.count, bytes[at] == UInt8(ascii: "+") || bytes[at] == UInt8(ascii: "-") { at += 1 }
            guard skipDigits() else { return false }
        }
        return true
    }

    /// The string at `at`, escapes undone; an unpaired surrogate becomes
    /// U+FFFD. A bare control character is let through, as some servers do.
    private mutating func string() -> String? {
        guard at < bytes.count, bytes[at] == UInt8(ascii: "\"") else { return nil }
        at += 1
        var out: [UInt8] = []
        var units: [UInt16] = []
        func flush() {
            guard !units.isEmpty else { return }
            out += Array(String(decoding: units, as: UTF16.self).utf8)
            units = []
        }
        while at < bytes.count {
            let byte = bytes[at]
            at += 1
            if byte == UInt8(ascii: "\"") {
                flush()
                return String(decoding: out, as: UTF8.self)
            }
            guard byte == UInt8(ascii: "\\") else {
                flush()
                out.append(byte)
                continue
            }
            guard at < bytes.count else { return nil }
            let escape = bytes[at]
            at += 1
            if escape == UInt8(ascii: "u") {
                // Checked first: UInt16 also reads a sign.
                guard at + 4 <= bytes.count, bytes[at..<at + 4].allSatisfy({ Character(Unicode.Scalar($0)).isHexDigit }),
                      let unit = UInt16(String(decoding: bytes[at..<at + 4], as: UTF8.self), radix: 16) else { return nil }
                at += 4
                units.append(unit)
                continue
            }
            flush()
            switch escape {
            case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): out.append(escape)
            case UInt8(ascii: "b"): out.append(0x08)
            case UInt8(ascii: "f"): out.append(0x0C)
            case UInt8(ascii: "n"): out.append(0x0A)
            case UInt8(ascii: "r"): out.append(0x0D)
            case UInt8(ascii: "t"): out.append(0x09)
            default: return nil
            }
        }
        return nil
    }
}

/// Reads only as much of a GraphQL document as tells its operations apart:
/// comments, strings and block strings are stepped over, and so is everything
/// inside brackets, where "query" or "mutation" is a field or an argument.
private struct GraphQLDocumentReader {
    private enum Token: Equatable {
        case name(String), open(UInt8), close, text, other
    }

    private let bytes: [UInt8]
    private var at = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    /// Each operation's name, nil for an unnamed one. Nil when there is
    /// neither an operation nor a fragment, or anything a request document may not hold.
    mutating func operations() -> [String?]? {
        var names: [String?] = []
        var hasFragment = false
        while let token = next() {
            switch token {
            case .open(UInt8(ascii: "{")):
                // JSON written into the query, "{\"match\": …}", is no selection.
                guard beginsSelection(), skipToClose() else { return nil }
                names.append(nil)
            case .name("query"), .name("mutation"), .name("subscription"):
                guard let after = next() else { return nil }
                if case .name(let name) = after { names.append(name) } else { names.append(nil) }
                guard skipBody(after: after) else { return nil }
            case .name("fragment"):
                guard skipBody(after: nil) else { return nil }
                hasFragment = true
            case .text: continue // A description in front of a definition.
            default: return nil
            }
        }
        return names.isEmpty && !hasFragment ? nil : names
    }

    /// Whether a field or a "..." comes next.
    private func beginsSelection() -> Bool {
        var ahead = self
        switch ahead.next() {
        case .name: return true
        case .other: return bytes[ahead.at - 1] == UInt8(ascii: ".")
        default: return false
        }
    }

    /// Past variables and directives, whose brackets may hold braces, and
    /// then past the definition's own { }.
    private mutating func skipBody(after first: Token?) -> Bool {
        var token = first ?? next()
        while let one = token {
            if case .open(let bracket) = one {
                guard skipToClose() else { return false }
                if bracket == UInt8(ascii: "{") { return true }
            } else if one == .close {
                return false
            }
            token = next()
        }
        return false
    }

    /// From inside a bracket to past the one that closes it.
    private mutating func skipToClose() -> Bool {
        var depth = 1
        while let token = next() {
            if case .open = token { depth += 1 }
            if token == .close { depth -= 1 }
            if depth == 0 { return true }
        }
        return false
    }

    private mutating func next() -> Token? {
        while at < bytes.count {
            let byte = bytes[at]
            if byte == UInt8(ascii: "#") {
                while at < bytes.count, bytes[at] != 0x0A, bytes[at] != 0x0D { at += 1 }
                continue
            }
            if GraphQLOperation.isNameStart(byte) {
                let start = at
                while at < bytes.count, GraphQLOperation.isNameByte(bytes[at]) { at += 1 }
                return .name(String(decoding: bytes[start..<at], as: UTF8.self))
            }
            if byte == UInt8(ascii: "\"") {
                skipString()
                return .text
            }
            at += 1
            switch byte {
            // Commas and a byte order mark count as space (spec 2.1.7).
            case UInt8(ascii: ","), 0xEF, 0xBB, 0xBF: continue
            case _ where GraphQLOperation.isJSONSpace(byte): continue
            case UInt8(ascii: "{"), UInt8(ascii: "("), UInt8(ascii: "["): return .open(byte)
            case UInt8(ascii: "}"), UInt8(ascii: ")"), UInt8(ascii: "]"): return .close
            default: return .other
            }
        }
        return nil
    }

    private mutating func skipString() {
        let quote = UInt8(ascii: "\"")
        let block = [quote, quote, quote]
        if bytes[at...].starts(with: block) {
            at += 3
            while at < bytes.count, !bytes[at...].starts(with: block) {
                // \""" does not end a block string.
                at += bytes[at] == UInt8(ascii: "\\") && bytes[(at + 1)...].starts(with: block) ? 4 : 1
            }
            at = min(at + 3, bytes.count)
            return
        }
        at += 1
        while at < bytes.count, bytes[at] != quote { at += bytes[at] == UInt8(ascii: "\\") ? 2 : 1 }
        at = min(at + 1, bytes.count)
    }
}

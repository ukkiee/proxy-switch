import Foundation

/// One Set-Cookie line read the way RFC 6265bis 5.6 reads it: the name-value
/// pair runs to the first ";", the name to the pair's first "=" (with none,
/// the name is empty and the whole pair is the value), both without
/// surrounding WSP; attributes are split on ";" and at their first "=". The
/// address fixes, the rule's own lines and the lines a rule takes out all
/// read a line through this one reader.
struct SetCookieLine {
    /// The line as sent.
    let line: String
    /// The line split on ";", untouched, so a fix can leave some out and join
    /// the rest byte for byte.
    let segments: [String]
    /// As written: cookie names compare exactly.
    let name: String
    let value: String
    /// Names lowercased, values trimmed. A value over 1024 octets is left
    /// out: 5.6 ignores such an attribute.
    let attributes: [(index: Int, name: String, value: String)]

    init(_ line: String) {
        self.line = line
        segments = line.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        let pair = segments.first ?? ""
        let equals = pair.firstIndex(of: "=")
        name = equals.map { String(pair[..<$0]) }?.trimmingCharacters(in: cookieWhitespace) ?? ""
        value = String(pair[(equals.map { pair.index(after: $0) } ?? pair.startIndex)...]).trimmingCharacters(in: cookieWhitespace)
        var attributes: [(index: Int, name: String, value: String)] = []
        for (index, segment) in segments.enumerated().dropFirst() {
            let equals = segment.firstIndex(of: "=")
            let attributeName = String(segment[..<(equals ?? segment.endIndex)]).trimmingCharacters(in: cookieWhitespace).lowercased()
            let value = equals.map { String(segment[segment.index(after: $0)...]) }?.trimmingCharacters(in: cookieWhitespace) ?? ""
            guard value.utf8.count <= 1024 else { continue }
            attributes.append((index, attributeName, value))
        }
        self.attributes = attributes
    }

    /// False for a line 5.6 ignores entirely: one holding a control character
    /// other than HTAB, or whose name and value come to more than 4096 octets.
    var isStored: Bool {
        !line.unicodeScalars.contains { $0.value <= 0x08 || (0x0A...0x1F).contains($0.value) || $0.value == 0x7F }
            && name.utf8.count + value.utf8.count <= 4096
    }
}

/// WSP in RFC 6265bis: space and horizontal tab.
let cookieWhitespace = CharacterSet(charactersIn: " \t")

/// RFC 6265 4.1.1 cookie-value: cookie-octets, bare or inside one pair of
/// double quotes. No space, comma, semicolon, backslash or quote of its own,
/// so a value cannot end its pair or the header early.
func isCookieValue(_ text: String) -> Bool {
    var octets = Substring(text)
    if octets.count >= 2, octets.first == "\"", octets.last == "\"" { octets = octets.dropFirst().dropLast() }
    return octets.unicodeScalars.allSatisfy { scalar in
        switch scalar.value {
        case 0x21, 0x23...0x2B, 0x2D...0x3A, 0x3C...0x5B, 0x5D...0x7E: true
        default: false
        }
    }
}

/// A cookie the rule puts on the request.
public struct RequestCookie: Equatable, Sendable {
    public let name: String
    public let value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

/// What a rule does to the request's Cookie header, cookie by cookie
/// (`Rule.cookies`, `Rule.dropCookies`). Names compare exactly, as cookie
/// names do (RFC 6265 5.3).
public struct RequestCookieEdit: Equatable, Sendable {
    /// In the rule's order.
    public let set: [RequestCookie]
    public let drop: [String]

    public init(set: [RequestCookie] = [], drop: [String] = []) {
        self.set = set
        self.drop = drop
    }

    public var isEmpty: Bool { self.set.isEmpty && drop.isEmpty }

    /// The Cookie values to send for the ones the request carried, at most one
    /// line; none when every pair went. The browser sends one line (RFC 6265
    /// 5.4); should there be more, they are joined with "; " as RFC 9113
    /// 8.2.3 joins them for HTTP/1.1. Pairs are split on ";" and trimmed;
    /// the first pair of a set name gets the rule's value and later pairs of
    /// that name go, so the server reads one value whichever pair it picks.
    /// A set name the request lacks is added at the end. With nothing to
    /// change, the values come back as sent.
    public func edited(_ values: [String]) -> [String] {
        let dropped = Set(drop)
        let wanted = Dictionary(set.map { ($0.name, $0.value) }, uniquingKeysWith: { first, _ in first })
        var written = Set<String>()
        var pairs: [String] = []
        var changed = false
        for value in values {
            for piece in value.split(separator: ";") {
                let pair = piece.trimmingCharacters(in: cookieWhitespace)
                guard !pair.isEmpty else { continue }
                let name = pair.firstIndex(of: "=").map { String(pair[..<$0]) }?.trimmingCharacters(in: cookieWhitespace) ?? ""
                if dropped.contains(name) {
                    changed = true
                } else if let newValue = wanted[name] {
                    changed = true
                    if written.insert(name).inserted { pairs.append(name + "=" + newValue) }
                } else {
                    pairs.append(pair)
                }
            }
        }
        for cookie in set where written.insert(cookie.name).inserted {
            changed = true
            pairs.append(cookie.name + "=" + cookie.value)
        }
        guard changed else { return values }
        return pairs.isEmpty ? [] : [pairs.joined(separator: "; ")]
    }
}

/// What a rule does to the response's Set-Cookie lines (`Rule.responseCookies`,
/// `Rule.dropResponseCookies`). Lines are taken out and added one by one and
/// never joined: a value may hold a comma (RFC 9110 5.3).
public struct ResponseCookieEdit: Equatable, Sendable {
    /// Whole Set-Cookie values, in the rule's order.
    public let add: [String]
    public let drop: [String]

    public init(add: [String] = [], drop: [String] = []) {
        self.add = add
        self.drop = drop
    }

    public var isEmpty: Bool { add.isEmpty && drop.isEmpty }

    /// The names whose lines `add` replaces, as `SetCookieLine` reads them.
    public var addedNames: [String] { add.map { SetCookieLine($0).name } }

    /// `response` without the lines for a dropped or added name, then the added lines.
    public func apply(to response: [HTTPHeaderField]) -> [HTTPHeaderField] {
        guard !isEmpty else { return response }
        let gone = Set(drop).union(addedNames)
        let kept = response.filter { field in
            field.name.lowercased() != "set-cookie" || !gone.contains(SetCookieLine(field.value).name)
        }
        return kept + add.map { HTTPHeaderField(name: "Set-Cookie", value: $0) }
    }
}

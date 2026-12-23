import Foundation

/// Where a text stops being JSON.
public enum JSONProblem: Error, Equatable, Sendable {
    /// The first line, from 1, that cannot be read on from.
    case line(Int)
    /// The text ends before its last bracket or value does.
    case endsEarly
    /// A comma after the last entry, by its line, with nothing wrong before
    /// it. The engine takes it and calls the body JSON; browsers do not.
    case trailingComma(line: Int)
    /// The grammar is right, but the engine's parser refuses it all the same
    /// (a number past Double, half a surrogate pair, very deep nesting), so
    /// the body goes out as text.
    case sentAsText
}

/// A line's place in a text. The editor's gutter and a JSON problem's line
/// both count by this, so they agree with each other and with the screen: a
/// line ends where TextKit begins a new one, CR LF counting once.
public enum TextLines {
    /// LF, VT, FF, CR, NEL, and the line and paragraph separators.
    static func isBreak(_ unit: UInt16) -> Bool {
        (0x0A...0x0D).contains(unit) || unit == 0x85 || unit == 0x2028 || unit == 0x2029
    }

    /// Each line's first offset, in UTF-16 units.
    public static func starts(_ units: [UInt16]) -> [Int] {
        var starts = [0]
        for (index, unit) in units.enumerated() where isBreak(unit) {
            if unit == 0x0D, index + 1 < units.count, units[index + 1] == 0x0A { continue }
            starts.append(index + 1)
        }
        return starts
    }

    /// The line, from 0, that holds the UTF-8 `offset` of `bytes`.
    static func line(at offset: Int, in bytes: [UInt8]) -> Int {
        let units = Array(String(decoding: bytes[..<offset], as: UTF8.self).utf16)
        // Between CR and LF, the line has not ended yet.
        let splitsPair = offset > 0 && offset < bytes.count && bytes[offset - 1] == 0x0D && bytes[offset] == 0x0A
        return starts(units).count - (splitsPair ? 2 : 1)
    }

    /// The line, from 0, that holds `offset`.
    public static func line(at offset: Int, starts: [Int]) -> Int {
        var (low, high) = (0, starts.count)
        while high - low > 1 {
            let middle = (low + high) / 2
            if starts[middle] <= offset { low = middle } else { high = middle }
        }
        return low
    }
}

/// A JSON text as its tokens, each kept byte for byte, so laying it out
/// again changes only the white space between them. The grammar is RFC 8259.
/// One byte order mark in front is passed over, as that RFC lets a parser do
/// and as both the engine's and `Response.json()` do.
public struct JSONText: Sendable {
    enum Token: Equatable, Sendable {
        case open(UInt8), close(UInt8), comma, colon
        /// A string, number, true, false or null, by its bytes.
        case value(Range<Int>)
    }

    let bytes: [UInt8]
    let tokens: [Token]

    private static let mark: [UInt8] = [0xEF, 0xBB, 0xBF]

    /// Whether the first character other than white space opens an object or array.
    public static func looksLikeOne(_ text: String) -> Bool {
        let bytes = text.utf8
        guard let first = bytes.dropFirst(bytes.starts(with: mark) ? mark.count : 0).first(where: { !isSpace($0) }) else { return false }
        return first == UInt8(ascii: "{") || first == UInt8(ascii: "[")
    }

    static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D }

    public static func read(_ text: String) -> Result<JSONText, JSONProblem> {
        var reader = Reader(bytes: Array(text.utf8))
        do {
            try reader.read()
            return .success(JSONText(bytes: reader.bytes, tokens: reader.tokens))
        } catch {
            switch error {
            case .endsEarly: return .failure(.endsEarly)
            case .at(let offset): return .failure(.line(TextLines.line(at: offset, in: reader.bytes) + 1))
            case .trailingComma(let offset): return .failure(.trailingComma(line: TextLines.line(at: offset, in: reader.bytes) + 1))
            }
        }
    }

    /// One member of an object, by its bytes.
    struct Member: Equatable, Sendable {
        /// Where the "{" or "," in front of it is.
        let separator: Int
        /// Its quotes included.
        let key: Range<Int>
        let value: Range<Int>
    }

    /// The members of a text that is one object, in order; nil for any other JSON.
    var members: [Member]? {
        guard tokens.first == .open(UInt8(ascii: "{")) else { return nil }
        var members: [Member] = []
        var at = bytes.starts(with: Self.mark) ? Self.mark.count : 0
        var (depth, separator, valueStart) = (0, 0, 0)
        var key: Range<Int>?
        for token in tokens {
            while Self.isSpace(bytes[at]) { at += 1 }
            let start = at
            if case .value(let range) = token { at = range.upperBound } else { at += 1 }
            func end(from start: Int) {
                guard let name = key else { return }
                members.append(Member(separator: separator, key: name, value: start..<at))
                key = nil
            }
            switch token {
            case .open:
                if depth == 0 { separator = start }
                if depth == 1 { valueStart = start }
                depth += 1
            case .close:
                depth -= 1
                if depth == 1 { end(from: valueStart) }
            case .comma: if depth == 1 { separator = start }
            case .colon: break
            case .value:
                guard depth == 1 else { continue }
                if key == nil { key = start..<at } else { end(from: start) }
            }
        }
        return members
    }

    /// The one value null.
    var isNull: Bool {
        guard tokens.count == 1, case .value(let range) = tokens[0] else { return false }
        return bytes[range].elementsEqual("null".utf8)
    }

    /// The text a string token stands for; nil when it holds half a surrogate
    /// pair, which no Swift text can.
    func string(_ range: Range<Int>) -> String? { try? JSONDecoder().decode(String.self, from: Data(bytes[range])) }

    /// `text` as a JSON string, quotes included. Escapes only what has to be.
    static func quoted(_ text: String) -> [UInt8] {
        var out: [UInt8] = [UInt8(ascii: "\"")]
        out.reserveCapacity(text.utf8.count + 2)
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "\""), UInt8(ascii: "\\"): out += [UInt8(ascii: "\\"), byte]
            case 0x08: out += Array(#"\b"#.utf8)
            case 0x09: out += Array(#"\t"#.utf8)
            case 0x0A: out += Array(#"\n"#.utf8)
            case 0x0C: out += Array(#"\f"#.utf8)
            case 0x0D: out += Array(#"\r"#.utf8)
            case 0..<0x20: out += Array((byte < 0x10 ? #"\u000"# : #"\u00"#).utf8) + Array(String(byte, radix: 16).utf8)
            default: out.append(byte)
            }
        }
        out.append(UInt8(ascii: "\""))
        return out
    }

    private enum Piece {
        case byte(UInt8)
        case copy(Range<Int>)
        /// A line break and the spaces that begin the next line.
        case line(spaces: Int)
    }

    /// How many bytes `indented` has. Told without building it: nesting
    /// alone can turn a few KB into gigabytes.
    public var indentedBytes: Int {
        var count = 0
        layOut { piece in
            switch piece {
            case .byte: count += 1
            case .copy(let range): count += range.count
            case .line(let spaces): count += 1 + spaces
            }
        }
        return count
    }

    /// Two spaces a level, one entry a line; an empty object or array stays closed.
    public var indented: String {
        var out: [UInt8] = []
        layOut { piece in
            switch piece {
            case .byte(let byte): out.append(byte)
            case .copy(let range): out.append(contentsOf: bytes[range])
            case .line(let spaces):
                out.append(0x0A)
                out.append(contentsOf: repeatElement(0x20, count: spaces))
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private func layOut(_ put: (Piece) -> Void) {
        if bytes.starts(with: Self.mark) { put(.copy(0..<Self.mark.count)) }
        var depth = 0
        func breakLine() { put(.line(spaces: depth * 2)) }
        for (index, token) in tokens.enumerated() {
            switch token {
            case .open(let byte):
                put(.byte(byte))
                if case .close = tokens[index + 1] { continue }
                depth += 1
                breakLine()
            case .close(let byte):
                if case .open = tokens[index - 1] {} else {
                    depth -= 1
                    breakLine()
                }
                put(.byte(byte))
            case .comma:
                put(.byte(UInt8(ascii: ",")))
                breakLine()
            case .colon:
                put(.byte(UInt8(ascii: ":")))
                put(.byte(0x20))
            case .value(let range):
                put(.copy(range))
            }
        }
    }

    private enum Stop: Error { case at(Int), trailingComma(Int), endsEarly }

    private struct Reader {
        let bytes: [UInt8]
        var tokens: [Token] = []
        var position = 0

        init(bytes: [UInt8]) {
            self.bytes = bytes
            if bytes.starts(with: JSONText.mark) { position = JSONText.mark.count }
        }

        private enum Want { case value, valueOrClose, key, keyOrClose, colon, commaOrClose }

        mutating func read() throws(Stop) {
            /// The closing bracket each open container waits for.
            var open: [UInt8] = []
            var want = Want.value
            var lastComma: Int?
            while true {
                while position < bytes.count, JSONText.isSpace(bytes[position]) { position += 1 }
                if want == .commaOrClose, open.isEmpty {
                    if position < bytes.count { throw .at(position) }
                    return
                }
                guard position < bytes.count else { throw .endsEarly }
                let byte = bytes[position]
                switch want {
                case .valueOrClose where byte == open.last, .keyOrClose where byte == open.last, .commaOrClose where byte == open.last:
                    tokens.append(.close(byte))
                    open.removeLast()
                    position += 1
                    want = .commaOrClose
                case .value where byte == open.last && tokens.last == .comma, .key where byte == open.last:
                    throw .trailingComma(lastComma ?? position)
                case .value, .valueOrClose:
                    switch byte {
                    case UInt8(ascii: "{"), UInt8(ascii: "["):
                        let object = byte == UInt8(ascii: "{")
                        tokens.append(.open(byte))
                        open.append(object ? UInt8(ascii: "}") : UInt8(ascii: "]"))
                        position += 1
                        want = object ? .keyOrClose : .valueOrClose
                    default:
                        let start = position
                        if byte == UInt8(ascii: "\"") { try string() } else { try word() }
                        tokens.append(.value(start..<position))
                        want = .commaOrClose
                    }
                case .key, .keyOrClose:
                    guard byte == UInt8(ascii: "\"") else { throw .at(position) }
                    let start = position
                    try string()
                    tokens.append(.value(start..<position))
                    want = .colon
                case .colon:
                    guard byte == UInt8(ascii: ":") else { throw .at(position) }
                    tokens.append(.colon)
                    position += 1
                    want = .value
                case .commaOrClose:
                    guard byte == UInt8(ascii: ",") else { throw .at(position) }
                    tokens.append(.comma)
                    lastComma = position
                    position += 1
                    want = open.last == UInt8(ascii: "}") ? .key : .value
                }
            }
        }

        private mutating func string() throws(Stop) {
            let start = position
            position += 1
            while position < bytes.count {
                switch bytes[position] {
                case UInt8(ascii: "\""):
                    position += 1
                    return
                case UInt8(ascii: "\\"):
                    guard position + 1 < bytes.count else { throw .at(start) }
                    switch bytes[position + 1] {
                    case UInt8(ascii: "u"):
                        let digits = bytes[(position + 2)...].prefix(4)
                        guard digits.count == 4, digits.allSatisfy(Self.isHex) else { throw .at(position) }
                        position += 6
                    case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"), UInt8(ascii: "b"), UInt8(ascii: "f"),
                         UInt8(ascii: "n"), UInt8(ascii: "r"), UInt8(ascii: "t"):
                        position += 2
                    default: throw .at(position)
                    }
                // A line break here is an unclosed string: the line it began on.
                case 0..<0x20: throw .at(position)
                default: position += 1
                }
            }
            throw .at(start)
        }

        private static func isHex(_ byte: UInt8) -> Bool {
            isDigit(byte) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte | 0x20)
        }
        private static func isDigit(_ byte: UInt8) -> Bool { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) }

        /// A number, true, false or null.
        private mutating func word() throws(Stop) {
            for name in ["true", "false", "null"] where bytes[position...].starts(with: name.utf8) {
                position += name.utf8.count
                return
            }
            let start = position
            func at(_ byte: Character) -> Bool { position < bytes.count && bytes[position] == byte.asciiValue }
            func digits() throws(Stop) {
                guard position < bytes.count, Self.isDigit(bytes[position]) else { throw .at(start) }
                while position < bytes.count, Self.isDigit(bytes[position]) { position += 1 }
            }
            if at("-") { position += 1 }
            if at("0") { position += 1 } else { try digits() }
            if at(".") {
                position += 1
                try digits()
            }
            if at("e") || at("E") {
                position += 1
                if at("+") || at("-") { position += 1 }
                try digits()
            }
        }
    }
}

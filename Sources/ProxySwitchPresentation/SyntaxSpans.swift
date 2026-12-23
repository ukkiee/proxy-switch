import Foundation

/// A run of a body's text that is coloured alike, in UTF-16 offsets.
public struct SyntaxSpan: Equatable, Sendable {
    public enum Kind: CaseIterable, Sendable {
        /// An object's key, an attribute's or a form field's name.
        case name
        case string, number, keyword, tag, comment, punctuation
        /// GraphQL's "$name" and "@name".
        case variable, directive
    }

    public let range: Range<Int>
    public let kind: Kind
    /// What is typed right after it still belongs to it: a quoted text or a
    /// comment with no end yet, or a comment that ends with its line.
    public let isOpen: Bool

    init(range: Range<Int>, kind: Kind, isOpen: Bool = false) {
        (self.range, self.kind, self.isOpen) = (range, kind, isOpen)
    }
}

/// Finds the spans of a text for its colours and for the help with typing
/// (`CodeText`), not to judge it. Half-typed text is the
/// usual case, so every scan goes on to the end whatever it meets; whether a
/// text is right is judged elsewhere (`BodyReading`).
public enum SyntaxSpans {
    /// In order, without overlaps; text in no span has the plain colour.
    /// `jsonComments`: JavaScript's comments are found in JSON too.
    public static func find(_ units: [UInt16], _ syntax: BodyFormat, jsonComments: Bool = false) -> [SyntaxSpan] {
        var scan = Scan(units: units)
        switch syntax {
        case .json: scan.json(comments: jsonComments)
        case .graphQL: scan.graphQL()
        case .text: break
        case .html: scan.markup(scripts: true)
        case .xml: scan.markup(scripts: false)
        case .javaScript: scan.script(to: units.count)
        case .form: scan.form()
        }
        return scan.spans
    }

    /// Part of a name: letters, digits, "_", "$" and everything past ASCII but line ends.
    static func isWord(_ unit: UInt16) -> Bool { Scan.isWord(unit) }

    /// Part of a tag's or an attribute's name.
    static func isTagName(_ unit: UInt16) -> Bool { Scan.isTagName(unit) }

    /// What a tag's name can begin with: a "<" or "</" before anything else is plain text.
    static func startsTagName(_ unit: UInt16) -> Bool { Scan.startsTagName(unit) }

    private struct Scan {
        let units: [UInt16]
        var spans: [SyntaxSpan] = []
        var at = 0

        init(units: [UInt16]) { self.units = units }

        // MARK: Reading

        private func unit(_ index: Int) -> UInt16? { index < units.count ? units[index] : nil }
        private func isAt(_ index: Int, _ text: StaticString, anyCase: Bool = false) -> Bool {
            guard index + text.utf8CodeUnitCount <= units.count else { return false }
            return text.withUTF8Buffer { wanted in
                wanted.indices.allSatisfy { offset in
                    let unit = units[index + offset]
                    return unit == UInt16(wanted[offset]) || (anyCase && Self.isLetter(unit) && unit | 0x20 == UInt16(wanted[offset]))
                }
            }
        }
        private static func char(_ scalar: Unicode.Scalar) -> UInt16 { UInt16(scalar.value) }
        private static func isSpace(_ unit: UInt16) -> Bool { unit == 0x20 || (0x09...0x0D).contains(unit) }
        private static func isBreak(_ unit: UInt16) -> Bool { unit == 0x0A || unit == 0x0D }
        /// ECMAScript's line terminators. A quoted text may hold the last two.
        private static func endsScriptLine(_ unit: UInt16) -> Bool { isBreak(unit) || unit == 0x2028 || unit == 0x2029 }
        private static func isDigit(_ unit: UInt16) -> Bool { (char("0")...char("9")).contains(unit) }
        private static func isLetter(_ unit: UInt16) -> Bool { (char("a")...char("z")).contains(unit | 0x20) }
        static func isWord(_ unit: UInt16) -> Bool {
            isLetter(unit) || isDigit(unit) || unit == char("_") || unit == char("$") || (unit > 0x7F && !endsScriptLine(unit))
        }

        static func isTagName(_ unit: UInt16) -> Bool { isWord(unit) || unit == char("-") || unit == char(":") || unit == char(".") }

        static func startsTagName(_ unit: UInt16) -> Bool { isLetter(unit) || unit == char("_") || unit > 0x7F }

        private mutating func add(_ kind: SyntaxSpan.Kind, from start: Int, isOpen: Bool = false) {
            if start < at { spans.append(SyntaxSpan(range: start..<at, kind: kind, isOpen: isOpen)) }
        }
        private mutating func skip(to end: Int, while passes: (UInt16) -> Bool) {
            while at < end, passes(units[at]) { at += 1 }
        }
        /// Past the next `text`, or to `end` when there is none: false.
        private mutating func skip(past text: StaticString, to end: Int) -> Bool {
            while at < end {
                if isAt(at, text) {
                    at = min(at + text.utf8CodeUnitCount, end)
                    return true
                }
                at += 1
            }
            return false
        }
        /// Past a quoted text that starts here; false for one left open, which
        /// ends with its line unless it `spansLines`. `joinsLines`: a backslash
        /// takes a CR LF after it whole, as JavaScript's does.
        private mutating func quoted(to end: Int, escapes: Bool, spansLines: Bool, joinsLines: Bool = false) -> Bool {
            let quote = units[at]
            at += 1
            while at < end {
                let unit = units[at]
                if unit == quote {
                    at += 1
                    return true
                }
                if !spansLines, Self.isBreak(unit) { return false }
                let isEscape = escapes && unit == Self.char("\\")
                at = min(at + (isEscape ? (joinsLines && isAt(at + 1, "\r\n") ? 3 : 2) : 1), end)
            }
            return false
        }
        private mutating func number(to end: Int) {
            let start = at
            skip(to: end) { Self.isWord($0) || $0 == Self.char(".") }
            add(.number, from: start)
        }

        // MARK: Languages

        /// Past a comment that starts here.
        private mutating func scriptComment(to end: Int) {
            let start = at
            if isAt(at, "//") {
                skip(to: end) { !Self.endsScriptLine($0) }
                add(.comment, from: start, isOpen: true)
            } else {
                at = min(at + 2, end)
                let closed = skip(past: "*/", to: end)
                add(.comment, from: start, isOpen: !closed)
            }
        }

        mutating func json(comments: Bool) {
            let end = units.count
            while at < end {
                let start = at
                switch units[at] {
                case Self.char("\""):
                    let closed = quoted(to: end, escapes: true, spansLines: false)
                    var next = at
                    while let unit = unit(next), Self.isSpace(unit) { next += 1 }
                    add(unit(next) == Self.char(":") ? .name : .string, from: start, isOpen: !closed)
                case Self.char("-"), Self.char("0")...Self.char("9"):
                    at += 1
                    skip(to: end) { Self.isWord($0) || [Self.char("."), Self.char("+"), Self.char("-")].contains($0) }
                    add(.number, from: start)
                case Self.char("{"), Self.char("}"), Self.char("["), Self.char("]"), Self.char(","), Self.char(":"):
                    at += 1
                    add(.punctuation, from: start)
                case Self.char("/") where comments && (isAt(at, "//") || isAt(at, "/*")): scriptComment(to: end)
                case let unit where Self.isWord(unit):
                    skip(to: end, while: Self.isWord)
                    if ["true", "false", "null"].contains(word(start)) { add(.keyword, from: start) }
                default: at += 1
                }
            }
        }

        /// A letter or "_" of a GraphQL name, or a digit past its first.
        private static func isGraphQLName(_ unit: UInt16) -> Bool { isLetter(unit) || isDigit(unit) || unit == char("_") }

        mutating func graphQL() {
            let end = units.count
            /// The open brackets, and whether each holds values: arguments,
            /// a list or an input object, not a selection of fields.
            var holdsValues: [Bool] = []
            /// "..." came last: an "on" after it begins a type condition.
            var afterSpread = false
            while at < end {
                let start = at
                let unit = units[at]
                if Self.isSpace(unit) {
                    at += 1
                    continue
                }
                let wasSpread = afterSpread
                afterSpread = false
                switch unit {
                case Self.char("#"):
                    skip(to: end) { !Self.isBreak($0) }
                    add(.comment, from: start, isOpen: true)
                case Self.char("\""):
                    let closed = isAt(at, "\"\"\"") ? blockString(to: end) : quoted(to: end, escapes: true, spansLines: false)
                    add(.string, from: start, isOpen: !closed)
                case Self.char("$"), Self.char("@"):
                    at += 1
                    skip(to: end, while: Self.isGraphQLName)
                    add(at == start + 1 ? .punctuation : unit == Self.char("$") ? .variable : .directive, from: start)
                case _ where unit == Self.char("-") || Self.isDigit(unit):
                    at += 1
                    skip(to: end) { Self.isWord($0) || [Self.char("."), Self.char("+"), Self.char("-")].contains($0) }
                    add(.number, from: start)
                case Self.char("{"), Self.char("("), Self.char("["):
                    at += 1
                    holdsValues.append(unit != Self.char("{") || holdsValues.last == true)
                    add(.punctuation, from: start)
                case Self.char("}"), Self.char(")"), Self.char("]"):
                    at += 1
                    _ = holdsValues.popLast()
                    add(.punctuation, from: start)
                case Self.char(".") where isAt(at, "..."):
                    at += 3
                    afterSpread = true
                    add(.punctuation, from: start)
                case Self.char(":"), Self.char("="), Self.char("!"), Self.char("|"), Self.char("&"), Self.char(","):
                    at += 1
                    add(.punctuation, from: start)
                case _ where Self.isGraphQLName(unit):
                    skip(to: end, while: Self.isGraphQLName)
                    // Anywhere else these words are fields and arguments.
                    let isKeyword = switch word(start) {
                    case "query", "mutation", "subscription", "fragment": holdsValues.isEmpty
                    case "on": wasSpread || holdsValues.isEmpty
                    case "true", "false", "null": holdsValues.last == true
                    default: false
                    }
                    add(isKeyword ? .keyword : .name, from: start)
                default: at += 1
                }
            }
        }

        /// Past a text in three quotes that starts here; false for one left open.
        private mutating func blockString(to end: Int) -> Bool {
            at += 3
            while at < end {
                if isAt(at, "\\\"\"\"") {
                    at += 4
                } else if isAt(at, "\"\"\"") {
                    at += 3
                    return true
                } else {
                    at += 1
                }
            }
            return false
        }

        private func word(_ start: Int) -> String { String(decoding: units[start..<at], as: UTF16.self) }

        mutating func form() {
            let end = units.count
            while at < end {
                var start = at
                skip(to: end) { $0 != Self.char("=") && $0 != Self.char("&") }
                add(.name, from: start)
                if at < end, units[at] == Self.char("=") {
                    start = at
                    at += 1
                    add(.punctuation, from: start)
                    start = at
                    skip(to: end) { $0 != Self.char("&") }
                    add(.string, from: start)
                }
                if at < end {
                    start = at
                    at += 1
                    add(.punctuation, from: start)
                }
            }
        }

        mutating func markup(scripts: Bool) {
            let end = units.count
            while at < end {
                let start = at
                if units[at] == Self.char("&") {
                    // An entity, when it closes within a name's length.
                    at += 1
                    skip(to: min(end, start + 32)) { Self.isWord($0) || $0 == Self.char("#") }
                    if at < end, at > start + 1, units[at] == Self.char(";") {
                        at += 1
                        add(.keyword, from: start)
                    }
                } else if units[at] != Self.char("<") {
                    at += 1
                } else if isAt(at, "<!--") {
                    at += 4
                    let closed = skip(past: "-->", to: end)
                    add(.comment, from: start, isOpen: !closed)
                } else if isAt(at, "<![CDATA[") {
                    let closed = skip(past: "]]>", to: end)
                    add(.string, from: start, isOpen: !closed)
                } else if isAt(at, "<!") || isAt(at, "<?") {
                    let closed = skip(past: ">", to: end)
                    add(.comment, from: start, isOpen: !closed)
                } else {
                    let isScript = scripts && isAt(at, "<script", anyCase: true) && endsTagName(at + 7)
                    tag()
                    if isScript {
                        var close = at
                        while close < end, !(isAt(close, "</script", anyCase: true) && endsTagName(close + 8)) { close += 1 }
                        script(to: close)
                    }
                }
            }
        }

        private func endsTagName(_ index: Int) -> Bool { unit(index).map(Self.isTagName) != true }

        /// A tag from its "<": a "<" that begins no name is plain text.
        private mutating func tag() {
            let end = units.count
            var start = at
            at += 1
            if at < end, units[at] == Self.char("/") { at += 1 }
            guard at < end, Self.startsTagName(units[at]) else { return }
            skip(to: end, while: Self.isTagName)
            add(.tag, from: start)
            while at < end, units[at] != Self.char("<") {
                start = at
                switch units[at] {
                case Self.char(">"):
                    at += 1
                    add(.tag, from: start)
                    return
                case Self.char("\""), Self.char("'"):
                    let closed = quoted(to: end, escapes: false, spansLines: true)
                    add(.string, from: start, isOpen: !closed)
                case Self.char("="):
                    at += 1
                    add(.punctuation, from: start)
                    start = at
                    // A value without quotes.
                    skip(to: end) { !Self.isSpace($0) && ![Self.char(">"), Self.char("\""), Self.char("'"), Self.char("<")].contains($0) }
                    add(.string, from: start)
                case let unit where Self.isTagName(unit) || unit == Self.char("@"):
                    at += 1
                    skip(to: end, while: Self.isTagName)
                    add(.name, from: start)
                default: at += 1
                }
            }
        }

        private static let keywords: Set<String> = [
            "async", "await", "break", "case", "catch", "class", "const", "continue", "debugger", "default", "delete", "do", "else", "export",
            "extends", "false", "finally", "for", "function", "if", "import", "in", "instanceof", "let", "new", "null", "of", "return",
            "static", "super", "switch", "this", "throw", "true", "try", "typeof", "undefined", "var", "void", "while", "with", "yield",
        ]

        mutating func script(to end: Int) {
            /// Whether a "/" here would divide: it follows a value, not an operator or keyword.
            var afterValue = false
            while at < end {
                let start = at
                let unit = units[at]
                switch unit {
                case _ where Self.isSpace(unit) || Self.endsScriptLine(unit): at += 1
                case Self.char("/") where isAt(at, "//") || isAt(at, "/*"): scriptComment(to: end)
                case Self.char("/") where !afterValue:
                    let closed = expression(to: end)
                    add(.string, from: start, isOpen: !closed)
                    afterValue = true
                case Self.char("\""), Self.char("'"), Self.char("`"):
                    let closed = quoted(to: end, escapes: true, spansLines: unit == Self.char("`"), joinsLines: true)
                    add(.string, from: start, isOpen: !closed)
                    afterValue = true
                case _ where Self.isDigit(unit):
                    number(to: end)
                    afterValue = true
                case _ where Self.isWord(unit):
                    skip(to: end, while: Self.isWord)
                    let isKeyword = Self.keywords.contains(word(start))
                    if isKeyword { add(.keyword, from: start) }
                    afterValue = !isKeyword
                default:
                    at += 1
                    afterValue = unit == Self.char(")") || unit == Self.char("]") || unit == Self.char("}")
                }
            }
        }

        /// Past a regular expression and its flags; false for one left open, which ends with its line.
        private mutating func expression(to end: Int) -> Bool {
            var inClass = false
            var closed = false
            at += 1
            while at < end, !Self.endsScriptLine(units[at]) {
                let unit = units[at]
                if unit == Self.char("\\") {
                    at = min(at + 2, end)
                    continue
                }
                at += 1
                if unit == Self.char("[") { inClass = true }
                if unit == Self.char("]") { inClass = false }
                if unit == Self.char("/"), !inClass {
                    closed = true
                    break
                }
            }
            if closed { skip(to: end, while: Self.isLetter) }
            return closed
        }
    }
}

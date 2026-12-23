import Foundation

/// A body's text as the editor last read it: its lines, its colours, and
/// where its quotes, brackets and tags are. Offsets are UTF-16 units.
public struct CodeText: Sendable {
    public let units: [UInt16]
    public let syntax: BodyFormat
    /// Each line's first offset.
    public let lines: [Int]
    /// Empty past `BodyReading.limit`.
    public let spans: [SyntaxSpan]
    /// The format goes by the text (`BodyFormat.automatic`).
    let isAutomatic: Bool
    /// False past `BodyReading.limit`: nothing is known of its quotes and brackets.
    let isRead: Bool
    /// `spans` hold JSON's comments too, which it has not and people type.
    private let readsComments: Bool

    /// `syntax` is what the text is read as unless that is automatic.
    public init(_ text: String, _ syntax: BodyFormat, isAutomatic: Bool = false) {
        self.init(units: Array(text.utf16), isAutomatic ? .automatic(text) : syntax, isAutomatic: isAutomatic, isRead: text.utf8.count <= BodyReading.limit)
    }

    init(units: [UInt16], _ syntax: BodyFormat, isAutomatic: Bool, isRead: Bool, readsComments: Bool = false) {
        self.units = units
        self.syntax = syntax
        self.isAutomatic = isAutomatic
        self.isRead = isRead
        self.readsComments = readsComments
        lines = TextLines.starts(units)
        spans = isRead ? SyntaxSpans.find(units, syntax, jsonComments: readsComments) : []
    }

    /// A JSON text read again with its comments told apart, for the help
    /// alone: the colours show them as the errors they are. Nil when it can
    /// hold none, or is read so already.
    func readingComments() -> CodeText? {
        guard syntax == .json, isRead, !readsComments,
              units.indices.contains(where: { holds("/", at: $0) && (holds("/", at: $0 + 1) || holds("*", at: $0 + 1)) }) else { return nil }
        return CodeText(units: units, .json, isAutomatic: isAutomatic, isRead: true, readsComments: true)
    }

    static func unit(_ scalar: Unicode.Scalar) -> UInt16 { UInt16(scalar.value) }

    func holds(_ scalar: Unicode.Scalar, at offset: Int) -> Bool {
        units.indices.contains(offset) && units[offset] == Self.unit(scalar)
    }

    // MARK: Lines

    static func isBlank(_ unit: UInt16) -> Bool { unit == 0x20 || unit == 0x09 }

    /// The first offset from `offset` on that holds neither a space nor a tab.
    func pastBlanks(_ offset: Int) -> Int {
        var offset = offset
        while offset < units.count, Self.isBlank(units[offset]) { offset += 1 }
        return offset
    }

    func isLineEnd(_ offset: Int) -> Bool { offset == units.count || TextLines.isBreak(units[offset]) }

    func lineStart(of offset: Int) -> Int { lines[TextLines.line(at: offset, starts: lines)] }

    /// The spaces and tabs that begin the line holding `offset`.
    func indentation(at offset: Int) -> Range<Int> {
        let start = lineStart(of: offset)
        return start..<pastBlanks(start)
    }

    /// The line end the text uses, by its first.
    var lineBreak: [UInt16] {
        guard lines.count > 1 else { return [0x0A] }
        let end = lines[1] - 1
        if units[end] == 0x0D { return [0x0D] }
        return units[end] == 0x0A && end > 0 && units[end - 1] == 0x0D ? [0x0D, 0x0A] : [0x0A]
    }

    /// One more level beside `indentation`: a tab where the text indents by
    /// tabs, else two spaces, as `JSONText.indented` lays out.
    func step(beside indentation: Range<Int>) -> [UInt16] {
        let nearest = units[indentation].last ?? lines.lazy.compactMap { start in
            start < units.count && Self.isBlank(units[start]) ? units[start] : nil
        }.first
        return nearest == 0x09 ? [0x09] : [0x20, 0x20]
    }

    // MARK: Quotes and comments

    private func isQuote(_ span: SyntaxSpan) -> Bool {
        switch span.kind {
        case .string, .comment: true
        // A JSON key.
        case .name: holds("\"", at: span.range.lowerBound)
        case .number, .keyword, .tag, .punctuation, .variable, .directive: false
        }
    }

    /// A comment that ends with its line.
    private func isLineComment(_ span: SyntaxSpan) -> Bool {
        let start = span.range.lowerBound
        return syntax == .graphQL ? holds("#", at: start) : holds("/", at: start) && holds("/", at: start + 1)
    }

    /// The quoted text or comment that a character typed at `offset` would be part of.
    func quote(at offset: Int) -> SyntaxSpan? {
        var (low, high) = (0, spans.count)
        while low < high {
            let middle = (low + high) / 2
            if spans[middle].range.upperBound < offset { low = middle + 1 } else { high = middle }
        }
        guard low < spans.count, isQuote(spans[low]) else { return nil }
        let (range, isOpen) = (spans[low].range, spans[low].isOpen)
        return range.lowerBound < offset && (offset < range.upperBound || isOpen) ? spans[low] : nil
    }

    // MARK: Brackets

    /// The bracket that closes `unit`; nil when it opens none.
    static func closer(of unit: UInt16) -> UInt16? {
        switch unit {
        case Self.unit("{"): Self.unit("}")
        case Self.unit("["): Self.unit("]")
        case Self.unit("("): Self.unit(")")
        default: nil
        }
    }

    static func isCloser(_ unit: UInt16) -> Bool { [Self.unit("}"), Self.unit("]"), Self.unit(")")].contains(unit) }

    /// The part of the text around `offset` where brackets are code: all of
    /// JSON, GraphQL and JavaScript, and a script's inside in HTML.
    func code(around offset: Int) -> Range<Int>? {
        switch syntax {
        case .json, .graphQL, .javaScript: return 0..<units.count
        case .html:
            let tags = tags()
            guard let index = tags.lastIndex(where: { $0.start < offset }), tags[index].opens, isNamed(tags[index], "script"),
                  let end = tags[index].end, end < offset else { return nil }
            return (end + 1)..<(index + 1 < tags.count ? tags[index + 1].start : units.count)
        case .text, .xml, .form: return nil
        }
    }

    /// The brackets of `code` outside quotes and comments, paired: what
    /// closes the one at `opener`, and which are left open, outermost first.
    func pairBrackets(in code: Range<Int>, closing opener: Int? = nil) -> (closer: Int?, open: [Int]) {
        var open: [Int] = []
        var closer: Int?
        var at = code.lowerBound
        func read(to end: Int) {
            while at < end {
                let unit = units[at]
                if Self.closer(of: unit) != nil {
                    open.append(at)
                } else if Self.isCloser(unit), let match = open.lastIndex(where: { Self.closer(of: units[$0]) == unit }) {
                    if open[match] == opener { closer = at }
                    open.removeSubrange(match...)
                }
                at += 1
            }
        }
        for span in spans where isQuote(span) && span.range.upperBound > at {
            guard span.range.lowerBound < code.upperBound else { break }
            read(to: span.range.lowerBound)
            at = max(at, span.range.upperBound)
        }
        read(to: code.upperBound)
        return (closer, open)
    }

    /// Whether the bracket at `opener` has nothing to close it. False when
    /// that cannot be told: a quote left open may hold the closing bracket.
    func lacksCloser(_ opener: Int, in code: Range<Int>) -> Bool {
        let leftOpen = spans.contains {
            $0.isOpen && isQuote($0) && code.contains($0.range.lowerBound) && !isLineComment($0)
        }
        guard !leftOpen else { return false }
        let (closer, open) = pairBrackets(in: code, closing: opener)
        guard let closer else { return true }
        // With one bracket too few the closing one pairs with the innermost.
        // On a line of its own, further out than this one's line, it is an outer one's.
        let indentation = indentation(at: closer)
        return open.contains { $0 < opener && units[$0] == units[opener] }
            && indentation.upperBound == closer && indentation.count < self.indentation(at: opener).count
    }

    // MARK: Tags

    struct Tag {
        /// Where its "<" is.
        let start: Int
        let name: Range<Int>
        let opens: Bool
        /// Where its ">" is; nil while it has none.
        var end: Int?
    }

    /// The tags of HTML or XML, in order. What a script or style holds is not tags.
    func tags() -> [Tag] {
        guard syntax == .html || syntax == .xml else { return [] }
        var tags: [Tag] = []
        /// The script or style being read through.
        var raw: Tag?
        for span in spans where span.kind == .tag {
            let start = span.range.lowerBound
            if holds("<", at: start) {
                let opens = !holds("/", at: start + 1)
                let tag = Tag(start: start, name: (start + (opens ? 1 : 2))..<span.range.upperBound, opens: opens)
                if let held = raw {
                    guard !opens, isSameName(tag.name, held.name) else { continue }
                    raw = nil
                }
                tags.append(tag)
            } else if raw == nil, let last = tags.indices.last {
                tags[last].end = start
                if holdsRawText(tags[last]) { raw = tags[last] }
            }
        }
        return tags
    }

    private func holdsRawText(_ tag: Tag) -> Bool {
        syntax == .html && tag.opens && (isNamed(tag, "script") || isNamed(tag, "style"))
    }

    func text(_ range: Range<Int>) -> String { String(decoding: units[range], as: UTF16.self) }

    private func isNamed(_ tag: Tag, _ name: String) -> Bool { text(tag.name).lowercased() == name }

    /// HTML's names go without case, XML's by it.
    func isSameName(_ one: Range<Int>, _ other: Range<Int>) -> Bool {
        syntax == .html ? text(one).lowercased() == text(other).lowercased() : units[one] == units[other]
    }

    private static let voidNames: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr",
    ]

    /// An HTML element that never has a closing tag.
    func isVoid(_ name: Range<Int>) -> Bool { syntax == .html && Self.voidNames.contains(text(name).lowercased()) }

    /// The opening tag that a character typed at `offset` would be part of.
    func openingTag(at offset: Int) -> Tag? { openingTag(at: offset, among: tags()) }

    func openingTag(at offset: Int, among tags: [Tag]) -> Tag? {
        guard let tag = tags.last(where: { $0.start < offset }), tag.opens else { return nil }
        if let end = tag.end { return offset <= end ? tag : nil }
        // One without its ">" stops at the next "<".
        let rest = min(tag.name.upperBound, offset)..<offset
        return rest.contains { holds("<", at: $0) && quote(at: $0 + 1) == nil } ? nil : tag
    }

    /// The tags opened before `offset` and not closed before it, outermost first.
    func openTags(before offset: Int, among tags: [Tag]) -> [Tag] {
        var open: [Tag] = []
        for tag in tags where tag.start < offset {
            guard let end = tag.end else { continue }
            if tag.opens {
                if !isVoid(tag.name), !holds("/", at: end - 1) { open.append(tag) }
            } else if let match = open.lastIndex(where: { isSameName($0.name, tag.name) }) {
                // What it leaves open inside it is over too.
                open.removeSubrange(match...)
            }
        }
        return open
    }

    /// The name of the innermost tag around `offset`, when nothing after it
    /// closes that one. The tags further out do not count: closing one of
    /// those here would leave the tags crossed.
    func unclosedName(before offset: Int) -> Range<Int>? {
        let tags = tags()
        let before = openTags(before: offset, among: tags)
        /// Opened after `offset`.
        var after: [Tag] = []
        for tag in tags where tag.start > offset {
            guard let end = tag.end else { continue }
            if tag.opens {
                if !isVoid(tag.name), !holds("/", at: end - 1) { after.append(tag) }
            } else if let match = after.lastIndex(where: { isSameName($0.name, tag.name) }) {
                after.removeSubrange(match...)
            } else if let match = before.last(where: { isSameName($0.name, tag.name) }) {
                return match.start == before.last?.start ? nil : before.last?.name
            }
        }
        return before.last?.name
    }
}

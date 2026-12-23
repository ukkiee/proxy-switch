import Foundation

/// What one key does to the text besides, or instead of, typing itself.
public struct TypingEdit: Equatable, Sendable {
    /// What is replaced; empty, with an empty `text`, when only the caret moves.
    public let range: Range<Int>
    public let text: String
    /// What is selected afterwards, in the new text.
    public let selection: Range<Int>
    /// The pair whose closing half came without being typed, in the new text.
    public let added: AddedPairs.Pair?
    /// The closing tag whose name came without being typed, in the new text.
    let filled: Range<Int>?
    /// What of `range` really differs, in order: a pair between two of these stays known.
    let changes: [Change]

    struct Change: Equatable, Sendable {
        let range: Range<Int>
        /// How many units stand there afterwards.
        let count: Int
    }

    init(_ range: Range<Int>, _ units: [UInt16], selection: Range<Int>, added: AddedPairs.Pair? = nil,
         filled: Range<Int>? = nil, changes: [Change]? = nil) {
        self.range = range
        text = String(decoding: units, as: UTF16.self)
        self.selection = selection
        self.added = added
        self.filled = filled
        self.changes = changes ?? [Change(range: range, count: units.count)]
    }

    init(_ range: Range<Int>, _ units: [UInt16], caret: Int, added: AddedPairs.Pair? = nil, filled: Range<Int>? = nil) {
        self.init(range, units, selection: caret..<caret, added: added, filled: filled)
    }
}

/// The pairs whose closing half was put in for the person and which the caret
/// has not left since: only those are typed over and deleted together. Each
/// holds the caret, so each lies inside the one before it.
public struct AddedPairs: Equatable, Sendable {
    public struct Pair: Equatable, Sendable {
        /// Where the opening bracket or quote is, or the ">" of an opening tag.
        public var open: Int
        /// The closing bracket or quote, or the whole closing tag.
        public var close: Range<Int>

        var isTag: Bool { close.count > 1 }
    }

    /// A closing tag "</" was made into, and what was typed right after it.
    struct FilledTag: Equatable, Sendable {
        var tag: Range<Int>
        var typedEnd: Int
    }

    public private(set) var all: [Pair] = []
    /// Kept while the caret stays in what was typed after it.
    private(set) var filledTag: FilledTag?

    public init() {}

    var innermost: Pair? { all.last }

    public mutating func add(_ pair: Pair) { all.append(pair) }

    /// The text at `range` became `count` units long. A pair it touched is forgotten.
    public mutating func textChanged(_ range: Range<Int>, to count: Int) {
        let change = count - range.count
        all = all.compactMap { pair in
            let close = (pair.close.lowerBound + change)..<(pair.close.upperBound + change)
            if range.upperBound <= pair.open { return Pair(open: pair.open + change, close: close) }
            if range.lowerBound >= pair.close.upperBound { return pair }
            guard range.lowerBound > pair.open, range.upperBound <= pair.close.lowerBound else { return nil }
            return Pair(open: pair.open, close: close)
        }
        guard let filled = filledTag else { return }
        if range.upperBound <= filled.tag.lowerBound {
            filledTag = FilledTag(tag: (filled.tag.lowerBound + change)..<(filled.tag.upperBound + change), typedEnd: filled.typedEnd + change)
        } else if range.lowerBound >= filled.tag.upperBound, range.upperBound <= filled.typedEnd {
            filledTag?.typedEnd += change
        } else if range.lowerBound < filled.typedEnd {
            filledTag = nil
        }
    }

    public mutating func selectionChanged(to selection: Range<Int>) {
        all.removeAll { selection.lowerBound <= $0.open || selection.upperBound > $0.close.lowerBound }
        if let filled = filledTag, selection.lowerBound < filled.tag.upperBound || selection.upperBound > filled.typedEnd { filledTag = nil }
    }

    /// The pairs known once `edit` is made.
    public func after(_ edit: TypingEdit) -> AddedPairs {
        var pairs = self
        for change in edit.changes.reversed() { pairs.textChanged(change.range, to: change.count) }
        pairs.selectionChanged(to: edit.selection)
        if let pair = edit.added { pairs.add(pair) }
        if let tag = edit.filled { pairs.filledTag = FilledTag(tag: tag, typedEnd: tag.upperBound) }
        return pairs
    }
}

/// The help with typing, as VS Code gives it. Nil leaves the key to do what
/// it always does. Each answer is one edit, so one undo takes it back.
extension CodeText {
    private static let doubleQuote = unit("\""), singleQuote = unit("'"), backtick = unit("`")

    private static func isQuoteMark(_ unit: UInt16) -> Bool { [doubleQuote, singleQuote, backtick].contains(unit) }

    /// What closes `character` typed at `offset`; nil when it opens no pair there.
    private func pairCloser(of character: UInt16, at offset: Int) -> UInt16? {
        switch syntax {
        case .text, .form: return nil
        case .json:
            if character == Self.unit("(") { return nil }
            return character == Self.doubleQuote ? character : Self.closer(of: character)
        case .graphQL:
            // The third quote in a row opens a text in three quotes.
            if character == Self.doubleQuote { return holds("\"", at: offset - 1) ? nil : character }
            return Self.closer(of: character)
        case .javaScript:
            return Self.isQuoteMark(character) ? character : Self.closer(of: character)
        case .html, .xml:
            guard character == Self.doubleQuote || character == Self.singleQuote, openingTag(at: offset) != nil else { return nil }
            return character
        }
    }

    // MARK: Characters

    /// One character typed over `selection`.
    public func typing(_ character: UInt16, over selection: Range<Int>, _ added: AddedPairs = AddedPairs()) -> TypingEdit? {
        guard isRead else { return nil }
        if isAutomatic, syntax == .text, wouldOpenJSON(character, at: selection.lowerBound) {
            return CodeText(units: units, .json, isAutomatic: false, isRead: true).typing(character, over: selection, added)
        }
        switch syntax {
        case .text, .form: return nil
        case .json:
            guard character == Self.doubleQuote || Self.isCloser(character) || Self.closer(of: character) != nil else { return nil }
            if let code = readingComments() { return code.typing(character, over: selection, added) }
        case .html, .xml, .javaScript, .graphQL: break
        }
        guard selection.isEmpty else { return wrapping(selection, in: character) }
        let caret = selection.lowerBound
        if let pair = added.innermost, !pair.isTag, pair.close.lowerBound == caret, units[caret] == character,
           !(Self.isQuoteMark(character) && isEscaped(caret)) {
            return TypingEdit(caret..<caret, [], caret: caret + 1)
        }
        switch character {
        case Self.unit(">"):
            if let edit = finishingFilledTag(at: caret, added) { return edit }
            let tags = tags()
            return finishingTypedTag(at: caret, among: tags, added) ?? closingTag(at: caret, among: tags, added)
        case Self.unit("/"): return finishingClosingTag(at: caret)
        case _ where Self.isCloser(character):
            return passingLine(with: character, at: caret, added) ?? raisingCloser(character, to: caret, added) ?? closingLine(with: character, at: caret)
        default: return opening(character, at: caret)
        }
    }

    /// Whether `character` typed at `offset` makes an automatic body JSON.
    private func wouldOpenJSON(_ character: UInt16, at offset: Int) -> Bool {
        (character == Self.unit("{") || character == Self.unit("["))
            && JSONText.looksLikeOne(String(decoding: units[..<offset] + [character], as: UTF16.self))
    }

    private func isEscaped(_ offset: Int) -> Bool {
        guard syntax == .json || syntax == .javaScript || syntax == .graphQL else { return false }
        return !units[..<offset].reversed().prefix { $0 == Self.unit("\\") }.count.isMultiple(of: 2)
    }

    private func opening(_ character: UInt16, at caret: Int) -> TypingEdit? {
        guard hasRoomToClose(caret), quote(at: caret) == nil, let closer = pairCloser(of: character, at: caret) else { return nil }
        if Self.isQuoteMark(character), caret > 0, SyntaxSpans.isWord(units[caret - 1]) || holds("\\", at: caret - 1) { return nil }
        return TypingEdit(caret..<caret, [character, closer], caret: caret + 1, added: .init(open: caret, close: (caret + 1)..<(caret + 2)))
    }

    /// Before a word a closing half would land in front of what it should hold.
    private func hasRoomToClose(_ offset: Int) -> Bool {
        if isLineEnd(offset) || Self.isBlank(units[offset]) || Self.isCloser(units[offset]) { return true }
        if [Self.unit(","), Self.unit(":"), Self.unit(";")].contains(units[offset]) { return true }
        guard syntax == .html || syntax == .xml else { return false }
        return holds(">", at: offset) || (holds("/", at: offset) && holds(">", at: offset + 1))
    }

    private func wrapping(_ selection: Range<Int>, in character: UInt16) -> TypingEdit? {
        guard let closer = pairCloser(of: character, at: selection.lowerBound) else { return nil }
        let chosen = units[selection]
        // Choosing one quote and typing another changes it.
        if Self.isQuoteMark(character), chosen.count == 1, chosen.allSatisfy(Self.isQuoteMark) { return nil }
        if chosen.allSatisfy({ Self.isBlank($0) || TextLines.isBreak($0) }) { return nil }
        if syntax == .html || syntax == .xml {
            guard openingTag(at: selection.upperBound)?.start == openingTag(at: selection.lowerBound)?.start else { return nil }
        }
        let end = selection.upperBound + 1
        return TypingEdit(selection, [character] + chosen + [closer], selection: (selection.lowerBound + 1)..<end,
                          added: .init(open: selection.lowerBound, close: end..<(end + 1)))
    }

    /// The first offset of the line below the one holding `offset` when `pair`'s closing half begins it.
    private func lineBelow(_ offset: Int, begunBy pair: AddedPairs.Pair) -> Int? {
        let below = TextLines.line(at: offset, starts: lines) + 1
        guard below < lines.count, pastBlanks(lines[below]) == pair.close.lowerBound else { return nil }
        return lines[below]
    }

    /// Whether what is typed out at `offset` closes `pair`: only then may the
    /// half put in take its place. One opened since, without a closing half of
    /// its own, is closed first.
    private func closes(_ pair: AddedPairs.Pair, at offset: Int, among tags: [Tag] = []) -> Bool {
        if pair.isTag {
            let name = (pair.close.lowerBound + 2)..<(pair.close.upperBound - 1)
            return openTags(before: offset, among: tags).last { isSameName($0.name, name) }?.end == pair.open
        }
        guard !mayMisread(before: offset), let code = code(around: offset) else { return false }
        return pairBrackets(in: code.lowerBound..<offset).open.last == pair.open
    }

    /// Whether a script's line has a "/" outside its quoted texts before
    /// `offset`. `SyntaxSpans` tells a division from a regular expression by
    /// a guess, and after a wrong one what seems to be code can be a comment.
    /// A letter too many shows; a line moved into a comment is easily missed.
    private func mayMisread(before offset: Int) -> Bool {
        guard syntax == .javaScript || syntax == .html else { return false }
        return (lineStart(of: offset)..<offset).contains { at in
            guard holds("/", at: at) else { return false }
            return !(quote(at: at).map { Self.isQuoteMark(units[$0.range.lowerBound]) } ?? false)
        }
    }

    /// A closing bracket on a line with nothing else, when the one put in for
    /// it waits on the line below: the line goes and the caret passes that one.
    private func passingLine(with character: UInt16, at caret: Int, _ added: AddedPairs) -> TypingEdit? {
        let start = lineStart(of: caret)
        let blank = pastBlanks(start)
        guard let pair = added.innermost, !pair.isTag, units[pair.close.lowerBound] == character,
              caret <= blank, isLineEnd(blank), quote(at: caret) == nil, let below = lineBelow(caret, begunBy: pair),
              closes(pair, at: caret) else { return nil }
        return TypingEdit(start..<below, [], caret: pair.close.upperBound - (below - start))
    }

    /// A closing bracket at the end of a line that holds something, when the
    /// one put in for it waits on the line below: that one comes up here.
    private func raisingCloser(_ character: UInt16, to caret: Int, _ added: AddedPairs) -> TypingEdit? {
        guard let pair = added.innermost, !pair.isTag, units[pair.close.lowerBound] == character,
              pastBlanks(lineStart(of: caret)) < caret, isLineEnd(caret), quote(at: caret) == nil, lineBelow(caret, begunBy: pair) != nil,
              closes(pair, at: caret) else { return nil }
        return TypingEdit(caret..<pair.close.upperBound, [character], caret: caret + 1)
    }

    /// A closing bracket on a line with nothing else goes to the indentation of the line that opened it.
    private func closingLine(with character: UInt16, at caret: Int) -> TypingEdit? {
        let start = lineStart(of: caret)
        let blank = pastBlanks(start)
        guard caret <= blank, isLineEnd(blank), quote(at: caret) == nil, let code = code(around: caret),
              let opener = pairBrackets(in: code.lowerBound..<caret).open.last(where: { Self.closer(of: units[$0]) == character }) else { return nil }
        let indentation = units[indentation(at: opener)]
        guard indentation != units[start..<caret] else { return nil }
        return TypingEdit(start..<caret, indentation + [character], caret: start + indentation.count + 1)
    }

    // MARK: Tags

    /// ">" that ends an opening tag brings the closing one.
    private func closingTag(at caret: Int, among tags: [Tag], _ added: AddedPairs) -> TypingEdit? {
        guard let tag = openingTag(at: caret, among: tags), caret > tag.name.lowerBound, quote(at: caret) == nil,
              !holds("/", at: caret - 1), !holds(">", at: caret) else { return nil }
        let name = tag.name.clamped(to: tag.name.lowerBound..<caret)
        guard !isVoid(name) else { return nil }
        // One put in for a tag around this one is not this one's.
        let isOuters = added.innermost.map { $0.isTag && $0.close.lowerBound == caret } ?? false
        let isClosed = tags.contains { $0.start == caret && !$0.opens && $0.end != nil && isSameName($0.name, name) }
        guard isOuters || !isClosed else { return nil }
        let closing = [Self.unit("<"), Self.unit("/")] + units[name] + [Self.unit(">")]
        return TypingEdit(caret..<caret, [Self.unit(">")] + closing, caret: caret + 1,
                          added: .init(open: caret, close: (caret + 1)..<(caret + 1 + closing.count)))
    }

    /// ">" that ends a closing tag typed out in front of the one put in for
    /// it, or alone on the line above that: the typed one takes its place.
    /// Until this key the typed tag is plain text, so it can be corrected or
    /// composed like any other, and may turn out to be another tag's.
    private func finishingTypedTag(at caret: Int, among tags: [Tag], _ added: AddedPairs) -> TypingEdit? {
        guard let pair = added.innermost, pair.isTag, let typed = tags.last(where: { $0.start < caret }), !typed.opens, typed.end == nil,
              typed.start > pair.open, typed.name.upperBound <= caret, units[typed.name.upperBound..<caret].allSatisfy(Self.isBlank),
              isSameName(typed.name, (pair.close.lowerBound + 2)..<(pair.close.upperBound - 1)), quote(at: caret) == nil,
              closes(pair, at: typed.start, among: tags) else { return nil }
        if caret == pair.close.lowerBound { return TypingEdit(caret..<pair.close.upperBound, [Self.unit(">")], caret: caret + 1) }
        let start = lineStart(of: caret)
        guard pastBlanks(start) == typed.start, isLineEnd(pastBlanks(caret)), let below = lineBelow(caret, begunBy: pair) else { return nil }
        let line = units[below..<pair.close.lowerBound] + units[typed.start..<caret] + [Self.unit(">")]
        return TypingEdit(start..<pair.close.upperBound, Array(line), caret: start + line.count)
    }

    /// "/" after "<" brings the name of the tag left open, and ">".
    private func finishingClosingTag(at caret: Int) -> TypingEdit? {
        guard holds("<", at: caret - 1), !holds("/", at: caret), !isTagRest(caret), quote(at: caret) == nil,
              let name = unclosedName(before: caret - 1) else { return nil }
        let end = caret + name.count + 2
        return TypingEdit(caret..<caret, [Self.unit("/")] + units[name] + [Self.unit(">")], caret: end, filled: (caret - 1)..<end)
    }

    /// ">" that ends the name typed out after "</" had brought it: the typed
    /// one takes its place. Until this key it is plain text, as it may be the
    /// beginning of what follows the tag.
    private func finishingFilledTag(at caret: Int, _ added: AddedPairs) -> TypingEdit? {
        guard let filled = added.filledTag, filled.typedEnd == caret else { return nil }
        let (name, typed) = ((filled.tag.lowerBound + 2)..<(filled.tag.upperBound - 1), filled.tag.upperBound..<caret)
        guard isSameName(name, typed) else { return nil }
        // The same name can be of another length: "한" is one unit or three.
        return TypingEdit(name.lowerBound..<caret, units[typed] + [Self.unit(">")], caret: name.lowerBound + typed.count + 1)
    }

    /// Whether a name and ">" follow, or ">" alone: with a "/" in front that is a closing tag already.
    private func isTagRest(_ offset: Int) -> Bool {
        guard units.indices.contains(offset), SyntaxSpans.startsTagName(units[offset]) else { return holds(">", at: offset) }
        var end = offset
        while end < units.count, SyntaxSpans.isTagName(units[end]) { end += 1 }
        while end < units.count, Self.isBlank(units[end]) || TextLines.isBreak(units[end]) { end += 1 }
        return holds(">", at: end)
    }

    // MARK: Line breaks

    /// Return over `selection`: the line's indentation goes on, and unless
    /// `isPlain` a bracket or tag it is pressed in opens up.
    public func breakingLine(over selection: Range<Int>, isPlain: Bool = false) -> TypingEdit {
        if !isPlain, let code = readingComments() { return code.breakingLine(over: selection) }
        let (caret, end) = (selection.lowerBound, selection.upperBound)
        let line = indentation(at: caret).clamped(to: 0..<caret)
        let below = lineBreak + units[line]
        let inside = below + step(beside: line)
        /// The caret's line one level in, and `closer` on the line below it.
        func opened(to end: Int, _ closer: [UInt16] = [], added: Int? = nil) -> TypingEdit {
            let middle = caret + inside.count
            let closing = middle + below.count
            let pair = added.map { AddedPairs.Pair(open: $0, close: closing..<(closing + 1)) }
            return TypingEdit(caret..<end, inside + below + closer, caret: middle, added: pair)
        }
        let plain = TypingEdit(selection, below, caret: caret + below.count)
        guard isRead, !isPlain else { return plain }
        if isBetweenTags(selection) { return opened(to: end) }
        guard let opener = units[line.upperBound..<caret].lastIndex(where: { !Self.isBlank($0) }), let closer = Self.closer(of: units[opener]),
              quote(at: opener + 1) == nil, let code = code(around: caret), code.contains(opener) else { return plain }
        let next = pastBlanks(end)
        if next < code.upperBound, units[next] == closer { return opened(to: next) }
        if selection.isEmpty, isLineEnd(next), lacksCloser(opener, in: code) { return opened(to: next, [closer], added: opener) }
        return TypingEdit(selection, inside, caret: caret + inside.count)
    }

    private func isBetweenTags(_ selection: Range<Int>) -> Bool {
        guard holds(">", at: selection.lowerBound - 1), holds("<", at: selection.upperBound) else { return false }
        let tags = tags()
        guard let index = tags.firstIndex(where: { $0.end == selection.lowerBound - 1 }), tags[index].opens,
              let closing = tags[index...].first(where: { $0.start >= selection.upperBound }) else { return false }
        return closing.start == selection.upperBound && !closing.opens && isSameName(tags[index].name, closing.name)
    }

    // MARK: Deleting and indenting

    /// Backspace between the halves of an empty pair takes both.
    public func deletingBackward(over selection: Range<Int>, _ added: AddedPairs) -> TypingEdit? {
        guard isRead, syntax != .text, syntax != .form, selection.isEmpty, let pair = added.innermost, !pair.isTag,
              pair.close.lowerBound == selection.lowerBound, pair.open + 1 == pair.close.lowerBound else { return nil }
        return TypingEdit(pair.open..<pair.close.upperBound, [], caret: pair.open)
    }

    public enum LineShift: Sendable { case inward, outward }

    /// The lines `selection` touches, one level in or out; nil when that changes none.
    public func shiftingLines(over selection: Range<Int>, _ shift: LineShift) -> TypingEdit? {
        let first = TextLines.line(at: selection.lowerBound, starts: lines)
        var last = TextLines.line(at: selection.upperBound, starts: lines)
        // A selection that ends where a line begins holds nothing of it.
        if last > first, lines[last] == selection.upperBound { last -= 1 }
        let step = step(beside: indentation(at: selection.lowerBound))
        let end = last + 1 < lines.count ? lines[last + 1] : units.count
        var shifted: [UInt16] = []
        var (from, to) = (selection.lowerBound, selection.upperBound)
        var changes: [TypingEdit.Change] = []
        for number in first...last {
            let start = lines[number]
            var kept = start
            switch shift {
            case .inward where first < last && isLineEnd(start): break
            case .inward:
                shifted += step
                changes.append(.init(range: start..<start, count: step.count))
                if start < selection.lowerBound || (start == selection.lowerBound && selection.isEmpty) { from += step.count }
                if start < selection.upperBound || selection.isEmpty { to += step.count }
            case .outward:
                kept += holds("\t", at: start) ? 1 : units[start...].prefix(2).prefix { $0 == 0x20 }.count
                if kept > start { changes.append(.init(range: start..<kept, count: 0)) }
                from -= (start..<kept).clamped(to: start..<max(start, selection.lowerBound)).count
                to -= (start..<kept).clamped(to: start..<max(start, selection.upperBound)).count
            }
            shifted += units[kept..<(number < last ? lines[number + 1] : end)]
        }
        guard !changes.isEmpty else { return nil }
        return TypingEdit(lines[first]..<end, shifted, selection: from..<to, changes: changes)
    }
}

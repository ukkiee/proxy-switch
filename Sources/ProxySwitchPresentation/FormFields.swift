import Foundation
import ProxySwitchCore

/// One name and value of an application/x-www-form-urlencoded body, read as
/// the URL Standard reads it. What was not edited is written back as it was
/// spelled, so an edit changes only its own row.
public struct BodyField: Equatable, Identifiable, Sendable {
    /// Never given again in the same body: a field on its way out may still
    /// report what was typed in it, and that must not land in another row.
    public struct ID: Hashable, Sendable {
        let reading: Int
        let place: Int
    }

    public let id: ID
    public var name = ""
    public var value = ""
    /// How the text it was read from spells it; nil for a row added here.
    private let spelling: Spelling?

    private struct Spelling: Equatable, Sendable {
        let name: String
        let value: String
        let hasEquals: Bool
        let readName: String
        let readValue: String
    }

    init(id: ID) {
        self.id = id
        spelling = nil
    }

    /// `piece`: the bytes between two "&", split at its first "=".
    init(id: ID, piece: ArraySlice<UInt8>) {
        self.id = id
        let equals = piece.firstIndex(of: UInt8(ascii: "="))
        let (first, second) = (piece[..<(equals ?? piece.endIndex)], piece[(equals.map { $0 + 1 } ?? piece.endIndex)...])
        let read = Spelling(name: String(decoding: first, as: UTF8.self), value: String(decoding: second, as: UTF8.self), hasEquals: equals != nil,
                            readName: Self.decoded(first), readValue: Self.decoded(second))
        spelling = read
        name = read.readName
        value = read.readValue
    }

    /// Nothing typed: a new row, or one emptied. The text has nothing for it.
    var isBlank: Bool { written == nil }

    /// The row's piece of the text; nil for a blank one.
    var written: String? {
        let keptName = spelling.flatMap { $0.readName == name ? $0.name : nil }
        let keepsValue = spelling.map { $0.readValue == value } ?? false
        if name.isEmpty, value.isEmpty, keptName == nil || !keepsValue { return nil }
        let first = keptName ?? Self.encoded(name)
        guard keepsValue, let spelling else { return first + "=" + Self.encoded(value) }
        if spelling.hasEquals { return first + "=" + spelling.value }
        // "flag" without a "=" stays so; an emptied name needs the "=" to be a field at all.
        return first.isEmpty ? "=" : first
    }

    private static func decoded(_ bytes: ArraySlice<UInt8>) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var index = bytes.startIndex
        while index < bytes.endIndex {
            if bytes[index] == UInt8(ascii: "+") {
                out.append(0x20)
            } else if bytes[index] == UInt8(ascii: "%"), index + 2 < bytes.endIndex, let high = hex(bytes[index + 1]), let low = hex(bytes[index + 2]) {
                out.append(high << 4 | low)
                index += 2
            } else {
                out.append(bytes[index])
            }
            index += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func encoded(_ text: String) -> String {
        var out = ""
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "*"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"):
                out.unicodeScalars.append(Unicode.Scalar(byte))
            case 0x20: out += "+"
            default:
                let digits = String(byte, radix: 16, uppercase: true)
                out += digits.count == 1 ? "%0" + digits : "%" + digits
            }
        }
        return out
    }

    private static func hex(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
        default: nil
        }
    }
}

/// A run of the text between two "&".
enum FieldPiece: Equatable, Sendable {
    /// Nothing between them: no field, kept so the text around it stays as it is.
    case gap
    case field(BodyField)

    var field: BodyField? { if case .field(let field) = self { field } else { nil } }
}

extension RewriteBody {
    /// The pieces last made, or the text read; the text decides alone what they are.
    private var pieces: [FieldPiece] {
        if let fieldPieces { return fieldPieces }
        guard !text.isEmpty else { return [] }
        // By bytes: as Characters, "&" and a combining mark after it are one.
        return Array(text.utf8).split(separator: UInt8(ascii: "&"), omittingEmptySubsequences: false).enumerated().map { place, piece in
            piece.isEmpty ? .gap : .field(BodyField(id: BodyField.ID(reading: reading, place: place), piece: piece))
        }
    }

    /// The text read as urlencoded fields, in order, a name given twice
    /// included. Rows not filled in yet are here but not in the text. Reads
    /// the whole text while no row was edited: once for a screen, not once a row.
    public var fields: [BodyField] { pieces.compactMap(\.field) }

    /// Every row is two text fields, and the screen makes them all when it
    /// opens; more than this many hold it up noticeably.
    public static let fieldLimit = 50

    /// Few enough fields, in a short enough text, to edit as rows. Counted
    /// without reading them.
    public var fitsFields: Bool {
        guard bytes <= BodyReading.limit else { return false }
        var count = 0
        var last = UInt8(ascii: "&")
        for byte in text.utf8 {
            if byte != UInt8(ascii: "&"), last == UInt8(ascii: "&") { count += 1 }
            last = byte
        }
        return count <= Self.fieldLimit
    }

    /// Whether `fields` are `other`'s, an earlier state of this body. Quick
    /// while nothing changed, since the two then share their text.
    public func hasSameFields(as other: RewriteBody) -> Bool {
        reading == other.reading && edits == other.edits && text.sameBytes(as: other.text)
    }

    /// Writes the pieces back: each untouched one as it was spelled, and the
    /// gaps, so the text changes only where a row did.
    private mutating func set(_ pieces: [FieldPiece]) {
        let written = pieces.compactMap { piece in
            switch piece {
            case .gap: ""
            case .field(let field): field.written
            }
        }.joined(separator: "&")
        if !written.sameBytes(as: text) { text = written }
        // After the text, which forgets the pieces of the one before it.
        fieldPieces = pieces == [.gap] ? [] : pieces
        edits += 1
    }

    /// Writes `field` over the one with its id; one that is gone stays gone.
    public mutating func update(_ field: BodyField) {
        var pieces = pieces
        guard let index = pieces.firstIndex(where: { $0.field?.id == field.id }), pieces[index] != .field(field) else { return }
        pieces[index] = .field(field)
        set(pieces)
    }

    /// A blank row at the end, or the blank one already there; its id.
    public mutating func addField() -> BodyField.ID {
        let pieces = pieces
        if let blank = pieces.lazy.compactMap(\.field).first(where: \.isBlank) { return blank.id }
        reading += 1
        let row = BodyField(id: BodyField.ID(reading: reading, place: 0))
        set(pieces + [.field(row)])
        return row.id
    }

    /// Takes the row out with one "&" beside it, so the pieces and gaps
    /// around it stay as they were.
    public mutating func removeField(_ id: BodyField.ID) {
        set(pieces.filter { $0.field?.id != id })
    }
}

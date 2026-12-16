import Foundation
import ProxySwitchCore

/// Markup that can go into a page as it is. Text gets in only escaped: a
/// `String` interpolated into an `HTML` literal is escaped, an `HTML` is
/// kept, and the only raw markup is a literal written in this module. There
/// is no initializer from a `String`, so a value that skipped escaping does
/// not compile.
struct HTML: Equatable, Sendable, ExpressibleByStringInterpolation {
    fileprivate let markup: String

    fileprivate init(markup: String) {
        self.markup = markup
    }

    init(stringLiteral value: StaticString) {
        markup = value.description
    }

    init(stringInterpolation: Interpolation) {
        markup = stringInterpolation.markup
    }

    /// What goes on the wire.
    var rendered: String { markup }

    static let empty = HTML(markup: "")

    /// `text` escaped, with nothing around it.
    static func text(_ text: String) -> HTML {
        HTML(markup: escape(text))
    }

    static func joined(_ parts: [HTML], separator: HTML = .empty) -> HTML {
        HTML(markup: parts.map(\.markup).joined(separator: separator.markup))
    }

    /// The five characters that can end text or an attribute value.
    static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(character)
            }
        }
        return out
    }

    struct Interpolation: StringInterpolationProtocol {
        fileprivate var markup = ""

        init(literalCapacity: Int, interpolationCount: Int) {
            markup.reserveCapacity(literalCapacity + interpolationCount * 16)
        }

        mutating func appendLiteral(_ literal: StaticString) {
            markup += literal.description
        }

        mutating func appendInterpolation(_ text: String) {
            markup += HTML.escape(text)
        }

        mutating func appendInterpolation(_ html: HTML) {
            markup += html.markup
        }

        mutating func appendInterpolation(_ number: Int) {
            markup += String(number)
        }

        mutating func appendInterpolation(_ parts: [HTML]) {
            for part in parts { markup += part.markup }
        }
    }
}

extension Language {
    /// One piece of markup, Korean first, like `text(_:_:)`.
    func html(_ korean: HTML, _ english: HTML) -> HTML {
        switch self {
        case .korean: korean
        case .english: english
        }
    }
}

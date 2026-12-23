import AppKit
import ProxySwitchCore
import ProxySwitchPresentation

/// The body editor's colours, one pair per kind of text: on a dark panel and
/// on a light one. Colour only groups what is read; nothing is said by it
/// alone. Each keeps a contrast of 4.5:1 on the editor's ground (the tests check).
public enum SyntaxColors {
    public struct Pair: Sendable {
        public let onDark: SRGB
        public let onLight: SRGB

        var color: NSColor {
            NSColor(name: nil) { appearance in
                let one = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? onDark : onLight
                return NSColor(srgbRed: one.red, green: one.green, blue: one.blue, alpha: 1)
            }
        }
    }

    public static func pair(_ kind: SyntaxSpan.Kind) -> Pair {
        switch kind {
        case .name: Pair(onDark: SRGB(hex: 0x8CC8FF), onLight: SRGB(hex: 0x0B4F9E))
        case .string: Pair(onDark: SRGB(hex: 0xA5D6A0), onLight: SRGB(hex: 0x1F6329))
        case .number: Pair(onDark: SRGB(hex: 0xF0B877), onLight: SRGB(hex: 0x8A4300))
        case .keyword: Pair(onDark: SRGB(hex: 0xF29BC8), onLight: SRGB(hex: 0x9B1C64))
        case .tag: Pair(onDark: SRGB(hex: 0xC4B5FF), onLight: SRGB(hex: 0x5B36B8))
        case .comment: Pair(onDark: SRGB(hex: 0xA9ACB4), onLight: SRGB(hex: 0x595C64))
        case .variable: Pair(onDark: SRGB(hex: 0x7FDBCA), onLight: SRGB(hex: 0x00605A))
        case .directive: Pair(onDark: SRGB(hex: 0xC4B5FF), onLight: SRGB(hex: 0x5B36B8))
        case .punctuation: Pair(onDark: SRGB(hex: 0xBFC3CC), onLight: SRGB(hex: 0x4A4E57))
        }
    }

    public static let lineNumber = Pair(onDark: SRGB(hex: 0xA0A3AB), onLight: SRGB(hex: 0x5E616A))
    /// The number of a line that cannot be read, beside its warning sign.
    public static let problemLine = Pair(onDark: SRGB(hex: 0xFFB45E), onLight: SRGB(hex: 0x8F4000))

    static let colors: [SyntaxSpan.Kind: NSColor] = Dictionary(uniqueKeysWithValues: SyntaxSpan.Kind.allCases.map { ($0, pair($0).color) })
    static let lineNumberColor = lineNumber.color
    static let problemLineColor = problemLine.color
}

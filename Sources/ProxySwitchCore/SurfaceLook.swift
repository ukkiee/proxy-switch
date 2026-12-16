import Foundation

/// The measures and colours the app's panel and the engine's pages share.
/// The UI and the engine both read them here, since the engine cannot import
/// the UI. scripts/make-icon.swift keeps its own copy of the brand colours
/// (a script cannot import a target); a Core test holds the two together.
public enum SurfaceLook {
    public static let padding = 16
    /// The panel's own corners, and the card a page sits on.
    public static let cornerRadius = 20
    /// Boxes inside the panel or a page: fields, notices, the QR code.
    public static let innerCornerRadius = 8

    /// The brand colour on light surfaces: deeper, so text on it and links
    /// in it stay readable.
    public static let brandOnLight = SRGB(red: 0.36, green: 0.27, blue: 0.80)
    /// The brand colour on dark surfaces: lighter.
    public static let brandOnDark = SRGB(red: 0.52, green: 0.44, blue: 0.96)

    /// The panel's surface when glass is not drawn, as a white level.
    public static let surfaceWhiteLight = 0.97
    public static let surfaceWhiteDark = 0.12
}

/// An opaque sRGB colour, each part from 0 to 1.
public struct SRGB: Equatable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public init(white: Double) {
        self.init(red: white, green: white, blue: white)
    }

    /// From a 24-bit 0xRRGGBB value.
    public init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    /// `#RRGGBB`, each part rounded to the nearest of 256 steps.
    public var hex: String {
        let parts = [red, green, blue].map { Int(($0 * 255).rounded()).clamped(to: 0...255) }
        return "#" + parts.map { part in
            let digits = String(part, radix: 16, uppercase: true)
            return digits.count == 1 ? "0" + digits : digits
        }.joined()
    }

    /// This colour moved toward `other` by `amount` (0 keeps it, 1 is `other`).
    public func mixed(with other: SRGB, _ amount: Double) -> SRGB {
        SRGB(red: red + (other.red - red) * amount, green: green + (other.green - green) * amount, blue: blue + (other.blue - blue) * amount)
    }

    /// WCAG 2 relative luminance, from the colour as written in #RRGGBB.
    public var luminance: Double {
        func linear(_ part: Double) -> Double {
            let rounded = (part * 255).rounded() / 255
            return rounded <= 0.04045 ? rounded / 12.92 : pow((rounded + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG 2 contrast ratio between two colours, 1 to 21.
    public func contrast(with other: SRGB) -> Double {
        let (light, dark) = luminance > other.luminance ? (luminance, other.luminance) : (other.luminance, luminance)
        return (light + 0.05) / (dark + 0.05)
    }
}

private extension Int {
    func clamped(to range: ClosedRange<Int>) -> Int { Swift.min(Swift.max(self, range.lowerBound), range.upperBound) }
}

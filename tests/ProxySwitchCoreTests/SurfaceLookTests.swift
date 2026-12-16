import Foundation
import ProxySwitchCore
import Testing

@Suite struct SurfaceLookTests {
    /// scripts/make-icon.swift cannot import Core and keeps the brand
    /// colours as its `Palette`: the icon's top is the colour on dark, its
    /// bottom the colour on light.
    @Test func theIconScriptsPaletteIsTheBrandColour() throws {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/make-icon.swift")
        let text = try String(contentsOf: script, encoding: .utf8)
        func palette(_ name: String) throws -> [Double] {
            let line = try #require(text.split(separator: "\n").first { $0.contains("static let \(name): [CGFloat] = [") })
            let inside = try #require(line.split(separator: "[").last?.split(separator: "]").first)
            return inside.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        }
        let dark = SurfaceLook.brandOnDark
        let light = SurfaceLook.brandOnLight
        #expect(try palette("top") == [dark.red, dark.green, dark.blue, 1])
        #expect(try palette("bottom") == [light.red, light.green, light.blue, 1])
    }

    @Test func hexAndContrastFollowWCAG() {
        #expect(SRGB(red: 0.36, green: 0.27, blue: 0.80).hex == "#5C45CC")
        #expect(SRGB(white: 0.12).hex == "#1F1F1F")
        #expect(SRGB(hex: 0x123456).hex == "#123456")
        #expect(abs(SRGB(white: 0).contrast(with: SRGB(white: 1)) - 21) < 0.001)
        // #888 on white, the old error page's app line.
        #expect(abs(SRGB(hex: 0x888888).contrast(with: SRGB(white: 1)) - 3.54) < 0.01)
    }
}

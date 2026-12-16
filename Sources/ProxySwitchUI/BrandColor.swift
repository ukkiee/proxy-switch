import AppKit
import ProxySwitchCore
import SwiftUI

/// The app's one colour (the app icon's, `SurfaceLook` in Core): lighter on
/// a dark menu bar or panel, deeper on a light one. The menu-bar and header
/// icons draw the on state in it, and the panel's switches, main buttons and
/// focused fields take it as tint.
public enum BrandColor {
    public static let nsColor = NSColor(name: "ProxySwitchBrand") { appearance in
        let colour = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? SurfaceLook.brandOnDark : SurfaceLook.brandOnLight
        return NSColor(srgbRed: colour.red, green: colour.green, blue: colour.blue, alpha: 1)
    }

    public static let color = Color(nsColor: nsColor)
}

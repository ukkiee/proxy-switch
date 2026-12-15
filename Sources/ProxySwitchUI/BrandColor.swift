import AppKit
import SwiftUI

/// The app's one colour (the app icon's, `Palette` in
/// scripts/make-icon.swift): lighter on a dark menu bar or panel, deeper on
/// a light one. The menu-bar and header icons draw the on state in it, and
/// the panel's switches, main buttons and focused fields take it as tint.
public enum BrandColor {
    public static let nsColor = NSColor(name: "ProxySwitchBrand") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.52, green: 0.44, blue: 0.96, alpha: 1)
            : NSColor(srgbRed: 0.36, green: 0.27, blue: 0.80, alpha: 1)
    }

    public static let color = Color(nsColor: nsColor)
}

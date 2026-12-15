import AppKit
import ProxySwitchPresentation

/// The menu-bar icon's image for one look, shared by the app and render-states.
public enum MenuBarIcon {
    public static let pointSize: CGFloat = 15
    /// The off state's dimming, as the button's alpha.
    public static let dimmedAlpha: CGFloat = 0.5

    @MainActor
    public static func image(_ look: IconLook) -> NSImage? {
        let base = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        let configuration: NSImage.SymbolConfiguration
        switch look.tint {
        case .menuBar: configuration = base
        // A filled symbol in one colour loses its inner mark: white on the brand colour.
        case .brand: configuration = base.applying(NSImage.SymbolConfiguration(paletteColors: [.white, BrandColor.nsColor]))
        case .orange: configuration = base.applying(NSImage.SymbolConfiguration(paletteColors: [.white, .systemOrange]))
        }
        let image = NSImage(systemSymbolName: look.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        // A template follows the menu bar's colour; a coloured state keeps its own.
        image?.isTemplate = look.tint == .menuBar
        return image
    }
}

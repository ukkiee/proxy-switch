import AppKit
import ProxySwitchPresentation

/// The menu-bar icon's image for one look, shared by the app and render-states.
public enum MenuBarIcon {
    public static let pointSize: CGFloat = 15
    /// The off state's dimming, as the button's alpha.
    public static let dimmedAlpha: CGFloat = 0.5
    /// The update badge in the icon's lower right corner.
    static let badgeSymbol = "arrow.up.circle.fill"
    static let badgePointSize: CGFloat = 8
    /// The clear ring cut around the badge, so it reads apart from the icon
    /// in one colour, as a template must be.
    static let badgeGap: CGFloat = 1.25

    /// `updateBadge` adds the badge inside the icon's own size: the menu-bar
    /// item keeps its width either way.
    @MainActor
    public static func image(_ look: IconLook, updateBadge: Bool) -> NSImage? {
        let palette: [NSColor]? = switch look.tint {
        case .menuBar: nil
        // A filled symbol in one colour loses its inner mark: white on the brand colour.
        case .brand: [.white, BrandColor.nsColor]
        case .orange: [.white, .systemOrange]
        }
        guard let icon = symbol(look.symbol, pointSize: pointSize, weight: .medium, palette: palette) else { return nil }
        // A template follows the menu bar's colour; a coloured state keeps its own.
        let template = look.tint == .menuBar
        guard updateBadge else {
            icon.isTemplate = template
            return icon
        }
        guard let badge = symbol(badgeSymbol, pointSize: badgePointSize, weight: .bold, palette: palette) else { return nil }
        let size = icon.size
        let image = NSImage(size: size, flipped: false) { rect in
            icon.draw(in: rect)
            let badgeRect = NSRect(x: rect.maxX - badge.size.width, y: rect.minY, width: badge.size.width, height: badge.size.height)
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            NSBezierPath(ovalIn: badgeRect.insetBy(dx: -badgeGap, dy: -badgeGap)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            badge.draw(in: badgeRect)
            return true
        }
        image.alignmentRect = icon.alignmentRect
        image.isTemplate = template
        return image
    }

    @MainActor
    private static func symbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight, palette: [NSColor]?) -> NSImage? {
        var configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        if let palette { configuration = configuration.applying(NSImage.SymbolConfiguration(paletteColors: palette)) }
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
    }
}

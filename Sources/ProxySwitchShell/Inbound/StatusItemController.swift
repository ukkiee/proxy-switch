import AppKit
import ProxySwitchPresentation
import ProxySwitchUI

/// Draws the menu-bar icon from `IconLooks`. Left click opens the panel,
/// right click (or control-click) the quick menu.
@MainActor
final class StatusItemController: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var pulse: Timer?
    private var shown: IconState?
    /// The look and badge the button's image was last drawn for.
    private var drawn: (look: IconLook, badge: Bool)?
    var onLeftClick: ((NSStatusBarButton) -> Void)?
    var menu: (() -> NSMenu)?

    private static let pulseInterval: TimeInterval = 0.6
    /// The digits sit a little above the icon's middle without it.
    private static let titleBaselineOffset: CGFloat = -1
    private static let pulseLowAlpha: CGFloat = 0.35

    override init() {
        super.init()
        item.button?.target = self
        item.button?.action = #selector(clicked(_:))
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.imagePosition = .imageLeading
    }

    var button: NSStatusBarButton? { item.button }
    var window: NSWindow? { item.button?.window }

    func render(state: IconState, updateAvailable: Bool, title: String?) {
        guard let button = item.button else { return }
        let look = IconLooks.look(state)
        if drawn?.look != look || drawn?.badge != updateAvailable {
            drawn = (look, updateAvailable)
            button.image = MenuBarIcon.image(look, updateBadge: updateAvailable)
        }
        button.attributedTitle = NSAttributedString(string: title ?? "", attributes: [
            .font: NSFont.menuBarFont(ofSize: 0),
            .baselineOffset: Self.titleBaselineOffset,
        ])
        button.setAccessibilityLabel(IconLooks.accessibilityLabel(state, updateAvailable: updateAvailable))
        guard state != shown else { return }
        shown = state
        pulse?.invalidate()
        pulse = nil
        button.alphaValue = look.dimmed ? MenuBarIcon.dimmedAlpha : 1
        if look.animates, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            var low = false
            pulse = Timer.scheduledTimer(withTimeInterval: Self.pulseInterval, repeats: true) { [weak button] _ in
                MainActor.assumeIsolated {
                    low.toggle()
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = Self.pulseInterval
                        button?.animator().alphaValue = low ? Self.pulseLowAlpha : 1
                    }
                }
            }
        }
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true, let menu = menu?() {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
            return
        }
        onLeftClick?(sender)
    }
}

import CoreGraphics
import Foundation

/// Which clicks close the panel and what the menu-bar item's click does.
///
/// One press on the item reaches the app twice: its mouse-down through the
/// event monitors, its mouse-up as the item's action. The local monitor can
/// skip the item's window, but the item can also be drawn outside this
/// process or on another screen's menu bar, and then its mouse-down reaches
/// the global monitor as a click elsewhere. So a mouse-down that closed the
/// panel is remembered, and the item's action for that same press (a
/// mouse-down and its mouse-up share Quartz's mouse event number) leaves the
/// panel closed instead of opening it again. An action with no mouse press
/// behind it (VoiceOver, keyboard) toggles as usual.
///
/// A mouse-down that lands on the item's place on screen never closes the
/// panel, whichever monitor saw it: the action closes it. And a click whose
/// action carries no mouse event number counts as the press that closed the
/// panel when it comes within `grace` of that close.
public struct PanelPress: Equatable, Sendable {
    /// How long after a mouse-down closed the panel an unnumbered click on
    /// the item is still taken for that same press.
    public static let grace: Double = 1

    private var closer: Int64?
    private var closedAt: Double?

    public init() {}

    public enum ItemAction: Equatable, Sendable {
        case open
        case close
        /// The press already closed the panel on its mouse-down.
        case none
    }

    /// Where a mouse-down landed, as the monitor that saw it can tell.
    public enum Place: Equatable, Sendable {
        case inPanel
        /// The item's own window: its action on mouse-up toggles.
        case onItem
        case elsewhere
    }

    /// The window a mouse-down reached.
    public enum Target: Equatable, Sendable {
        /// The panel's window, at a point in its coordinates (origin at the
        /// bottom left, as AppKit gives them).
        case panelWindow(CGPoint)
        case itemWindow
        case otherWindow
        /// No window of this process, at a point on screen: another app's
        /// click, or the item's own when the system draws it.
        case screen(CGPoint)
    }

    /// The panel's window can be taller than the surface it shows, which hangs
    /// from its top edge; below the surface the window is see-through and a
    /// press there is outside the panel. `surfaceHeight` nil: not measured
    /// yet, so the whole window counts.
    public static func surface(windowSize: CGSize, surfaceHeight: CGFloat?) -> CGRect {
        let height = min(surfaceHeight ?? windowSize.height, windowSize.height)
        return CGRect(x: 0, y: windowSize.height - height, width: windowSize.width, height: height)
    }

    /// `item`: the item's frame on screen, nil when not known.
    public static func place(_ target: Target, surface: CGRect, item: CGRect?) -> Place {
        switch target {
        case .panelWindow(let point): surface.contains(point) ? .inPanel : .elsewhere
        case .itemWindow: .onItem
        case .otherWindow: .elsewhere
        // The menu bar sends the item its clicks from the strips above and below it too.
        case .screen(let point): item?.insetBy(dx: 0, dy: -(item?.height ?? 0)).contains(point) == true ? .onItem : .elsewhere
        }
    }

    /// A mouse-down while the panel is open: whether it closes the panel.
    /// `held`: a dialog the panel opened is up and takes clicks of its own.
    public static func closes(_ place: Place, held: Bool) -> Bool {
        !held && place == .elsewhere
    }

    /// A mouse-down closed the panel at `time` (seconds, any steady
    /// clock); `press` is its mouse event number.
    public mutating func closed(by press: Int64?, at time: Double) {
        closer = Self.known(press)
        closedAt = time
    }

    /// The item's action, for the press behind it. `isClick`: a mouse
    /// click sent it, numbered or not.
    public mutating func itemAction(press: Int64?, isClick: Bool, at now: Double, panelOpen: Bool) -> ItemAction {
        let closedByThisPress: Bool
        if let press = Self.known(press), closer != nil {
            closedByThisPress = press == closer
        } else {
            closedByThisPress = isClick && (closedAt.map { now - $0 <= Self.grace } ?? false)
        }
        closer = nil
        closedAt = nil
        if closedByThisPress { return .none }
        return panelOpen ? .close : .open
    }

    /// Quartz numbers mouse presses from 1; 0 or less is no press.
    private static func known(_ press: Int64?) -> Int64? {
        guard let press, press > 0 else { return nil }
        return press
    }
}

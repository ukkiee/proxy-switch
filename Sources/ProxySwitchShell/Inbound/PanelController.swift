import AppKit
import ProxySwitchPresentation
import ProxySwitchUI
import SwiftUI

/// Borderless and non-activating: it takes keys (Esc, typing in a field)
/// without bringing the app forward, as a menu does.
final class ProxyPanel: NSPanel {
    var onEscape: () -> Void = {}

    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: style, backing: backing, defer: flag)
        // Another app stays active while the panel is used, and AppKit shows no tooltips then by default.
        allowsToolTipsWhenApplicationIsInactive = true
    }

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) { onEscape() }
}

/// Opens the panel under the menu-bar item and closes it on a click
/// elsewhere, Esc, or the item's click.
///
/// The surface hangs from the window's top edge and changes height inside
/// a view as tall as it may grow: the surface's cap (`PanelLook.maxHeight`)
/// or the room under the menu bar (`PanelRootView`). The see-through window
/// is as tall as the surface whenever the surface rests, so a picture of the
/// window shows the panel and nothing under it; while the surface eases
/// between two heights the window has the taller of them.
@MainActor
final class PanelController {
    private let store: PanelStore
    private var panel: ProxyPanel?
    private var monitors: [Any] = []
    private var held = false
    private var press = PanelPress()
    /// The height the surface is heading to; nil until it is first measured.
    private var surfaceHeight: CGFloat?
    private var hosting: NSView?
    /// The height the surface may grow to, as the last opening found it.
    private var cap = PanelLook.maxHeight
    /// Open and done fading in: only then does the surface ease between heights.
    private var settled = false
    private var shadowTimer: Timer?
    private(set) var isOpen = false
    /// The item's frame on screen, as the last opening found it.
    private var itemFrame: CGRect?
    var window: NSWindow? { panel }
    var onOpen: () -> Void = {}
    var onClose: () -> Void = {}
    var itemWindow: () -> NSWindow? = { nil }

    private static let escapeKey: UInt16 = 53
    /// Between the menu bar and the panel's top edge.
    private static let gap: CGFloat = 6
    private static let screenMargin: CGFloat = 8

    init(store: PanelStore) {
        self.store = store
    }

    /// The item's left click. A fading panel is already closed, so a click
    /// then opens it again.
    func toggle(from button: NSStatusBarButton) {
        let event = NSApp.currentEvent
        switch press.itemAction(press: Self.pressNumber(event), isClick: Self.isClick(event), at: Self.clock(), panelOpen: isOpen) {
        case .open: open(from: button)
        case .close: close()
        case .none: break
        }
    }

    /// `screen`: where to open, over a rule form left open
    /// (`PanelNavigation.jump`); nil is where the last closing left the
    /// panel (`PanelNavigation.panelClosed`).
    func open(from button: NSStatusBarButton, screen: PanelScreen? = nil) {
        guard !isOpen else {
            if let screen { store.jump(to: screen) }
            return
        }
        if let screen {
            // Out of sight, so no screen change plays while the panel fades in.
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { store.jump(to: screen) }
        }
        let panel = self.panel ?? makePanel()
        guard let buttonWindow = button.window else { return }
        let buttonFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        itemFrame = buttonFrame
        let visible = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame ?? buttonFrame
        let top = buttonFrame.minY - Self.gap
        let x = min(max(buttonFrame.midX - PanelLook.width / 2, visible.minX + Self.screenMargin),
                    visible.maxX - PanelLook.width - Self.screenMargin)
        let height = min(PanelLook.maxHeight, top - visible.minY - Self.screenMargin)
        let frame = NSRect(x: x, y: top - height, width: PanelLook.width, height: height)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        cap = height
        hosting?.frame = NSRect(x: 0, y: 0, width: frame.width, height: height)
        panel.alphaValue = 0
        panel.setFrame(reduceMotion ? frame : frame.offsetBy(dx: 0, dy: PanelLook.openDrop), display: false)
        panel.makeKeyAndOrderFront(nil)
        isOpen = true
        followShadow()
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = PanelLook.openDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            if !reduceMotion { panel.animator().setFrame(frame, display: true) }
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isOpen else { return }
                self.settled = true
                self.fitWindow()
            }
        })
        watch()
        onOpen()
    }

    func close() {
        guard isOpen, let panel else { return }
        isOpen = false
        settled = false
        stopWatching()
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = PanelLook.closeDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isOpen else { return }
                panel.orderOut(nil)
                self.shadowTimer?.invalidate()
                self.shadowTimer = nil
                self.onClose()
            }
        })
    }

    /// While a file dialog is up, a click in it must not close the panel.
    func holdOpen(_ hold: Bool) {
        held = hold
    }

    private func makePanel() -> ProxyPanel {
        let panel = ProxyPanel(contentRect: NSRect(x: 0, y: 0, width: PanelLook.width, height: PanelLook.maxHeight),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // macOS 26 draws a light rim along the shadow of a borderless window,
        // which shows as a border around the glass in dark mode (seen on 26.5
        // and 26.7; 27.0 draws none). The glass keeps its own edge without it.
        if #available(macOS 27, *) {
            panel.hasShadow = true
        } else {
            panel.hasShadow = false
        }
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.onEscape = { [weak self] in self?.close() }
        let root = PanelRootView(store: store, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                                 animatesHeight: { [weak self] in self?.settled ?? false },
                                 onSurfaceHeight: { [weak self] in self?.surfaceChanged($0) })
        // The controller sizes the window; the surface hangs from its top and
        // offers the window's height as its cap.
        let hosting = NSHostingView(rootView: root.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top))
        hosting.sizingOptions = []
        // Placed by `setWindowHeight`: it keeps the cap's height while the window around it changes.
        hosting.autoresizingMask = []
        let content = NSView(frame: NSRect(x: 0, y: 0, width: PanelLook.width, height: PanelLook.maxHeight))
        hosting.frame = content.bounds
        content.addSubview(hosting)
        panel.contentView = content
        self.hosting = hosting
        self.panel = panel
        return panel
    }

    private func surfaceChanged(_ height: CGFloat) {
        surfaceHeight = height
        // Room to grow into before the surface starts; a shorter surface is fitted once it rests.
        if settled, let panel, height > panel.frame.height { setWindowHeight(height) }
        followShadow()
    }

    private func fitWindow() {
        guard isOpen, settled, let surfaceHeight else { return }
        setWindowHeight(surfaceHeight)
    }

    /// The window's top edge stays; the hosting view hangs from it at the cap's height.
    private func setWindowHeight(_ wanted: CGFloat) {
        guard let panel, let hosting else { return }
        let height = min(wanted.rounded(.up), cap)
        var frame = panel.frame
        guard frame.height != height else { return }
        frame.origin.y = frame.maxY - height
        frame.size.height = height
        panel.setFrame(frame, display: true)
        hosting.frame = NSRect(x: 0, y: height - cap, width: frame.width, height: cap)
        panel.invalidateShadow()
    }

    /// AppKit draws the window's shadow from what the window showed when the
    /// shadow was last made, not as it changes. While the surface eases to a
    /// new height the shadow is remade every frame, so none is left under the
    /// see-through part.
    private func followShadow() {
        guard isOpen else { return }
        shadowTimer?.invalidate()
        let end = Date().addingTimeInterval(PanelLook.screenDuration + 0.05)
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.remakeShadow(until: end) }
        }
        RunLoop.main.add(timer, forMode: .common)
        shadowTimer = timer
    }

    private func remakeShadow(until end: Date) {
        panel?.invalidateShadow()
        guard Date() >= end else { return }
        shadowTimer?.invalidate()
        shadowTimer = nil
        fitWindow()
    }

    private func watch() {
        let kinds: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        // Another app's click, or the item's own when the system draws the
        // item outside this process (`PanelPress`).
        if let global = NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                // A global monitor's event has no window and carries screen coordinates.
                self.mouseDown(event, at: self.place(.screen(event.locationInWindow)))
            }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: kinds, handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.mouseDown(event, at: self.place(event))
            }
            return event
        }) {
            monitors.append(local)
        }
        if let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            // Esc in a text field goes to its editor, not the window: catch it here.
            let closes = MainActor.assumeIsolated { () -> Bool in
                guard let self, event.keyCode == Self.escapeKey, event.window === self.panel else { return false }
                self.close()
                return true
            }
            return closes ? nil : event
        }) {
            monitors.append(keys)
        }
    }

    private func place(_ event: NSEvent) -> PanelPress.Place {
        if let panel, event.window === panel { return place(.panelWindow(event.locationInWindow)) }
        return place(event.window === itemWindow() ? .itemWindow : .otherWindow)
    }

    private func place(_ target: PanelPress.Target) -> PanelPress.Place {
        let surface = PanelPress.surface(windowSize: panel?.frame.size ?? .zero, surfaceHeight: surfaceHeight)
        return PanelPress.place(target, surface: surface, item: itemFrame)
    }

    private func mouseDown(_ event: NSEvent, at place: PanelPress.Place) {
        guard isOpen, PanelPress.closes(place, held: held) else { return }
        close()
        press.closed(by: Self.pressNumber(event), at: Self.clock())
    }

    private static func clock() -> Double { ProcessInfo.processInfo.systemUptime }

    private static func isClick(_ event: NSEvent?) -> Bool {
        switch event?.type {
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp: true
        default: false
        }
    }

    /// The number a mouse-down and its mouse-up share; nil for an event that
    /// is not a mouse press (an action from VoiceOver or the keyboard).
    private static func pressNumber(_ event: NSEvent?) -> Int64? {
        switch event?.type {
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp:
            return event?.cgEvent?.getIntegerValueField(.mouseEventNumber)
        default:
            return nil
        }
    }

    private func stopWatching() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }
}

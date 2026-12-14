import AppKit
import ProxySwitchPresentation
import ProxySwitchUI
import SwiftUI

/// Borderless and non-activating: it takes keys (Esc, typing in a field)
/// without bringing the app forward, as a menu does.
final class ProxyPanel: NSPanel {
    var onEscape: () -> Void = {}

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) { onEscape() }
}

/// Opens the panel under the menu-bar item, top edge fixed while screens
/// change height, and closes it on a click elsewhere or Esc.
@MainActor
final class PanelController {
    private let store: PanelStore
    private var panel: ProxyPanel?
    private var monitors: [Any] = []
    private var contentHeight: CGFloat = 200
    private var anchorTop: CGFloat = 0
    private var anchorX: CGFloat = 0
    private var held = false
    private(set) var isOpen = false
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

    func toggle(from button: NSStatusBarButton) {
        if isOpen { close() } else { open(from: button) }
    }

    func open(from button: NSStatusBarButton, screen: PanelScreen = .main) {
        store.navigation.reset(to: screen)
        guard !isOpen else { return }
        let panel = self.panel ?? makePanel()
        guard let buttonWindow = button.window else { return }
        let buttonFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let visible = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame ?? buttonFrame
        anchorTop = buttonFrame.minY - Self.gap
        anchorX = min(max(buttonFrame.midX - PanelLook.width / 2, visible.minX + Self.screenMargin),
                      visible.maxX - PanelLook.width - Self.screenMargin)
        let frame = targetFrame()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = 0
        panel.setFrame(reduceMotion ? frame : frame.offsetBy(dx: 0, dy: PanelLook.openDrop), display: false)
        panel.makeKeyAndOrderFront(nil)
        isOpen = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = PanelLook.openDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            if !reduceMotion { panel.animator().setFrame(frame, display: true) }
        }
        watch()
        onOpen()
    }

    func close() {
        guard isOpen, let panel else { return }
        isOpen = false
        stopWatching()
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = PanelLook.closeDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isOpen else { return }
                panel.orderOut(nil)
                self.onClose()
            }
        })
    }

    /// While a file dialog is up, a click in it must not close the panel.
    func holdOpen(_ hold: Bool) {
        held = hold
    }

    private func targetFrame() -> NSRect {
        NSRect(x: anchorX, y: anchorTop - contentHeight, width: PanelLook.width, height: contentHeight)
    }

    private func heightChanged(_ height: CGFloat) {
        guard height > 0, abs(height - contentHeight) > 0.5 else { return }
        contentHeight = height
        if isOpen { panel?.setFrame(targetFrame(), display: true) }
    }

    private func makePanel() -> ProxyPanel {
        let panel = ProxyPanel(contentRect: NSRect(x: 0, y: 0, width: PanelLook.width, height: contentHeight),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.onEscape = { [weak self] in self?.close() }
        let root = PanelRootView(store: store, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) { [weak self] height in
            self?.heightChanged(height)
        }
        // The controller sizes the window; NSHostingView would centre a taller
        // root, so the root is pinned to the top.
        let hosting = NSHostingView(rootView: root.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top))
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        self.panel = panel
        return panel
    }

    private func watch() {
        let kinds: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.held else { return }
                self.close()
            }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: kinds, handler: { [weak self] event in
            MainActor.assumeIsolated {
                // The item's own click toggles through its action.
                guard let self, !self.held, event.window !== self.panel, event.window !== self.itemWindow() else { return }
                self.close()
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

    private func stopWatching() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }
}

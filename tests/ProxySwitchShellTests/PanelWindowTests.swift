import AppKit
import Testing
@testable import ProxySwitchShell

@MainActor @Suite struct PanelWindowTests {
    /// The panel takes the keys while another app stays active, and AppKit
    /// shows no tooltip in such a window unless it is told to.
    @Test func thePanelShowsTooltipsWhileTheAppIsInactive() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let panel = ProxyPanel(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        #expect(panel.allowsToolTipsWhenApplicationIsInactive)
    }
}

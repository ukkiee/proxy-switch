import CoreGraphics
import ProxySwitchPresentation
import Testing

@Suite struct PanelPressTests {
    @Test func theItemsClickTogglesTheOpenPanelClosedAndOpenAgain() {
        var press = PanelPress()
        #expect(press.itemAction(press: 7, isClick: true, at: 100.2, panelOpen: true) == .close)
        #expect(press.itemAction(press: 8, isClick: true, at: 100.2, panelOpen: false) == .open)
    }

    /// The item drawn outside this process: its mouse-down reaches the global
    /// monitor as a click elsewhere and closes the panel; the action on the
    /// same press's mouse-up must not open it again.
    @Test func aPressThatClosedThePanelOnItsMouseDownLeavesItClosed() {
        var press = PanelPress()
        #expect(PanelPress.closes(.elsewhere, held: false))
        press.closed(by: 12, at: 100)
        #expect(press.itemAction(press: 12, isClick: true, at: 100.2, panelOpen: false) == .none)
        // The next press is a click of its own.
        #expect(press.itemAction(press: 13, isClick: true, at: 100.2, panelOpen: false) == .open)
    }

    @Test func anActionWithoutAMousePressAlwaysToggles() {
        var press = PanelPress()
        press.closed(by: 0, at: 100)
        #expect(press.itemAction(press: 0, isClick: false, at: 100.2, panelOpen: false) == .open)
        press.closed(by: nil, at: 100)
        #expect(press.itemAction(press: nil, isClick: false, at: 100.2, panelOpen: true) == .close)
    }

    /// The window keeps the cap's height while the surface is shorter; the
    /// see-through part under the surface is outside the panel.
    @Test func aPressInThePanelWindowCountsOnlyOnTheSurface() {
        let window = CGSize(width: 380, height: 440)
        let surface = PanelPress.surface(windowSize: window, surfaceHeight: 200)
        // AppKit's window points count up from the bottom edge.
        #expect(PanelPress.place(.panelWindow(CGPoint(x: 100, y: 430)), surface: surface, item: nil) == .inPanel)
        #expect(PanelPress.place(.panelWindow(CGPoint(x: 100, y: 241)), surface: surface, item: nil) == .inPanel)
        #expect(PanelPress.place(.panelWindow(CGPoint(x: 100, y: 239)), surface: surface, item: nil) == .elsewhere)
        #expect(PanelPress.place(.panelWindow(CGPoint(x: 100, y: 10)), surface: surface, item: nil) == .elsewhere)
        #expect(PanelPress.place(.itemWindow, surface: surface, item: nil) == .onItem)
        #expect(PanelPress.place(.otherWindow, surface: surface, item: nil) == .elsewhere)
        let unmeasured = PanelPress.surface(windowSize: window, surfaceHeight: nil)
        #expect(PanelPress.place(.panelWindow(CGPoint(x: 100, y: 10)), surface: unmeasured, item: nil) == .inPanel)
    }

    @Test func clicksInThePanelOnTheItemOrWhileHeldDoNotClose() {
        #expect(!PanelPress.closes(.inPanel, held: false))
        #expect(!PanelPress.closes(.onItem, held: false))
        #expect(!PanelPress.closes(.elsewhere, held: true))
    }

    @Test func aPressOnTheItemsPlaceOnScreenIsLeftToItsAction() {
        let surface = PanelPress.surface(windowSize: CGSize(width: 380, height: 720), surfaceHeight: 300)
        let item = CGRect(x: 900, y: 1056, width: 30, height: 24)
        #expect(PanelPress.place(.screen(CGPoint(x: 915, y: 1068)), surface: surface, item: item) == .onItem)
        #expect(PanelPress.place(.screen(CGPoint(x: 915, y: 1079)), surface: surface, item: item) == .onItem)
        #expect(PanelPress.place(.screen(CGPoint(x: 940, y: 1068)), surface: surface, item: item) == .elsewhere)
        #expect(PanelPress.place(.screen(CGPoint(x: 915, y: 900)), surface: surface, item: item) == .elsewhere)
        #expect(PanelPress.place(.screen(CGPoint(x: 915, y: 1068)), surface: surface, item: nil) == .elsewhere)
        #expect(!PanelPress.closes(.onItem, held: false))
    }

    @Test func anUnnumberedClickSoonAfterAClosingPressDoesNotOpenAgain() {
        var press = PanelPress()
        press.closed(by: nil, at: 50)
        #expect(press.itemAction(press: nil, isClick: true, at: 50.3, panelOpen: false) == .none)
        press.closed(by: 9, at: 50)
        #expect(press.itemAction(press: nil, isClick: true, at: 50.3, panelOpen: false) == .none)
        press.closed(by: nil, at: 50)
        #expect(press.itemAction(press: nil, isClick: true, at: 52, panelOpen: false) == .open)
        press.closed(by: nil, at: 50)
        #expect(press.itemAction(press: nil, isClick: false, at: 50.3, panelOpen: false) == .open)
    }
}

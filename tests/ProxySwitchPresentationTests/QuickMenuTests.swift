import ProxySwitchApplication
import ProxySwitchPresentation
import Testing

@Suite struct QuickMenuTests {
    /// Without a version to compare the settings line is hidden, and so is the item that opens it to check.
    @Test(arguments: [false, true])
    func checkForUpdatesFollowsTheVersionLine(canCheck: Bool) {
        let items = QuickMenu.items(power: .off, canCheckForUpdates: canCheck)
        #expect(items.contains(.checkForUpdates) == canCheck)
    }
}

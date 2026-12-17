import ProxySwitchApplication

/// What the menu-bar icon's right-click menu holds, top to bottom.
public enum QuickMenuItem: Equatable, Sendable {
    /// `turnOn`: the item turns routing on; false while it is on or turning on.
    case power(turnOn: Bool)
    case autoOff
    case settings
    /// Opens settings and starts its version line's check there.
    case checkForUpdates
    case separator
    case quit
}

public enum QuickMenu {
    /// `canCheckForUpdates`: the app knows its own version, the condition
    /// settings' version line is shown on.
    public static func items(power: PowerState, canCheckForUpdates: Bool) -> [QuickMenuItem] {
        let on = power == .on || power == .turningOn
        var items: [QuickMenuItem] = [.power(turnOn: !on), .autoOff, .settings]
        if canCheckForUpdates { items.append(.checkForUpdates) }
        items += [.separator, .quit]
        return items
    }
}

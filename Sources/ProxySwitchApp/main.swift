import AppKit
import ProxySwitchApplication
import ProxySwitchShell

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate(background: CommandLine.arguments.contains(ControlConstants.backgroundLaunchArgument)) { AppAssembly.production() }
    app.delegate = delegate
    // Menu-bar only; Info.plist's LSUIElement says the same for the bundle.
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}

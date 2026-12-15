import AppKit
import ProxySwitchAdapters
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation

/// Everything the app reaches the world through. `production` is the real
/// one; a test tool builds its own.
public struct AppAssembly {
    public var paths: ControlPaths
    public var environment: ControllerEnvironment
    /// The pxs that makes the CA and that the CLI links point to.
    public var pxs: String
    /// Holds pxs and proxy-switch links, for the PATH line fallback.
    public var bundleBin: String
    public var trustReader: any TrustReader
    public var trustStore: any TrustStore
    /// Runs `pxs ca create`.
    public var commands: any CommandRunner
    public var links: any LinkFileSystem
    public var pathVariable: String
    public var defaults: UserDefaults

    public init(paths: ControlPaths, environment: ControllerEnvironment, pxs: String, bundleBin: String, trustReader: any TrustReader,
                trustStore: any TrustStore, commands: any CommandRunner, links: any LinkFileSystem, pathVariable: String, defaults: UserDefaults) {
        self.paths = paths
        self.environment = environment
        self.pxs = pxs
        self.bundleBin = bundleBin
        self.trustReader = trustReader
        self.trustStore = trustStore
        self.commands = commands
        self.links = links
        self.pathVariable = pathVariable
        self.defaults = defaults
    }

    /// The settings folder in Application Support, real networksetup, the
    /// login keychain, PATH folders.
    @MainActor
    public static func production() -> AppAssembly {
        let paths = ControlPaths(directory: ControlPaths.defaultDirectory)
        return AppAssembly(paths: paths, environment: ControlHost.productionEnvironment(paths: paths, engineExecutable: AppLocations.pxs),
                           pxs: AppLocations.pxs, bundleBin: AppLocations.bundleBin, trustReader: KeychainTrustReader(),
                           trustStore: KeychainTrustStore(), commands: ProcessCommandRunner(), links: LocalLinkFileSystem(),
                           pathVariable: ProcessInfo.processInfo.environment["PATH"] ?? "", defaults: .standard)
    }
}

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private let background: Bool
    private let assemble: @MainActor () -> AppAssembly
    private var model: AppModel?
    private var terminating = false
    /// Cancelled when released, so they live as long as the delegate.
    private var quitSignals: [any DispatchSourceSignal] = []

    public init(background: Bool, assemble: @escaping @MainActor () -> AppAssembly) {
        self.background = background
        self.assemble = assemble
        super.init()
    }

    public func applicationWillFinishLaunching(_ notification: Notification) {
        EditMenu.install()
        // SIGTERM and SIGINT take the Quit path, so routing goes off, the
        // system settings are put back and the socket and owner lock are
        // cleared; their default action would end the process on the spot.
        // In place before didFinishLaunching takes the owner lock.
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
            source.resume()
            quitSignals.append(source)
        }
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        let assembly = assemble()
        let controller = Controller(environment: assembly.environment)
        let service = ControlService(controller: controller)
        let server: ControlSocketServer
        do {
            // The owner lock comes first: a second copy must not touch the settings.
            // Waits a moment: an engine whose owner died holds the lock while it puts its settings back.
            server = try ControlSocketServer.start(paths: assembly.paths, lockWait: ControlConstants.ownerLockWait) { request in
                await service.handle(request)
            }
        } catch {
            if error != .ownerAlreadyRunning {
                FileHandle.standardError.write(Data("proxy-switch: control socket failed: \(error)\n".utf8))
            }
            NSApp.terminate(nil)
            return
        }
        if Bundle.main.bundleIdentifier.map({ $0 != ControlConstants.appBundleID }) ?? false {
            FileHandle.standardError.write(Data("proxy-switch: bundle id differs from ControlConstants.appBundleID; pxs cannot open this app\n".utf8))
        }
        let model = AppModel(controller: controller, server: server, assembly: assembly)
        self.model = model
        model.start(background: background)
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        guard !terminating else { return .terminateLater }
        terminating = true
        let (controller, server) = model.stopForQuit()
        // Routing off and the system settings put back before the process ends,
        // and only then the owner lock released (`server.stop`), so a new owner
        // cannot start while these settings are still this one's.
        // Neither the work nor the reply may wait for the main queue: terminate
        // can be called from a main-queue block, and the main queue does not
        // run again until that block returns, so the reply goes through the
        // run loop, which AppKit keeps turning while it waits.
        Task.detached {
            let summary = await controller.shutdown(within: ControlConstants.quitWait)
            if !summary.isComplete {
                FileHandle.standardError.write(Data("proxy-switch: quitting left system proxy settings: \(summary.json.line())\n".utf8))
            }
            server.stop()
            let main = CFRunLoopGetMain()
            CFRunLoopPerformBlock(main, CFRunLoopMode.commonModes.rawValue) {
                MainActor.assumeIsolated { NSApp.reply(toApplicationShouldTerminate: true) }
            }
            CFRunLoopWakeUp(main)
        }
        return .terminateLater
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        model?.reopen()
        // AppKit's own reopen handling is for document windows; this app has none.
        return false
    }

    /// The panel under the menu-bar item, as a left click opens it.
    public func openPanel() {
        model?.openPanel()
    }

    /// The panel's window, for a test tool to draw.
    public var panelWindow: NSWindow? { model?.panelWindow }
}

public enum AppLocations {
    /// The bundled pxs sits beside the app's executable (Contents/MacOS); in a
    /// `swift build` folder it is beside it too.
    public static var pxs: String {
        let executable = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        return executable.deletingLastPathComponent().appendingPathComponent("pxs").path
    }

    public static var bundleBin: String {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/bin").path
    }
}

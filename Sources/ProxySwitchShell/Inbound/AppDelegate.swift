import AppKit
import ProxySwitchAdapters
import ProxySwitchApplication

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

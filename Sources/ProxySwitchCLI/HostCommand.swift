import Darwin
import Foundation
import ProxySwitchAdapters
import ProxySwitchApplication

extension ControlHost {
    /// Runs the Controller and the socket until SIGTERM or SIGINT, then turns
    /// routing off and puts the system settings back.
    public static func run(environment: ControllerEnvironment, log: @escaping @Sendable (String) -> Void) async -> Int32 {
        let controller = Controller(environment: environment)
        let service = ControlService(controller: controller)
        let server: ControlSocketServer
        do {
            server = try ControlSocketServer.start(paths: environment.paths, lockWait: ControlConstants.ownerLockWait) { request in
                await service.handle(request)
            }
        } catch {
            log(JSONValue.object(["error": JSONValue(encoding: socketError(error))]).line())
            return error == .ownerAlreadyRunning ? CLIExitCode.appUnreachable.rawValue : CLIExitCode.failure.rawValue
        }
        let started = await controller.start()
        log(JSONValue.object(["event": .string("hosting"), "socket": .string(environment.paths.socket), "status": started.json]).line())
        await waitForTermination()
        // The owner lock (released by `stop`) is held until the system settings are back.
        let summary = await controller.shutdown(within: ControlConstants.quitWait)
        server.stop()
        log(JSONValue.object(["event": .string("stopped"), "restore": summary.json]).line())
        return summary.isComplete ? CLIExitCode.ok.rawValue : CLIExitCode.restoreIncomplete.rawValue
    }

    private static func waitForTermination() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let queue = DispatchQueue(label: "proxy-switch.host-signals")
            let once = SignalOnce(continuation)
            for number in [SIGTERM, SIGINT] {
                signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
                source.setEventHandler { once.fire() }
                source.resume()
                once.keep(source)
            }
        }
    }
}

private final class SignalOnce: @unchecked Sendable {
    // Touched only on the signal queue after setup.
    private var continuation: CheckedContinuation<Void, Never>?
    private var sources: [any DispatchSourceSignal] = []

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func keep(_ source: any DispatchSourceSignal) {
        sources.append(source)
    }

    func fire() {
        continuation?.resume()
        continuation = nil
    }
}

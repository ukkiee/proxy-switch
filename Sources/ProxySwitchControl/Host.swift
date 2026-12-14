import Darwin
import Foundation
import ProxySwitchCore

/// Assembles the real control layer. Fakes are never chosen here: tests and
/// the smoke host build their own environment.
public enum ControlHost {
    public static func productionEnvironment(paths: ControlPaths, engineExecutable: String) -> ControllerEnvironment {
        ControllerEnvironment(paths: paths, fileSystem: LocalFileSystem(), commands: ProcessCommandRunner(),
                              launcher: FoundationProcessLauncher(), engineExecutable: engineExecutable, http: URLSessionHTTPClient(),
                              clock: SystemClock(), trust: KeychainTrustReader(), watcher: DispatchFileWatcher(), parentPID: getpid(),
                              networkMonitor: SystemConfigurationNetworkMonitor())
    }

    /// This process's executable, which is also `pxs engine`.
    public static var currentExecutable: String {
        Bundle.main.executablePath ?? CommandLine.arguments[0]
    }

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

    /// `pxs restore` with no owner on the socket: only while this process
    /// holds the owner lock, so an owner starting or quitting is not raced.
    public static func restoreWithoutOwner(paths: ControlPaths, commands: any CommandRunner, fileSystem: any FileSystem) async
        -> Result<RestoreSummary, ControlError> {
        let lock: OwnerLock
        do throws(SocketError) {
            lock = try OwnerLock.acquire(path: paths.ownerLock)
        } catch {
            if case .system("open", ENOENT) = error { return .success(RestoreSummary(.success(.empty))) }
            if error == .ownerAlreadyRunning {
                return .failure(ControlError(.ownerAlreadyRunning, "an owner holds the settings folder but did not answer; it may be starting or quitting, try again"))
            }
            return .failure(socketError(error))
        }
        defer { lock.release() }
        let proxy = SystemProxy(networkSetup: NetworkSetup(runner: commands), fileSystem: fileSystem, recordPath: paths.systemProxyRecord)
        do throws(SystemProxyError) {
            return .success(RestoreSummary(.success(try await proxy.restore())))
        } catch {
            return .success(RestoreSummary(.failure(error)))
        }
    }

    /// The engine's last step when its owner died (`pxs engine --proxy-record`):
    /// puts back the settings where that engine's PAC URL still stands. Blocks
    /// until networksetup is done, since the process exits right after.
    /// Runs only while holding the owner lock, as every record writer does: a
    /// newer owner that holds it already is `anotherOwner` (its start puts the
    /// rest back), and one that starts meanwhile waits for the lock.
    public static func restoreAfterOwnerGone(recordPath: String, pacURL: String, commands: any CommandRunner = ProcessCommandRunner(),
                                             fileSystem: any FileSystem = LocalFileSystem()) -> Result<RestoreReport, SystemProxyError> {
        var lock: OwnerLock?
        do throws(SocketError) {
            lock = try OwnerLock.acquire(path: ControlPaths(recordPath: recordPath).ownerLock)
        } catch {
            if error == .ownerAlreadyRunning { return .failure(.anotherOwner) }
            // No lock file opens (the folder is gone): no owner can hold it either.
        }
        defer { lock?.release() }
        let proxy = SystemProxy(networkSetup: NetworkSetup(runner: commands), fileSystem: fileSystem, recordPath: recordPath)
        return blockingAwait {
            do throws(SystemProxyError) { return .success(try await proxy.restoreAfterOwnerGone(pacURL: pacURL)) } catch { return .failure(error) }
        }
    }

    static func socketError(_ error: SocketError) -> ControlError {
        switch error {
        case .ownerAlreadyRunning: ControlError(.ownerAlreadyRunning, "another owner already runs on this settings folder")
        case .pathTooLong(let path): ControlError(.internalFailure, "socket path too long", detail: .string(path))
        case .system(let call, let code): ControlError(.internalFailure, "\(call): \(String(cString: strerror(code)))")
        }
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

extension PXSCLI {
    /// The real CLI: socket in the settings folder (or `PXS_CONFIG_DIR`), the
    /// app opened by bundle ID, `restore` on the real system settings.
    public static func productionEnvironment(variables: [String: String]) -> CLIEnvironment {
        let custom = variables[ControlConstants.configDirectoryVariable].flatMap { $0.isEmpty ? nil : $0 }
        let paths = ControlPaths(directory: custom ?? ControlPaths.defaultDirectory)
        let client = ControlClient(socketPath: paths.socket)
        let runner = ProcessCommandRunner()
        // The app always serves the default folder, so opening it cannot help a custom one.
        let launch: (@Sendable () async -> Bool)? = custom != nil ? nil : { @Sendable in
            guard let output = try? await runner.run("/usr/bin/open", ["-g", "-j", "-b", ControlConstants.appBundleID, "--args", ControlConstants.backgroundLaunchArgument],
                                                   deadline: ControlConstants.openDeadline) else { return false }
            return output.exitCode == 0
        }
        return CLIEnvironment(
            send: { request in
                do throws(ControlClient.Failure) { return .success(try client.send(request)) } catch { return .failure(error) }
            },
            ownerIsListening: { client.ownerIsListening() },
            launchApp: launch,
            clock: SystemClock(),
            readFile: { path in
                do throws(FileReadFailure) { return .success(try LocalFileSystem().read(path)) } catch {
                    switch error {
                    case .notFound: return .failure(ControlError(.usage, "no such file", detail: .string(path)))
                    case .failed(let code):
                        return .failure(ControlError(.usage, "the file did not read", detail: .string("\(path): \(String(cString: strerror(code)))")))
                    }
                }
            },
            restoreWithoutOwner: {
                await ControlHost.restoreWithoutOwner(paths: paths, commands: runner, fileSystem: LocalFileSystem())
            },
            runHost: { directory in
                let hostPaths = ControlPaths(directory: directory ?? paths.directory)
                let environment = ControlHost.productionEnvironment(paths: hostPaths, engineExecutable: ControlHost.currentExecutable)
                return await ControlHost.run(environment: environment) { line in
                    FileHandle.standardError.write(Data((line + "\n").utf8))
                }
            },
            out: { text in FileHandle.standardOutput.write(Data((text + "\n").utf8)) },
            err: { text in FileHandle.standardError.write(Data((text + "\n").utf8)) }
        )
    }

    /// For a synchronous main: runs the CLI and waits. The main thread blocks,
    /// so nothing here may need the main queue.
    public static func runBlocking(_ arguments: [String], variables: [String: String]) -> Int32 {
        let environment = productionEnvironment(variables: variables)
        return blockingAwait { await run(arguments, environment: environment) }
    }
}

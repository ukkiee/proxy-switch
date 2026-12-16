import Darwin
import Foundation
import ProxySwitchApplication
import ProxySwitchCore

/// Assembles the real control layer. Fakes are never chosen here: tests and
/// the smoke host build their own environment.
public enum ControlHost {
    public static func productionEnvironment(paths: ControlPaths, engineExecutable: String) -> ControllerEnvironment {
        ControllerEnvironment(paths: paths, fileSystem: LocalFileSystem(), commands: ProcessCommandRunner(),
                              launcher: FoundationProcessLauncher(), engineExecutable: engineExecutable, http: URLSessionHTTPClient(),
                              clock: SystemClock(), trust: KeychainTrustReader(), watcher: DispatchFileWatcher(), parentPID: getpid(),
                              networkMonitor: SystemConfigurationNetworkMonitor(), lanAddress: SystemLANAddressReader(),
                              listeningPorts: LibprocListeningPorts())
    }

    /// This process's executable, which is also `pxs engine`.
    public static var currentExecutable: String {
        Bundle.main.executablePath ?? CommandLine.arguments[0]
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

    package static func socketError(_ error: SocketError) -> ControlError {
        switch error {
        case .ownerAlreadyRunning: ControlError(.ownerAlreadyRunning, "another owner already runs on this settings folder")
        case .pathTooLong(let path): ControlError(.internalFailure, "socket path too long", detail: .string(path))
        case .system(let call, let code): ControlError(.internalFailure, "\(call): \(String(cString: strerror(code)))")
        }
    }
}

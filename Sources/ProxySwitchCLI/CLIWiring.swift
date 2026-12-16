import Darwin
import Foundation
import ProxySwitchAdapters
import ProxySwitchApplication
import ProxySwitchCore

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
            listeningPorts: LibprocListeningPorts(),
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

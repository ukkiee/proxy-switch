import Foundation
import ProxySwitchAdapters
import ProxySwitchApplication
import ProxySwitchCLI
import ProxySwitchCore

// Test-only host: the real Controller, socket, engine process, settings folder
// and file watcher, with networksetup replaced by an in-memory system and the
// reach check sent straight to whichever engine that system points at.
// usage: pxs-smoke-host --config-dir <folder> --pxs <path to pxs>

/// networksetup over four in-memory services; nothing reaches the real system.
final class MemoryNetworkSetup: CommandRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [(name: String, url: String?, enabled: Bool)] = [
        ("Ethernet", nil, false), ("Wi-Fi", nil, false), ("VPN A", "http://pac.example/p.pac", true), ("VPN B", nil, false),
    ]

    var ownedPort: Int? {
        lock.lock()
        defer { lock.unlock() }
        guard let url = values.first(where: { $0.enabled && $0.url.map(OwnedPACURL.matches) == true })?.url else { return nil }
        return URLComponents(string: url)?.port
    }

    func run(_ executable: String, _ arguments: [String], deadline: Duration) async throws(CommandFailure) -> CommandOutput {
        answer(arguments)
    }

    private func answer(_ arguments: [String]) -> CommandOutput {
        lock.lock()
        defer { lock.unlock() }
        FileHandle.standardError.write(Data("fake networksetup \(arguments.joined(separator: " "))\n".utf8))
        switch arguments.first {
        case "-listallnetworkservices":
            return CommandOutput(exitCode: 0, stdout: "An asterisk (*) denotes that a network service is disabled.\n" + values.map(\.name).joined(separator: "\n") + "\n")
        case "-getautoproxyurl":
            guard let value = values.first(where: { $0.name == arguments[1] }) else { return CommandOutput(exitCode: 4, stdout: "** Error: The parameters were not valid.") }
            return CommandOutput(exitCode: 0, stdout: "URL: \(value.url ?? "(null)")\nEnabled: \(value.enabled ? "Yes" : "No")\n")
        case "-setautoproxyurl":
            guard let index = values.firstIndex(where: { $0.name == arguments[1] }) else { return CommandOutput(exitCode: 4, stdout: "") }
            values[index].url = arguments[2]
            values[index].enabled = true
            return CommandOutput(exitCode: 0, stdout: "")
        case "-setautoproxystate":
            guard let index = values.firstIndex(where: { $0.name == arguments[1] }) else { return CommandOutput(exitCode: 4, stdout: "") }
            values[index].enabled = arguments[2] == "on"
            return CommandOutput(exitCode: 0, stdout: "")
        default:
            return CommandOutput(exitCode: 4, stdout: "** Error: unknown")
        }
    }
}

/// "Through the system proxy" means through the engine the in-memory system names.
struct SmokeHTTP: HTTPClient {
    let network: MemoryNetworkSetup
    let direct = URLSessionHTTPClient()

    func send(_ request: HTTPRequest) async -> Result<HTTPReply, HTTPFailure> {
        guard request.route == .systemProxy else { return await direct.send(request) }
        guard let port = network.ownedPort else { return .failure(HTTPFailure(detail: "no proxy set")) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [
            kCFNetworkProxiesHTTPEnable as String: 1,
            kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
            kCFNetworkProxiesHTTPPort as String: port,
        ]
        configuration.timeoutIntervalForRequest = 2
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(from: request.url)
            return .success(HTTPReply(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: data))
        } catch {
            return .failure(HTTPFailure(detail: error.localizedDescription))
        }
    }
}

struct AlwaysTrusted: TrustReader {
    func lookup(certificateDER: Data) -> TrustLookup { .trustedForSSL }
}

func take(_ flag: String) -> String? {
    let arguments = Array(CommandLine.arguments.dropFirst())
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}
guard let directory = take("--config-dir"), let pxs = take("--pxs") else {
    FileHandle.standardError.write(Data("usage: pxs-smoke-host --config-dir <folder> --pxs <path>\n".utf8))
    exit(2)
}
let network = MemoryNetworkSetup()
let environment = ControllerEnvironment(
    paths: ControlPaths(directory: directory), fileSystem: LocalFileSystem(), commands: network, launcher: FoundationProcessLauncher(),
    engineExecutable: pxs, http: SmokeHTTP(network: network), clock: SystemClock(), trust: AlwaysTrusted(),
    watcher: DispatchFileWatcher(), parentPID: getpid())
let code = await ControlHost.run(environment: environment) { line in
    FileHandle.standardError.write(Data((line + "\n").utf8))
}
exit(code)

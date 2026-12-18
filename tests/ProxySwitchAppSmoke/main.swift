import AppKit
import ProxySwitchAdapters
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import ProxySwitchShell

// Test-only: the app's real wiring (menu-bar item, panel, Controller, socket,
// engine process) on a temporary settings folder. networksetup is in memory,
// the keychain is never written, PATH folders are never touched, and the
// onboarding window stays shut.
// usage: proxy-switch-app-smoke --config-dir <folder> --pxs <path> --snapshot <png> [--hang-write <service>]
// --hang-write: switching that service on runs a real program that never ends,
// through ProcessCommandRunner with networksetup's deadline.
// SIGUSR1 opens the panel and draws it to the snapshot path. SIGUSR2 sends
// this process the reopen Apple event that Finder and `open` send, then
// reports which windows are up. SIGTERM and SIGINT are the app's own.

// The fakes below are the ones in tests/ProxySwitchPortsAndAdaptersTests/SmokeHost/main.swift.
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

    let hangingService: String?

    init(hangingService: String?) {
        self.hangingService = hangingService
    }

    func run(_ executable: String, _ arguments: [String], deadline: Duration) async throws(CommandFailure) -> CommandOutput {
        if arguments == ["-setautoproxystate", hangingService, "on"] {
            FileHandle.standardError.write(Data("fake networksetup \(arguments.joined(separator: " ")) hangs\n".utf8))
            return try await ProcessCommandRunner().run("/bin/sleep", ["600"], deadline: deadline)
        }
        return answer(arguments)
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


/// The smoke run sends nothing to GitHub.
struct NoReleaseFeed: ReleaseFeed {
    func fetch(_ request: ReleaseRequest) async -> Result<ReleaseReply, ReleaseFetchFailure> { .failure(.transport("smoke run")) }
}

/// Nor downloads an update.
struct NoUpdateDownloader: UpdateDownloader {
    func download(_ file: UpdateFile, to destination: String) async -> Result<Void, UpdateDownloadFailure> { .failure(.transport("smoke run")) }
}

/// Trust is never written here.
struct NoTrustChanges: TrustStore {
    func install(certificateDER: Data) async -> TrustChange { .failed("smoke run") }
    func remove(certificateDER: Data) async -> TrustChange { .failed("smoke run") }
}

/// No PATH folder is writable, so nothing is ever linked.
struct NoFolders: LinkFileSystem {
    func isWritableDirectory(_ path: String) -> Bool { false }
    func isExecutableFile(_ path: String) -> Bool { false }
    func text(ofFile path: String) -> String? { nil }
    func fileNames(inFolder path: String) -> [String] { [] }
    func entry(at path: String) -> LinkEntry { .absent }
    func createLink(at path: String, to destination: String) -> LinkCreation { .failed("smoke run") }
    func removeLink(at path: String) -> Bool { false }
    func bundleIdentifier(ofBundle bundle: String) -> String? { nil }
}

func take(_ flag: String) -> String? {
    let arguments = Array(CommandLine.arguments.dropFirst())
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

guard let directory = take("--config-dir"), let pxs = take("--pxs"), let snapshot = take("--snapshot") else {
    FileHandle.standardError.write(Data("usage: proxy-switch-app-smoke --config-dir <folder> --pxs <path> --snapshot <png>\n".utf8))
    exit(2)
}

@MainActor
func drawPanel(_ delegate: AppDelegate) {
    delegate.openPanel()
    // Past the 0.2 s open animation.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
        MainActor.assumeIsolated {
            guard let view = delegate.panelWindow?.contentView,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                FileHandle.standardError.write(Data("smoke: no panel window\n".utf8))
                return
            }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let written = (try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: snapshot))) != nil
            FileHandle.standardError.write(Data("smoke: panel \(Int(view.bounds.width))x\(Int(view.bounds.height)) written=\(written)\n".utf8))
        }
    }
}

/// Through AppKit's Apple event handling, as a second launch would, not by
/// calling the delegate directly.
@MainActor
func reopenAndReport(_ delegate: AppDelegate) {
    let event = NSAppleEventDescriptor.appleEvent(withEventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReopenApplication),
                                                 targetDescriptor: NSAppleEventDescriptor(processIdentifier: getpid()),
                                                 returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    do {
        // No reply: the event is handled on this same main thread.
        _ = try event.sendEvent(options: [.noReply], timeout: 2)
    } catch {
        FileHandle.standardError.write(Data("smoke: reopen send failed: \(error)\n".utf8))
        return
    }
    // Past the panel's 0.2 s open animation.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
        MainActor.assumeIsolated {
            let onboarding = NSApp.windows.filter { $0.title == Copy.onboardingWindowTitle && $0.isVisible }.count
            let panel = delegate.panelWindow?.isVisible ?? false
            FileHandle.standardError.write(Data("smoke: reopen onboarding-visible=\(onboarding) panel-visible=\(panel)\n".utf8))
        }
    }
}

MainActor.assumeIsolated {
    let network = MemoryNetworkSetup(hangingService: take("--hang-write"))
    let paths = ControlPaths(directory: directory)
    let environment = ControllerEnvironment(
        paths: paths, fileSystem: LocalFileSystem(), commands: network, launcher: FoundationProcessLauncher(),
        engineExecutable: pxs, http: SmokeHTTP(network: network), clock: SystemClock(), trust: AlwaysTrusted(),
        watcher: DispatchFileWatcher(), parentPID: getpid())
    let assembly = AppAssembly(paths: paths, environment: environment, pxs: pxs, bundleBin: directory + "/bin", trustReader: AlwaysTrusted(),
                               trustStore: NoTrustChanges(), commands: ProcessCommandRunner(), links: NoFolders(), pathVariable: "", userShell: nil,
                               defaults: UserDefaults(suiteName: "proxy-switch-app-smoke") ?? .standard,
                               listeningPorts: LibprocListeningPorts(), releaseFeed: NoReleaseFeed(),
                               updateDownloader: NoUpdateDownloader(), updateFiles: LocalUpdateFiles())
    let app = NSApplication.shared
    let delegate = AppDelegate(background: true) { assembly }
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    FileHandle.standardError.write(Data("smoke: pid \(getpid())\n".utf8))

    signal(SIGUSR1, SIG_IGN)
    signal(SIGUSR2, SIG_IGN)
    let draw = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
    draw.setEventHandler { MainActor.assumeIsolated { drawPanel(delegate) } }
    draw.resume()
    let reopen = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: .main)
    reopen.setEventHandler { MainActor.assumeIsolated { reopenAndReport(delegate) } }
    reopen.resume()
    let sources = [draw, reopen]
    withExtendedLifetime((delegate, sources)) { app.run() }
}

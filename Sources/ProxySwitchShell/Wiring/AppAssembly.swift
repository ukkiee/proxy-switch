import Foundation
import ProxySwitchAdapters
import ProxySwitchApplication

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
    /// The app's own PATH; launchd's short default when opened from Finder.
    public var pathVariable: String
    /// The user database's login shell, run to read the person's PATH.
    public var userShell: String?
    public var defaults: UserDefaults
    /// Read when the add form opens, for its port suggestions.
    public var listeningPorts: any ListeningPorts
    /// The once-a-day look for a newer release.
    public var releaseFeed: any ReleaseFeed
    /// Install and Relaunch: the download, and the files it works in.
    public var updateDownloader: any UpdateDownloader
    public var updateFiles: any UpdateFiles

    public init(paths: ControlPaths, environment: ControllerEnvironment, pxs: String, bundleBin: String, trustReader: any TrustReader,
                trustStore: any TrustStore, commands: any CommandRunner, links: any LinkFileSystem, pathVariable: String, userShell: String?, defaults: UserDefaults,
                listeningPorts: any ListeningPorts, releaseFeed: any ReleaseFeed, updateDownloader: any UpdateDownloader, updateFiles: any UpdateFiles) {
        self.paths = paths
        self.environment = environment
        self.pxs = pxs
        self.bundleBin = bundleBin
        self.trustReader = trustReader
        self.trustStore = trustStore
        self.commands = commands
        self.links = links
        self.pathVariable = pathVariable
        self.userShell = userShell
        self.defaults = defaults
        self.listeningPorts = listeningPorts
        self.releaseFeed = releaseFeed
        self.updateDownloader = updateDownloader
        self.updateFiles = updateFiles
    }

    /// The settings folder in Application Support, real networksetup, the
    /// login keychain, PATH folders.
    @MainActor
    public static func production() -> AppAssembly {
        let paths = ControlPaths(directory: ControlPaths.defaultDirectory)
        return AppAssembly(paths: paths, environment: ControlHost.productionEnvironment(paths: paths, engineExecutable: AppLocations.pxs),
                           pxs: AppLocations.pxs, bundleBin: AppLocations.bundleBin, trustReader: KeychainTrustReader(),
                           trustStore: KeychainTrustStore(), commands: ProcessCommandRunner(), links: LocalLinkFileSystem(),
                           pathVariable: ProcessInfo.processInfo.environment["PATH"] ?? "", userShell: UserDatabase.loginShell(), defaults: .standard,
                           listeningPorts: LibprocListeningPorts(), releaseFeed: GitHubReleaseFeed(),
                           updateDownloader: GitHubUpdateDownloader(), updateFiles: LocalUpdateFiles())
    }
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

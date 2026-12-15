import Foundation
import ProxySwitchApplication

/// What a name in a PATH folder holds now.
public enum LinkEntry: Equatable, Sendable {
    case absent
    case link(to: String)
    /// A file, a folder, or a link that could not be read.
    case other
}

public enum LinkCreation: Equatable, Sendable {
    case created
    /// Something appeared there since the plan; it was left alone.
    case exists
    case failed(String)
}

/// The file calls the installer makes. Creating never replaces.
public protocol LinkFileSystem: Sendable {
    func isWritableDirectory(_ path: String) -> Bool
    func entry(at path: String) -> LinkEntry
    func createLink(at path: String, to destination: String) -> LinkCreation
    /// Removes the link itself, never what it points to.
    func removeLink(at path: String) -> Bool
    /// CFBundleIdentifier from `<bundle>/Contents/Info.plist`; nil when it
    /// cannot be read.
    func bundleIdentifier(ofBundle bundle: String) -> String?
}

public enum CLIInstallPlan: Equatable, Sendable {
    /// Paths to create, paths already ours, and paths holding something else.
    case install(folder: String, create: [String], alreadyOurs: [String], taken: [String])
    /// No candidate folder is on PATH and writable: the line to add by hand.
    case noFolder(shellLine: String)
}

public struct CLIInstallResult: Equatable, Sendable {
    public let folder: String?
    public let linked: [String]
    /// Left alone because something else is there.
    public let taken: [String]
    public let failures: [String]
    public let shellLine: String?
}

/// Links `pxs` and `proxy-switch` to the bundled pxs from a folder already on
/// PATH, with no admin password. Shell startup files are never edited.
public struct CLIInstaller: Sendable {
    public static let names = ["pxs", "proxy-switch"]
    /// Tried in this order; "~" is the home folder.
    public static let candidateFolders = ["~/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "~/bin"]
    /// A link whose destination ends so, in a bundle whose identifier is
    /// `ControlConstants.appBundleID`, is a Proxy Switch copy, wherever the app was.
    public static let bundledSuffix = ".app/Contents/MacOS/pxs"
    private static let executableInBundle = "/Contents/MacOS/pxs"

    let home: String
    let path: String
    /// The bundled pxs.
    let target: String
    /// Inside the bundle, holding both names; the shell line points here.
    let bundleBin: String
    let files: any LinkFileSystem

    public init(home: String, path: String, target: String, bundleBin: String, files: any LinkFileSystem) {
        self.home = home
        self.path = path
        self.target = target
        self.bundleBin = bundleBin
        self.files = files
    }

    /// Another app can bundle a tool named pxs too; the bundle's identifier
    /// tells them apart, so its link is never kept or removed as ours.
    public func isOurs(_ destination: String) -> Bool {
        if destination == target { return true }
        guard destination.hasSuffix(Self.bundledSuffix) else { return false }
        let bundle = String(destination.dropLast(Self.executableInBundle.count))
        return files.bundleIdentifier(ofBundle: bundle) == ControlConstants.appBundleID
    }

    func expand(_ folder: String) -> String {
        folder.hasPrefix("~/") ? home + folder.dropFirst(1) : folder
    }

    var pathEntries: Set<String> {
        Set(path.split(separator: ":").map { entry in
            var text = String(entry)
            while text.count > 1, text.hasSuffix("/") { text.removeLast() }
            return expand(text)
        })
    }

    public func plan() -> CLIInstallPlan {
        let onPath = pathEntries
        guard let folder = Self.candidateFolders.map(expand).first(where: { onPath.contains($0) && files.isWritableDirectory($0) }) else {
            return .noFolder(shellLine: shellLine)
        }
        var create: [String] = []
        var ours: [String] = []
        var taken: [String] = []
        for name in Self.names {
            let link = folder + "/" + name
            switch files.entry(at: link) {
            case .absent: create.append(link)
            case .link(let destination) where isOurs(destination): ours.append(link)
            case .link, .other: taken.append(link)
            }
        }
        return .install(folder: folder, create: create, alreadyOurs: ours, taken: taken)
    }

    /// Plans again at the moment it runs, and creating refuses a name taken
    /// in between, so nothing is ever overwritten.
    public func install() -> CLIInstallResult {
        switch plan() {
        case .noFolder(let line):
            return CLIInstallResult(folder: nil, linked: [], taken: [], failures: [], shellLine: line)
        case .install(let folder, let create, let ours, var taken):
            var linked = ours
            var failures: [String] = []
            for link in create {
                switch files.createLink(at: link, to: target) {
                case .created: linked.append(link)
                case .exists: taken.append(link)
                case .failed(let reason): failures.append(link + ": " + reason)
                }
            }
            return CLIInstallResult(folder: folder, linked: linked, taken: taken, failures: failures, shellLine: nil)
        }
    }

    /// The candidate folder holding our links now, if any.
    public func installedFolder() -> String? {
        Self.candidateFolders.map(expand).first { folder in
            Self.names.contains { name in
                if case .link(let destination) = files.entry(at: folder + "/" + name) { return isOurs(destination) }
                return false
            }
        }
    }

    /// Removes only links that point at a Proxy Switch pxs.
    public func uninstall() -> [String] {
        var removed: [String] = []
        for folder in Self.candidateFolders.map(expand) {
            for name in Self.names {
                let link = folder + "/" + name
                if case .link(let destination) = files.entry(at: link), isOurs(destination), files.removeLink(at: link) {
                    removed.append(link)
                }
            }
        }
        return removed
    }

    /// For zsh and bash; the bundle path has a space, so it is quoted.
    public var shellLine: String {
        var escaped = ""
        for character in bundleBin {
            if "\\\"$`".contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
        return "export PATH=\"\(escaped):$PATH\""
    }
}

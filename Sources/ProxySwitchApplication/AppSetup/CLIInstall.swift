import Foundation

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
    /// A regular file this user may run.
    func isExecutableFile(_ path: String) -> Bool
    /// The file's text; nil when it is missing or cannot be read.
    func text(ofFile path: String) -> String?
    /// The names in the folder that do not start with ".", sorted; empty when
    /// the folder is missing or cannot be read.
    func fileNames(inFolder path: String) -> [String]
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
    /// No candidate on PATH is writable, but `CLIInstaller.passwordFolder` is
    /// on PATH: the same lists, made there with an administrator password.
    case installWithPassword(folder: String, create: [String], alreadyOurs: [String], taken: [String])
    /// Neither: the line to add by hand.
    case noFolder(shellLine: String)
}

/// Whether the system password prompt was shown, and how it ended.
public enum CLIPasswordUse: Equatable, Sendable {
    case notAsked
    /// Shown and answered; what changed is read back from the folder.
    case asked
    /// Closed without a password: nothing was changed under it.
    case canceled
}

public struct CLIInstallResult: Equatable, Sendable {
    public let folder: String?
    public let linked: [String]
    /// Left alone because something else is there.
    public let taken: [String]
    public let failures: [String]
    public let shellLine: String?
    public let password: CLIPasswordUse
}

public struct CLIUninstallResult: Equatable, Sendable {
    public let removed: [String]
    /// Our links still there after a removal that should have taken them.
    public let failures: [String]
    /// `.canceled` leaves every link that needed the password in place.
    public let password: CLIPasswordUse
}

/// Links `pxs` and `proxy-switch` to the bundled pxs from a folder on the
/// person's PATH. A writable folder needs no password; only
/// `passwordFolder` is ever written with one. Shell startup files are never
/// edited.
public struct CLIInstaller: Sendable {
    public static let names = ["pxs", "proxy-switch"]
    /// The one folder written with an administrator password. /etc/paths lists
    /// it, so path_helper puts it on every login shell's PATH even before it
    /// exists, and shells already open find a link made there.
    public static let passwordFolder = "/usr/local/bin"
    /// Tried in this order; "~" is the home folder.
    public static let candidateFolders = ["~/.local/bin", "/opt/homebrew/bin", passwordFolder, "~/bin"]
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
    let loginShell: LoginShellPATHReader
    let passwordLinks: PasswordLinkRunner

    /// `path` is the app's own PATH. An app opened from Finder, the Dock or a
    /// login item gets launchd's /usr/bin:/bin:/usr/sbin:/sbin, which holds no
    /// candidate, so `loginShell` supplies the person's PATH then.
    public init(home: String, path: String, target: String, bundleBin: String, files: any LinkFileSystem,
                loginShell: LoginShellPATHReader, passwordLinks: PasswordLinkRunner) {
        self.home = home
        self.path = path
        self.target = target
        self.bundleBin = bundleBin
        self.files = files
        self.loginShell = loginShell
        self.passwordLinks = passwordLinks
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

    func entries(_ folders: [String]) -> Set<String> {
        Set(folders.map { entry in
            var text = entry
            while text.count > 1, text.hasSuffix("/") { text.removeLast() }
            return expand(text)
        })
    }

    static func split(_ path: String) -> [String] {
        path.split(separator: ":").map(String.init)
    }

    /// From the app's own PATH alone.
    public func plan() -> CLIInstallPlan {
        plan(onPath: entries(Self.split(path)))
    }

    func plan(onPath: Set<String>) -> CLIInstallPlan {
        if let folder = Self.candidateFolders.map(expand).first(where: { onPath.contains($0) && files.isWritableDirectory($0) }) {
            let names = sortNames(in: folder)
            return .install(folder: folder, create: names.create, alreadyOurs: names.ours, taken: names.taken)
        }
        if onPath.contains(Self.passwordFolder) {
            let names = sortNames(in: Self.passwordFolder)
            return .installWithPassword(folder: Self.passwordFolder, create: names.create, alreadyOurs: names.ours, taken: names.taken)
        }
        return .noFolder(shellLine: shellLine)
    }

    private func sortNames(in folder: String) -> (create: [String], ours: [String], taken: [String]) {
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
        return (create, ours, taken)
    }

    /// The app's own PATH first. Only when it holds no writable candidate is
    /// the login shell's PATH read and added, or, when that cannot be read,
    /// the folders /etc/paths and /etc/paths.d list.
    public func currentPlan() async -> CLIInstallPlan {
        let own = plan()
        if case .install = own { return own }
        let added: [String] = switch await loginShell.read() {
        case .read(let loginPath): Self.split(loginPath)
        case .unreadable: SystemPathList.folders(files)
        }
        return plan(onPath: entries(Self.split(path) + added))
    }

    /// Plans again at the moment it runs, and creating refuses a name taken
    /// in between, so nothing is ever overwritten. `passwordPrompt` is the
    /// text the system password prompt shows, when one is needed.
    public func install(passwordPrompt: String) async -> CLIInstallResult {
        switch await currentPlan() {
        case .noFolder(let line):
            return CLIInstallResult(folder: nil, linked: [], taken: [], failures: [], shellLine: line, password: .notAsked)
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
            return CLIInstallResult(folder: folder, linked: linked, taken: taken, failures: failures, shellLine: nil, password: .notAsked)
        case .installWithPassword(let folder, let create, let ours, var taken):
            guard !create.isEmpty else {
                return CLIInstallResult(folder: folder, linked: ours, taken: taken, failures: [], shellLine: nil, password: .notAsked)
            }
            let run = await passwordLinks.create(create, in: folder, to: target, prompt: passwordPrompt)
            if run == .canceled {
                return CLIInstallResult(folder: folder, linked: ours, taken: taken, failures: [], shellLine: nil, password: .canceled)
            }
            // The script's exit says little about each name; the folder says it all.
            var linked = ours
            var failures: [String] = []
            for link in create {
                switch files.entry(at: link) {
                case .link(let destination) where isOurs(destination): linked.append(link)
                case .absent: failures.append(link + ": " + run.reason)
                case .link, .other: taken.append(link)
                }
            }
            return CLIInstallResult(folder: folder, linked: linked, taken: taken, failures: failures, shellLine: nil, password: .asked)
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

    /// Removes only links that point at a Proxy Switch pxs. Those in a folder
    /// this user cannot write go in one password prompt; the rest need none.
    public func uninstall(passwordPrompt: String) async -> CLIUninstallResult {
        var removed: [String] = []
        var failures: [String] = []
        var needPassword: [String] = []
        for folder in Self.candidateFolders.map(expand) {
            for name in Self.names {
                let link = folder + "/" + name
                guard case .link(let destination) = files.entry(at: link), isOurs(destination) else { continue }
                if !files.isWritableDirectory(folder) {
                    needPassword.append(link)
                } else if files.removeLink(at: link) {
                    removed.append(link)
                } else {
                    failures.append(link + ": " + PasswordRun.notRemoved)
                }
            }
        }
        guard !needPassword.isEmpty else { return CLIUninstallResult(removed: removed, failures: failures, password: .notAsked) }
        let run = await passwordLinks.remove(needPassword, prompt: passwordPrompt)
        if run == .canceled { return CLIUninstallResult(removed: removed, failures: failures, password: .canceled) }
        for link in needPassword {
            if files.entry(at: link) == .absent {
                removed.append(link)
            } else {
                failures.append(link + ": " + run.reason)
            }
        }
        return CLIUninstallResult(removed: removed, failures: failures, password: .asked)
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

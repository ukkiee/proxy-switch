import CryptoKit
import Foundation

/// The key every update's signature must verify against. The app is signed
/// ad hoc, so its code signature cannot say who built a download; this key
/// can. scripts/release-sign.swift reads the base64 line below, so keep it
/// one line in this form.
public enum UpdateTrust {
    public static let publicKeyBase64 = "c/pfoc73t1B+JTL6vfoCU1FQWqtN4pTgpFsej8w1kWc="

    public static var publicKey: Curve25519.Signing.PublicKey {
        guard let raw = Data(base64Encoded: publicKeyBase64), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else {
            preconditionFailure("fixed key")
        }
        return key
    }
}

/// Which of the two files of an update.
public enum UpdateFileRole: String, Equatable, Sendable, CaseIterable {
    case diskImage
    case signature

    /// Generous for the disk image: it is a fraction of this today. A
    /// signature file is one base64 line.
    public var byteLimit: Int {
        switch self {
        case .diskImage: 64 * 1024 * 1024
        case .signature: 1024
        }
    }

    /// For the whole download, redirects included.
    public var timeout: Duration {
        switch self {
        case .diskImage: .seconds(600)
        case .signature: .seconds(30)
        }
    }
}

/// One asset of a release as the reply lists it. Every field is optional so a
/// release with an odd asset still reads; `UpdatePackage.select` decides.
/// Also how the app keeps the two chosen assets between launches.
public struct ReleaseAsset: Codable, Equatable, Sendable {
    public var name: String?
    public var size: Int?
    /// "sha256:<hex>", as GitHub lists it.
    public var digest: String?
    public var url: String?

    public init(name: String?, size: Int?, digest: String?, url: String?) {
        self.name = name
        self.size = size
        self.digest = digest
        self.url = url
    }

    enum CodingKeys: String, CodingKey {
        case name, size, digest
        case url = "browser_download_url"
    }
}

/// A file of an update that passed `UpdatePackage.select`.
public struct UpdateFile: Equatable, Sendable {
    public let role: UpdateFileRole
    public let name: String
    public let url: URL
    public let size: Int
    public let sha256: Data
}

public enum UpdatePackageRefusal: Error, Equatable, Sendable {
    case missing(UpdateFileRole)
    case duplicate(UpdateFileRole)
    case noDigest(UpdateFileRole)
    case noSize(UpdateFileRole)
    case tooLarge(UpdateFileRole)
    case addressNotAllowed(UpdateFileRole)
}

/// The disk image and its signature, when a release offers both in the form
/// the app installs from. Without one the notice opens the release page.
public struct UpdatePackage: Equatable, Sendable {
    public let diskImage: UpdateFile
    public let signature: UpdateFile
    /// The two assets as read, for keeping; read back through `select` again.
    public let assets: [ReleaseAsset]

    /// GitHub serves release assets from github.com and redirects to its own
    /// storage hosts. Checked on every hop, so a download never leaves them.
    public static let downloadHosts: Set<String> = ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"]

    public static func diskImageName(_ version: ReleaseVersion) -> String { "ProxySwitch-\(version).dmg" }
    public static func signatureName(_ version: ReleaseVersion) -> String { diskImageName(version) + ".sig" }

    public static func select(_ assets: [ReleaseAsset], version: ReleaseVersion) -> Result<UpdatePackage, UpdatePackageRefusal> {
        let names: [(UpdateFileRole, String)] = [(.diskImage, diskImageName(version)), (.signature, signatureName(version))]
        var files: [UpdateFile] = []
        var kept: [ReleaseAsset] = []
        for (role, name) in names {
            let matching = assets.filter { $0.name == name }
            guard let asset = matching.first else { return .failure(.missing(role)) }
            guard matching.count == 1 else { return .failure(.duplicate(role)) }
            guard let sha256 = asset.digest.flatMap(sha256(digest:)) else { return .failure(.noDigest(role)) }
            guard let size = asset.size, size > 0 else { return .failure(.noSize(role)) }
            guard size <= role.byteLimit else { return .failure(.tooLarge(role)) }
            guard let url = asset.url.flatMap({ downloadURL($0, name: name) }) else { return .failure(.addressNotAllowed(role)) }
            files.append(UpdateFile(role: role, name: name, url: url, size: size, sha256: sha256))
            kept.append(asset)
        }
        return .success(UpdatePackage(diskImage: files[0], signature: files[1], assets: kept))
    }

    /// This repository's releases/download path on github.com over https,
    /// ending in the asset's own name; nothing else is ever fetched first.
    public static func downloadURL(_ text: String, name: String) -> URL? {
        guard let parts = URLComponents(string: text), parts.scheme?.lowercased() == "https", parts.host?.lowercased() == ReleaseSource.pageHost,
              parts.user == nil, parts.password == nil, parts.port == nil, parts.query == nil, parts.fragment == nil
        else { return nil }
        // The path is decoded here, so "%2e%2e" is caught as "..".
        let segments = parts.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard segments.count == 7, segments[0].isEmpty, segments[1].lowercased() == ReleaseSource.owner,
              segments[2].lowercased() == ReleaseSource.repository, segments[3] == "releases", segments[4] == "download",
              !segments[5].isEmpty, segments[5] != ".", segments[5] != "..", segments[6] == name
        else { return nil }
        return parts.url
    }

    public static func followsRedirect(to url: URL?) -> Bool {
        guard let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = parts.host?.lowercased() else { return false }
        return parts.scheme?.lowercased() == "https" && downloadHosts.contains(host)
            && parts.user == nil && parts.password == nil && (parts.port == nil || parts.port == 443)
    }

    /// "sha256:" and 64 hex digits, either case.
    static func sha256(digest: String) -> Data? {
        let prefix = "sha256:"
        guard digest.hasPrefix(prefix) else { return nil }
        let hex = Array(digest.dropFirst(prefix.count).utf8)
        guard hex.count == 64 else { return nil }
        var bytes = Data(capacity: 32)
        for index in stride(from: 0, to: hex.count, by: 2) {
            guard let high = hexValue(hex[index]), let low = hexValue(hex[index + 1]) else { return nil }
            bytes.append(high << 4 | low)
        }
        return bytes
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: byte - 0x30
        case 0x61...0x66: byte - 0x61 + 10
        case 0x41...0x46: byte - 0x41 + 10
        default: nil
        }
    }
}

public enum UpdateVerifyFailure: Error, Equatable, Sendable {
    /// Not the size the release listed.
    case size(UpdateFileRole)
    /// Not the SHA-256 the release listed: damaged on the way, or changed
    /// along with nothing else. Says nothing about who made it.
    case digest(UpdateFileRole)
    /// The signature file is not one base64 line of 64 bytes.
    case signatureUnreadable
    /// Signed with another key, or the disk image is not the signed one.
    case signatureInvalid
}

public enum UpdateVerify {
    /// Size, then SHA-256 of each file, then the Ed25519 signature over the
    /// disk image's bytes. Only the signature says the disk image came from
    /// the key's holder.
    public static func check(diskImage: Data, signatureFile: Data, package: UpdatePackage,
                             publicKey: Curve25519.Signing.PublicKey = UpdateTrust.publicKey) -> Result<Void, UpdateVerifyFailure> {
        for (file, bytes) in [(package.diskImage, diskImage), (package.signature, signatureFile)] {
            guard bytes.count == file.size else { return .failure(.size(file.role)) }
            guard Data(SHA256.hash(data: bytes)) == file.sha256 else { return .failure(.digest(file.role)) }
        }
        guard let text = String(data: signatureFile, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.contains(where: \.isWhitespace), let signature = Data(base64Encoded: text), signature.count == 64
        else { return .failure(.signatureUnreadable) }
        return publicKey.isValidSignature(signature, for: diskImage) ? .success(()) : .failure(.signatureInvalid)
    }
}

public enum UpdatePlaceRefusal: Error, Equatable, Sendable {
    /// Not running from an .app bundle (a bare build).
    case notAnApp
    /// macOS runs a quarantined app from a random read-only copy until it is moved.
    case translocated
    case folderNotWritable
    case appNotWritable
}

public enum UpdatePlace {
    /// Asked right before installing: the folder and bundle must take a rename by this user.
    public static func check(bundlePath: String, isWritable: (String) -> Bool) -> Result<Void, UpdatePlaceRefusal> {
        let path = (bundlePath as NSString).standardizingPath
        guard path.hasPrefix("/"), (path as NSString).lastPathComponent.hasSuffix(".app") else { return .failure(.notAnApp) }
        guard !path.contains("/AppTranslocation/") else { return .failure(.translocated) }
        guard isWritable((path as NSString).deletingLastPathComponent) else { return .failure(.folderNotWritable) }
        guard isWritable(path) else { return .failure(.appNotWritable) }
        return .success(())
    }
}

public enum UpdateBundleRefusal: Error, Equatable, Sendable {
    /// No app by the expected name in the disk image.
    case missing
    case unreadable
    case bundleID(String?)
    /// Not the version the release is tagged with.
    case version(String?)
    /// Not newer than the app that runs.
    case notNewer(ReleaseVersion)
}

public enum UpdateBundle {
    /// The bundle's name in the disk image, as scripts/bundle.sh names it.
    public static let name = "Proxy Switch.app"

    public static func check(infoPlist: Data, expected: ReleaseVersion, current: ReleaseVersion) -> Result<Void, UpdateBundleRefusal> {
        guard let info = (try? PropertyListSerialization.propertyList(from: infoPlist, format: nil)) as? [String: Any] else {
            return .failure(.unreadable)
        }
        let id = info["CFBundleIdentifier"] as? String
        guard id == ControlConstants.appBundleID else { return .failure(.bundleID(id)) }
        let text = info["CFBundleShortVersionString"] as? String
        guard let version = text.flatMap(ReleaseVersion.init(bundleVersion:)), version == expected else { return .failure(.version(text)) }
        guard version > current else { return .failure(.notNewer(version)) }
        return .success(())
    }
}

/// What the panel's line says while an install runs.
public enum UpdateStage: Equatable, Sendable {
    case downloading
    case verifying
    case preparing
    /// Handed to the waiter; the app is quitting.
    case restarting
}

public enum SelfUpdateFailure: Error, Equatable, Sendable {
    case place(UpdatePlaceRefusal)
    case download(UpdateFileRole, UpdateDownloadFailure)
    case verify(UpdateVerifyFailure)
    case bundle(UpdateBundleRefusal)
    /// hdiutil attach failed.
    case mount(String)
    case codesign(String)
    /// ditto into the staging folder failed.
    case copy(String)
    case files(UpdateFilesFailure)
    /// The waiter did not start; nothing was replaced.
    case waiter(String)
}

/// A verified app copied next to the installed one, ready for the waiter.
public struct PreparedUpdate: Equatable, Sendable {
    public let version: ReleaseVersion
    /// The running app's bundle, replaced in place.
    public let installed: String
    /// A hidden folder beside `installed`, so both renames stay on one volume.
    public let stage: String
    public let newBundle: String
    public let backup: String

    public init(version: ReleaseVersion, installed: String, stage: String, newBundle: String, backup: String) {
        self.version = version
        self.installed = installed
        self.stage = stage
        self.newBundle = newBundle
        self.backup = backup
    }
}

/// Downloads, checks and stages an update. Never touches the installed app:
/// the waiter replaces it once this process has ended.
public struct SelfUpdatePreparer: Sendable {
    public static let attachDeadline = Duration.seconds(60)
    public static let checkDeadline = Duration.seconds(60)
    public static let copyDeadline = Duration.seconds(120)
    public static let detachDeadline = Duration.seconds(30)
    public static let stagePrefix = ".proxy-switch-update."

    public let downloader: any UpdateDownloader
    public let files: any UpdateFiles
    public let commands: any CommandRunner
    public let current: ReleaseVersion
    public let publicKey: Curve25519.Signing.PublicKey

    public init(downloader: any UpdateDownloader, files: any UpdateFiles, commands: any CommandRunner, current: ReleaseVersion,
                publicKey: Curve25519.Signing.PublicKey = UpdateTrust.publicKey) {
        self.downloader = downloader
        self.files = files
        self.commands = commands
        self.current = current
        self.publicKey = publicKey
    }

    /// The download folder (and the mount inside it) is gone when this
    /// returns, whatever happened; the stage is left only on success.
    public func prepare(version: ReleaseVersion, package: UpdatePackage, bundlePath: String,
                        progress: @Sendable (UpdateStage) async -> Void) async -> Result<PreparedUpdate, SelfUpdateFailure> {
        let installed = (bundlePath as NSString).standardizingPath
        if case .failure(let refusal) = UpdatePlace.check(bundlePath: installed, isWritable: files.isWritable) { return .failure(.place(refusal)) }
        await progress(.downloading)
        let work: String
        do { work = try files.makeUniqueFolder(in: files.temporaryDirectory, prefix: "proxy-switch-update.") } catch { return .failure(.files(error)) }
        defer { files.remove(work) }
        let diskImage = work + "/" + package.diskImage.name
        let signature = work + "/" + package.signature.name
        for (file, path) in [(package.diskImage, diskImage), (package.signature, signature)] {
            if case .failure(let failure) = await downloader.download(file, to: path) { return .failure(.download(file.role, failure)) }
        }

        await progress(.verifying)
        do {
            let image = try files.read(diskImage, limit: UpdateFileRole.diskImage.byteLimit)
            let signed = try files.read(signature, limit: UpdateFileRole.signature.byteLimit)
            if case .failure(let failure) = UpdateVerify.check(diskImage: image, signatureFile: signed, package: package, publicKey: publicKey) {
                return .failure(.verify(failure))
            }
        } catch {
            return .failure(.files(error))
        }

        await progress(.preparing)
        let mount = work + "/mount"
        do { try files.makeFolder(mount) } catch { return .failure(.files(error)) }
        if let reason = await run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount, diskImage],
                                  Self.attachDeadline) {
            return .failure(.mount(reason))
        }
        let staged = await stage(from: mount + "/" + UpdateBundle.name, version: version, installed: installed)
        if await run("/usr/bin/hdiutil", ["detach", mount], Self.detachDeadline) != nil {
            _ = await run("/usr/bin/hdiutil", ["detach", "-force", mount], Self.detachDeadline)
        }
        return staged
    }

    private func stage(from app: String, version: ReleaseVersion, installed: String) async -> Result<PreparedUpdate, SelfUpdateFailure> {
        guard files.exists(app) else { return .failure(.bundle(.missing)) }
        let info: Data
        do { info = try files.read(app + "/Contents/Info.plist", limit: 1024 * 1024) } catch { return .failure(.bundle(.unreadable)) }
        if case .failure(let refusal) = UpdateBundle.check(infoPlist: info, expected: version, current: current) { return .failure(.bundle(refusal)) }
        if let reason = await run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app], Self.checkDeadline) {
            return .failure(.codesign(reason))
        }
        let stage: String
        do { stage = try files.makeUniqueFolder(in: (installed as NSString).deletingLastPathComponent, prefix: Self.stagePrefix) } catch {
            return .failure(.files(error))
        }
        let newBundle = stage + "/" + UpdateBundle.name
        if let reason = await run("/usr/bin/ditto", [app, newBundle], Self.copyDeadline) {
            files.remove(stage)
            return .failure(.copy(reason))
        }
        return .success(PreparedUpdate(version: version, installed: installed, stage: stage, newBundle: newBundle, backup: stage + "/previous.app"))
    }

    /// Nil on exit 0, else why, stderr first.
    private func run(_ executable: String, _ arguments: [String], _ deadline: Duration) async -> String? {
        do {
            let output = try await commands.run(executable, arguments, deadline: deadline)
            if output.exitCode == 0 { return nil }
            let said = output.stderr.isEmpty ? output.stdout : output.stderr
            return "\((executable as NSString).lastPathComponent) exited \(output.exitCode): \(said.trimmingCharacters(in: .whitespacesAndNewlines))"
        } catch {
            return "\(error)"
        }
    }
}

/// The /bin/sh script that swaps the bundles after the app has quit. It runs
/// in its own session so the app's end does not take it along, and gets every
/// path as a positional argument: none is ever part of the script's text.
public enum UpdateSwap {
    public static let shell = "/bin/sh"
    public static let opener = "/usr/bin/open"
    /// Quitting takes at most `ControlConstants.quitWait` to put the settings
    /// back; the rest covers the socket and the process's own exit.
    public static let exitWait = ControlConstants.quitWait + .seconds(15)
    /// $0 in the script, as ps shows it.
    public static let name = "proxy-switch-update"

    /// How the script ended, for the tests and anyone reading its exit status.
    public enum Exit: Int32, Sendable {
        case swapped = 0
        /// The app was still running at `exitWait`: nothing changed.
        case appStillRunning = 3
        /// The installed bundle could not be moved aside: nothing changed.
        case oldNotMoved = 4
        /// The new bundle did not move in; the old one is back in place.
        case restored = 5
        /// Neither moved back: the old bundle is left in the stage as `backup`.
        case restoreFailed = 6
        /// Swapped, but open failed.
        case notOpened = 7
    }

    public static let script = """
        pid=$1 tenths=$2 app=$3 new=$4 backup=$5 stage=$6 opener=$7
        waited=0
        while kill -0 "$pid" 2>/dev/null; do
            if [ "$waited" -ge "$tenths" ]; then rm -rf "$stage"; exit 3; fi
            sleep 0.1
            waited=$((waited + 1))
        done
        if ! mv "$app" "$backup"; then rm -rf "$stage"; exit 4; fi
        if ! mv "$new" "$app"; then
            if mv "$backup" "$app"; then rm -rf "$stage"; exit 5; fi
            exit 6
        fi
        "$opener" "$app"
        opened=$?
        rm -rf "$stage"
        if [ "$opened" -ne 0 ]; then exit 7; fi
        exit 0
        """

    /// Arguments for `shell`. The installed app is opened by its path, not by
    /// bundle ID, which could pick another copy on the Mac.
    public static func arguments(_ update: PreparedUpdate, waitingFor pid: Int32, wait: Duration = exitWait, opener: String = opener) -> [String] {
        let tenths = wait.components.seconds * 10 + wait.components.attoseconds / 100_000_000_000_000_000
        return ["-c", script, name, String(pid), String(tenths), update.installed, update.newBundle, update.backup, update.stage, opener]
    }
}

/// Why the panel says an install did not happen.
public enum UpdateProblem: Equatable, Sendable {
    /// Stopped in this run, before anything was replaced.
    case stopped(SelfUpdateFailure)
    /// Found at the next launch: the app is still not this version.
    case notInstalled(ReleaseVersion)
}

/// What the next launch makes of the version an install was started for.
public enum UpdateAftermath: Equatable, Sendable {
    /// No install was started.
    case none
    case installed(ReleaseVersion)
    /// This app is not that version: the swap did not happen.
    case notInstalled(ReleaseVersion)

    public static func after(pending: ReleaseVersion?, current: ReleaseVersion?) -> UpdateAftermath {
        guard let pending else { return .none }
        return current == pending ? .installed(pending) : .notInstalled(pending)
    }
}

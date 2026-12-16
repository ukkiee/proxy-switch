import CryptoKit
import Foundation
import Testing
@testable import ProxySwitchApplication

/// The waiter script run for real by /bin/sh on folders in a temporary
/// directory whose names hold spaces, quotes and a $: the paths travel as
/// arguments, so none of them can change what the script does.
@Suite struct UpdateSwapTests {
    private struct Rig {
        let root: String
        let installed: String
        let update: PreparedUpdate
        let opened: String
        let opener: String

        init() throws {
            let base = FileManager.default.temporaryDirectory.appendingPathComponent("UpdateSwapTests-\(UUID().uuidString)").path
            root = base + "/Apps $(touch pwned) 'q\""
            installed = root + "/Proxy Switch.app"
            let stage = root + "/.proxy-switch-update.abc"
            update = PreparedUpdate(version: ReleaseVersion(tag: "3.2.0")!, installed: installed, stage: stage, newBundle: stage + "/Proxy Switch.app",
                                    backup: stage + "/previous.app")
            opened = base + "/opened.txt"
            opener = base + "/fake open"
            let files = FileManager.default
            try files.createDirectory(atPath: installed, withIntermediateDirectories: true)
            try Data("old".utf8).write(to: URL(fileURLWithPath: installed + "/version"))
            try files.createDirectory(atPath: update.newBundle, withIntermediateDirectories: true)
            try Data("new".utf8).write(to: URL(fileURLWithPath: update.newBundle + "/version"))
            // Records what it was asked to open, one line per call.
            try Data("#!/bin/sh\nprintf '%s\\n' \"$1\" >> \"$(dirname \"$0\")/opened.txt\"\n".utf8).write(to: URL(fileURLWithPath: opener))
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: opener)
        }

        var installedVersion: String? { try? String(contentsOfFile: installed + "/version", encoding: .utf8) }
        var openedPaths: [String] { ((try? String(contentsOfFile: opened, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }

        func remove() { try? FileManager.default.removeItem(atPath: (opened as NSString).deletingLastPathComponent) }

        /// Runs the script as the app would, waiting for \`pid\`.
        func swap(waitingFor pid: Int32, wait: Duration = .seconds(10)) throws -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: UpdateSwap.shell)
            process.arguments = UpdateSwap.arguments(update, waitingFor: pid, wait: wait, opener: opener)
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }
    }

    /// A process that ends after \`seconds\`; Foundation reaps it, so kill -0 sees it gone.
    private func sleeper(_ seconds: String) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = [seconds]
        try process.run()
        return process
    }

    @Test func theNewBundleReplacesTheOldOnceTheAppHasEndedAndIsOpenedByPath() throws {
        let rig = try Rig()
        defer { rig.remove() }
        let app = try sleeper("0.3")
        let exit = try rig.swap(waitingFor: app.processIdentifier)
        #expect(exit == UpdateSwap.Exit.swapped.rawValue)
        #expect(!app.isRunning)
        #expect(rig.installedVersion == "new")
        #expect(rig.openedPaths == [rig.installed])
        #expect(!FileManager.default.fileExists(atPath: rig.update.stage))
        #expect(!FileManager.default.fileExists(atPath: rig.root + "/pwned"))
        #expect(!FileManager.default.fileExists(atPath: "pwned"))
    }

    @Test func aNewBundleThatCannotMoveInPutsTheOldOneBack() throws {
        let rig = try Rig()
        defer { rig.remove() }
        try FileManager.default.removeItem(atPath: rig.update.newBundle)
        let exit = try rig.swap(waitingFor: try sleeper("0.1").processIdentifier)
        #expect(exit == UpdateSwap.Exit.restored.rawValue)
        #expect(rig.installedVersion == "old")
        #expect(rig.openedPaths.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: rig.update.backup))
    }

    @Test func anAppThatDoesNotEndInTimeIsLeftAsItWas() throws {
        let rig = try Rig()
        defer { rig.remove() }
        let app = try sleeper("30")
        defer { app.terminate() }
        let exit = try rig.swap(waitingFor: app.processIdentifier, wait: .milliseconds(300))
        #expect(exit == UpdateSwap.Exit.appStillRunning.rawValue)
        #expect(app.isRunning)
        #expect(rig.installedVersion == "old")
        #expect(rig.openedPaths.isEmpty)
    }

    @Test func theWaitIsLongerThanQuittingMayTake() {
        #expect(UpdateSwap.exitWait > ControlConstants.quitWait)
        let update = PreparedUpdate(version: ReleaseVersion(tag: "3.2.0")!, installed: "/a", stage: "/s", newBundle: "/s/n", backup: "/s/b")
        let arguments = UpdateSwap.arguments(update, waitingFor: 42, wait: .milliseconds(2500))
        #expect(Array(arguments.dropFirst(3)) == ["42", "25", "/a", "/s/n", "/s/b", "/s", UpdateSwap.opener])
    }
}

/// The preparation over fakes: whatever fails, the download folder goes and
/// a mounted image is detached.
@Suite struct SelfUpdatePreparerTests {
    private let version = ReleaseVersion(tag: "v3.2.0")!
    private let image = Data("disk image".utf8)
    private let key = Curve25519.Signing.PrivateKey()

    private func package(signature: Data) throws -> UpdatePackage {
        func digest(_ data: Data) -> String { "sha256:" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
        let base = "https://github.com/ukkiee/proxy-switch/releases/download/v3.2.0/"
        return try UpdatePackage.select([
            ReleaseAsset(name: "ProxySwitch-3.2.0.dmg", size: image.count, digest: digest(image), url: base + "ProxySwitch-3.2.0.dmg"),
            ReleaseAsset(name: "ProxySwitch-3.2.0.dmg.sig", size: signature.count, digest: digest(signature), url: base + "ProxySwitch-3.2.0.dmg.sig"),
        ], version: version).get()
    }

    private func rig(signedBy signer: Curve25519.Signing.PrivateKey, hdiutil attach: Int32 = 0)
        throws -> (SelfUpdatePreparer, UpdatePackage, FolderFiles, RecordingCommands) {
        let signature = Data(try signer.signature(for: image).base64EncodedString().utf8)
        let package = try package(signature: signature)
        let files = try FolderFiles()
        let commands = RecordingCommands(attachExit: attach)
        let downloader = ServedFiles(bodies: [package.diskImage.url: image, package.signature.url: signature])
        let preparer = SelfUpdatePreparer(downloader: downloader, files: files, commands: commands, current: ReleaseVersion(tag: "3.1.0")!,
                                          publicKey: key.publicKey)
        return (preparer, package, files, commands)
    }

    @Test func aForgedDownloadIsNeverMounted() async throws {
        let (preparer, package, files, commands) = try rig(signedBy: Curve25519.Signing.PrivateKey())
        defer { files.removeAll() }
        let result = await preparer.prepare(version: version, package: package, bundlePath: files.app) { _ in }
        #expect(result == .failure(.verify(.signatureInvalid)))
        #expect(commands.calls.isEmpty)
        #expect(files.leftInTemporary.isEmpty)
    }

    @Test func aMountedImageWithoutTheAppIsDetachedAndTheDownloadRemoved() async throws {
        let (preparer, package, files, commands) = try rig(signedBy: key)
        defer { files.removeAll() }
        let result = await preparer.prepare(version: version, package: package, bundlePath: files.app) { _ in }
        #expect(result == .failure(.bundle(.missing)))
        #expect(commands.calls.map { $0.prefix(2).joined(separator: " ") } == ["/usr/bin/hdiutil attach", "/usr/bin/hdiutil detach"])
        #expect(files.leftInTemporary.isEmpty)
    }

    @Test func aFailedMountIsReportedAndCleanedUp() async throws {
        let (preparer, package, files, commands) = try rig(signedBy: key, hdiutil: 1)
        defer { files.removeAll() }
        let result = await preparer.prepare(version: version, package: package, bundlePath: files.app) { _ in }
        guard case .failure(.mount) = result else { Issue.record("\(result)"); return }
        #expect(commands.calls.count == 1)
        #expect(files.leftInTemporary.isEmpty)
    }
}

/// Real files under one temporary folder: an installed app and a temporary directory.
private final class FolderFiles: UpdateFiles, @unchecked Sendable {
    let root: String
    let app: String
    let temporaryDirectory: String

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SelfUpdatePreparerTests-\(UUID().uuidString)").path
        app = root + "/Applications/Proxy Switch.app"
        temporaryDirectory = root + "/tmp"
        try FileManager.default.createDirectory(atPath: app, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: temporaryDirectory, withIntermediateDirectories: true)
    }

    var leftInTemporary: [String] { (try? FileManager.default.contentsOfDirectory(atPath: temporaryDirectory)) ?? ["unreadable"] }
    func removeAll() { try? FileManager.default.removeItem(atPath: root) }

    func makeUniqueFolder(in parent: String, prefix: String) throws(UpdateFilesFailure) -> String {
        let path = parent + "/" + prefix + UUID().uuidString
        do { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false) } catch {
            throw UpdateFilesFailure(path: path, reason: "\(error)")
        }
        return path
    }

    func makeFolder(_ path: String) throws(UpdateFilesFailure) {
        do { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false) } catch {
            throw UpdateFilesFailure(path: path, reason: "\(error)")
        }
    }

    func read(_ path: String, limit: Int) throws(UpdateFilesFailure) -> Data {
        guard let data = FileManager.default.contents(atPath: path), data.count <= limit else { throw UpdateFilesFailure(path: path, reason: "unreadable") }
        return data
    }

    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
    func isWritable(_ path: String) -> Bool { FileManager.default.isWritableFile(atPath: path) }
    func remove(_ path: String) { try? FileManager.default.removeItem(atPath: path) }
}

private struct ServedFiles: UpdateDownloader {
    let bodies: [URL: Data]

    func download(_ file: UpdateFile, to destination: String) async -> Result<Void, UpdateDownloadFailure> {
        guard let body = bodies[file.url] else { return .failure(.status(404)) }
        return FileManager.default.createFile(atPath: destination, contents: body) ? .success(()) : .failure(.file(destination))
    }
}

/// hdiutil attach answers \`attachExit\` and mounts nothing; every other command succeeds.
private final class RecordingCommands: CommandRunner, @unchecked Sendable {
    let attachExit: Int32
    private let lock = NSLock()
    private var recorded: [[String]] = []

    init(attachExit: Int32) {
        self.attachExit = attachExit
    }

    var calls: [[String]] { lock.withLock { recorded } }

    func run(_ executable: String, _ arguments: [String], deadline: Duration) async throws(CommandFailure) -> CommandOutput {
        lock.withLock { recorded.append([executable] + arguments) }
        if executable.hasSuffix("hdiutil"), arguments.first == "attach" { return CommandOutput(exitCode: attachExit, stdout: "", stderr: "attach failed") }
        return CommandOutput(exitCode: 0, stdout: "")
    }
}

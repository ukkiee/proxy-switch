import CryptoKit
import Foundation
import Testing
@testable import ProxySwitchApplication

/// The checks answer Result<Void, _>, which is not Equatable on its own.
extension Result where Success == Void, Failure: Equatable {
    static func == (a: Self, b: Self) -> Bool {
        switch (a, b) {
        case (.success, .success): true
        case (.failure(let x), .failure(let y)): x == y
        default: false
        }
    }
}

/// Install and Relaunch: which release files are taken, how a download is
/// checked, which bundle may replace the app, and the waiter that swaps them.
@Suite struct SelfUpdateTests {
    private let version = ReleaseVersion(tag: "v3.2.0")!
    private let base = "https://github.com/ukkiee/proxy-switch/releases/download/v3.2.0/"
    private let diskImage = Data("disk image bytes".utf8)

    private func digest(_ data: Data) -> String {
        "sha256:" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func asset(_ name: String, _ data: Data, url: String? = nil, size: Int? = nil, digest: String?? = nil) -> ReleaseAsset {
        ReleaseAsset(name: name, size: size ?? data.count, digest: digest ?? self.digest(data), url: url ?? base + name)
    }

    private func signatureFile(_ key: Curve25519.Signing.PrivateKey, over data: Data) throws -> Data {
        Data((try key.signature(for: data).base64EncodedString() + "\n").utf8)
    }

    private func package(signature: Data) throws -> UpdatePackage {
        try UpdatePackage.select([asset("ProxySwitch-3.2.0.dmg", diskImage), asset("ProxySwitch-3.2.0.dmg.sig", signature)], version: version).get()
    }

    // MARK: Choosing the files

    @Test func theDiskImageAndItsSignatureForTheTaggedVersionAreTaken() throws {
        let signature = Data("sig".utf8)
        let chosen = try package(signature: signature)
        #expect(chosen.diskImage.url.absoluteString == base + "ProxySwitch-3.2.0.dmg")
        #expect(chosen.diskImage.size == diskImage.count)
        #expect(chosen.diskImage.sha256 == Data(SHA256.hash(data: diskImage)))
        #expect(chosen.signature.url.absoluteString == base + "ProxySwitch-3.2.0.dmg.sig")
        // Kept and read back through the same rule.
        #expect(try UpdatePackage.select(chosen.assets, version: version).get() == chosen)
    }

    @Test func anyMissingOrOddFileLeavesOnlyTheReleasePage() {
        let sig = Data("sig".utf8)
        let disk = asset("ProxySwitch-3.2.0.dmg", diskImage)
        let signature = asset("ProxySwitch-3.2.0.dmg.sig", sig)
        let cases: [([ReleaseAsset], UpdatePackageRefusal)] = [
            ([asset("ProxySwitch-3.1.0.dmg", diskImage), signature], .missing(.diskImage)),
            ([asset("ProxySwitch-3.2.0.DMG", diskImage), signature], .missing(.diskImage)),
            ([disk], .missing(.signature)),
            ([disk, disk, signature], .duplicate(.diskImage)),
            ([asset("ProxySwitch-3.2.0.dmg", diskImage, digest: .some(nil)), signature], .noDigest(.diskImage)),
            ([asset("ProxySwitch-3.2.0.dmg", diskImage, digest: "md5:abc"), signature], .noDigest(.diskImage)),
            ([disk, asset("ProxySwitch-3.2.0.dmg.sig", sig, digest: "sha256:" + String(repeating: "g", count: 64))], .noDigest(.signature)),
            ([asset("ProxySwitch-3.2.0.dmg", diskImage, size: 0), signature], .noSize(.diskImage)),
            ([asset("ProxySwitch-3.2.0.dmg", diskImage, size: UpdateFileRole.diskImage.byteLimit + 1), signature], .tooLarge(.diskImage)),
            ([disk, asset("ProxySwitch-3.2.0.dmg.sig", sig, size: UpdateFileRole.signature.byteLimit + 1)], .tooLarge(.signature)),
            ([asset("ProxySwitch-3.2.0.dmg", diskImage, url: "http://github.com/ukkiee/proxy-switch/releases/download/v3.2.0/ProxySwitch-3.2.0.dmg"),
              signature], .addressNotAllowed(.diskImage)),
            ([asset("ProxySwitch-3.2.0.dmg", diskImage, url: "https://example.com/ukkiee/proxy-switch/releases/download/v3.2.0/ProxySwitch-3.2.0.dmg"),
              signature], .addressNotAllowed(.diskImage)),
            ([asset("ProxySwitch-3.2.0.dmg", diskImage, url: "https://github.com/someone/proxy-switch/releases/download/v3.2.0/ProxySwitch-3.2.0.dmg"),
              signature], .addressNotAllowed(.diskImage)),
            ([asset("ProxySwitch-3.2.0.dmg", diskImage, url: base + "Other.dmg"), signature], .addressNotAllowed(.diskImage)),
            ([disk, asset("ProxySwitch-3.2.0.dmg.sig", sig, url: base + "ProxySwitch-3.2.0.dmg.sig?x=1")], .addressNotAllowed(.signature)),
            ([disk, asset("ProxySwitch-3.2.0.dmg.sig", sig, url: "https://github.com/ukkiee/proxy-switch/releases/download/%2e%2e/ProxySwitch-3.2.0.dmg.sig")],
             .addressNotAllowed(.signature)),
        ]
        for (assets, refusal) in cases {
            #expect(UpdatePackage.select(assets, version: version) == .failure(refusal), "\(refusal)")
        }
    }

    @Test func theCheckReadsTheFilesButAnOddListCostsOnlyTheInstallButton() throws {
        func outcome(_ assets: Any) throws -> UpdateCheckOutcome {
            let body = try JSONSerialization.data(withJSONObject: ["tag_name": "v3.2.0", "html_url": "https://github.com/ukkiee/proxy-switch/releases/tag/v3.2.0",
                                                                   "assets": assets])
            return UpdateCheck.outcome(of: .success(ReleaseReply(status: 200, body: body)), current: ReleaseVersion(tag: "3.1.0")!)
        }
        let listed: [[String: Any]] = [
            ["name": "ProxySwitch-3.2.0.dmg", "size": diskImage.count, "digest": digest(diskImage), "browser_download_url": base + "ProxySwitch-3.2.0.dmg"],
            ["name": "ProxySwitch-3.2.0.dmg.sig", "size": 3, "digest": digest(Data("sig".utf8)), "browser_download_url": base + "ProxySwitch-3.2.0.dmg.sig"],
        ]
        guard case .newer(let release) = try outcome(listed) else { Issue.record("not newer"); return }
        #expect(release.package?.diskImage.name == "ProxySwitch-3.2.0.dmg")
        guard case .newer(let odd) = try outcome([["name": 3]]) else { Issue.record("an odd asset list lost the notice"); return }
        #expect(odd.package == nil)
    }

    @Test func downloadsFollowRedirectsOnlyToGitHubsReleaseHostsOverHTTPS() {
        #expect(UpdatePackage.followsRedirect(to: URL(string: "https://release-assets.githubusercontent.com/github-production-release-asset/1/2?sig=x")))
        #expect(UpdatePackage.followsRedirect(to: URL(string: "https://objects.githubusercontent.com/a")))
        #expect(!UpdatePackage.followsRedirect(to: URL(string: "http://release-assets.githubusercontent.com/a")))
        #expect(!UpdatePackage.followsRedirect(to: URL(string: "https://release-assets.githubusercontent.com.example.com/a")))
        #expect(!UpdatePackage.followsRedirect(to: URL(string: "https://user@objects.githubusercontent.com/a")))
        #expect(!UpdatePackage.followsRedirect(to: URL(string: "https://objects.githubusercontent.com:8443/a")))
    }

    // MARK: Checking the download

    @Test func onlyTheListedBytesSignedByTheAppsKeyPass() throws {
        let key = Curve25519.Signing.PrivateKey()
        let good = try signatureFile(key, over: diskImage)
        let chosen = try package(signature: good)
        #expect(UpdateVerify.check(diskImage: diskImage, signatureFile: good, package: chosen, publicKey: key.publicKey) == .success(()))

        // One more byte: the size the release listed no longer matches.
        #expect(UpdateVerify.check(diskImage: diskImage + Data([0]), signatureFile: good, package: chosen, publicKey: key.publicKey) == .failure(.size(.diskImage)))
        // Same size, other bytes.
        var flipped = diskImage
        flipped[0] ^= 1
        #expect(UpdateVerify.check(diskImage: flipped, signatureFile: good, package: chosen, publicKey: key.publicKey) == .failure(.digest(.diskImage)))

        // The listed digest matches a forged disk image, and its signature was made by another key.
        let forger = Curve25519.Signing.PrivateKey()
        let forged = try signatureFile(forger, over: diskImage)
        #expect(UpdateVerify.check(diskImage: diskImage, signatureFile: forged, package: try package(signature: forged), publicKey: key.publicKey)
            == .failure(.signatureInvalid))
        // The app's key, but over other bytes.
        let other = try signatureFile(key, over: Data("other".utf8))
        #expect(UpdateVerify.check(diskImage: diskImage, signatureFile: other, package: try package(signature: other), publicKey: key.publicKey)
            == .failure(.signatureInvalid))
        // A good file checked against another key.
        #expect(UpdateVerify.check(diskImage: diskImage, signatureFile: good, package: chosen, publicKey: forger.publicKey) == .failure(.signatureInvalid))

        for unreadable in [Data("not base64!".utf8), Data(Data(count: 32).base64EncodedString().utf8),
                           Data((try key.signature(for: diskImage).base64EncodedString() + "\nmore").utf8)] {
            #expect(UpdateVerify.check(diskImage: diskImage, signatureFile: unreadable, package: try package(signature: unreadable),
                                       publicKey: key.publicKey) == .failure(.signatureUnreadable))
        }
    }

    @Test func theAppsKeyIsAnEd25519Key() {
        #expect(UpdateTrust.publicKey.rawRepresentation.base64EncodedString() == UpdateTrust.publicKeyBase64)
    }

    // MARK: The bundle in the disk image

    private func plist(id: String? = ControlConstants.appBundleID, version: String? = "3.2.0") throws -> Data {
        var info: [String: Any] = [:]
        if let id { info["CFBundleIdentifier"] = id }
        if let version { info["CFBundleShortVersionString"] = version }
        return try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    }

    @Test func onlyThisAppAtTheTaggedNewerVersionIsInstalled() throws {
        let current = ReleaseVersion(tag: "3.1.0")!
        #expect(UpdateBundle.check(infoPlist: try plist(), expected: version, current: current) == .success(()))
        #expect(UpdateBundle.check(infoPlist: try plist(id: "app.example.Other"), expected: version, current: current) == .failure(.bundleID("app.example.Other")))
        #expect(UpdateBundle.check(infoPlist: try plist(id: nil), expected: version, current: current) == .failure(.bundleID(nil)))
        #expect(UpdateBundle.check(infoPlist: try plist(version: "3.2.1"), expected: version, current: current) == .failure(.version("3.2.1")))
        #expect(UpdateBundle.check(infoPlist: try plist(version: "3.0.0"), expected: ReleaseVersion(tag: "3.0.0")!, current: current)
            == .failure(.notNewer(ReleaseVersion(tag: "3.0.0")!)))
        #expect(UpdateBundle.check(infoPlist: Data("{".utf8), expected: version, current: current) == .failure(.unreadable))
    }

    // scripts/bundle.sh names the bundle; the install looks for that name in the disk image.
    @Test func theBundleNameIsTheOneTheBundleScriptMakes() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: root.appendingPathComponent("scripts/bundle.sh"), encoding: .utf8)
        let name = UpdateBundle.name.replacingOccurrences(of: ".app", with: "")
        #expect(script.components(separatedBy: "\n").contains("name=\"\(name)\""))
    }

    // MARK: Where the app runs

    @Test func anAppThatCannotBeRenamedInPlaceIsNotInstalledOver() {
        let app = "/Applications/Proxy Switch.app"
        #expect(UpdatePlace.check(bundlePath: app, isWritable: { _ in true }) == .success(()))
        #expect(UpdatePlace.check(bundlePath: "/private/var/folders/x/T/AppTranslocation/ABC/d/Proxy Switch.app", isWritable: { _ in true })
            == .failure(.translocated))
        #expect(UpdatePlace.check(bundlePath: app, isWritable: { $0 != "/Applications" }) == .failure(.folderNotWritable))
        #expect(UpdatePlace.check(bundlePath: app, isWritable: { $0 != app }) == .failure(.appNotWritable))
        #expect(UpdatePlace.check(bundlePath: "/Users/someone/proxy-switch/.build/debug", isWritable: { _ in true }) == .failure(.notAnApp))
    }

    // MARK: The next launch

    @Test func theNextLaunchTellsWhetherTheSwapHappened() {
        let older = ReleaseVersion(tag: "3.1.0")!
        #expect(UpdateAftermath.after(pending: version, current: ReleaseVersion(tag: "3.2")!) == .installed(version))
        #expect(UpdateAftermath.after(pending: version, current: older) == .notInstalled(version))
        #expect(UpdateAftermath.after(pending: version, current: nil) == .notInstalled(version))
        #expect(UpdateAftermath.after(pending: nil, current: older) == .none)
    }
}

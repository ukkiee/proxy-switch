import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import Testing

@Suite struct CLIInstallTests {
    let home = "/Users/me"
    let target = "/Applications/Proxy Switch.app/Contents/MacOS/pxs"

    func installer(_ links: FakeLinks, path: String) -> CLIInstaller {
        CLIInstaller(home: home, path: path, target: target, bundleBin: "/Applications/Proxy Switch.app/Contents/Resources/bin", files: links)
    }

    @Test func theFirstCandidateOnPathAndWritableIsChosen() {
        let links = FakeLinks()
        links.writable = ["/opt/homebrew/bin", "/Users/me/.local/bin", "/Users/me/bin"]
        // ~/.local/bin is writable but not on PATH; candidate order, not PATH order, decides the rest.
        let plan = installer(links, path: "/Users/me/bin:/usr/bin:/opt/homebrew/bin/").plan()
        #expect(plan == .install(folder: "/opt/homebrew/bin", create: ["/opt/homebrew/bin/pxs", "/opt/homebrew/bin/proxy-switch"],
                                 alreadyOurs: [], taken: []))
        #expect(installer(links, path: "~/.local/bin:/usr/bin").plan()
            == .install(folder: "/Users/me/.local/bin", create: ["/Users/me/.local/bin/pxs", "/Users/me/.local/bin/proxy-switch"],
                        alreadyOurs: [], taken: []))
    }

    @Test func aFolderThatIsNotWritableIsPassedOver() {
        let links = FakeLinks()
        links.writable = ["/usr/local/bin"]
        guard case .install(let folder, _, _, _) = installer(links, path: "/opt/homebrew/bin:/usr/local/bin").plan() else {
            Issue.record("expected a folder")
            return
        }
        #expect(folder == "/usr/local/bin")
    }

    @Test func withNoFolderTheShellLineIsQuoted() {
        let links = FakeLinks()
        let plan = installer(links, path: "/usr/bin:/bin").plan()
        #expect(plan == .noFolder(shellLine: "export PATH=\"/Applications/Proxy Switch.app/Contents/Resources/bin:$PATH\""))
        let odd = CLIInstaller(home: home, path: "", target: target, bundleBin: "/tmp/a\"b$c", files: links)
        #expect(odd.shellLine == "export PATH=\"/tmp/a\\\"b\\$c:$PATH\"")
        #expect(installer(links, path: "/usr/bin").install().shellLine != nil)
        #expect(links.created.isEmpty)
    }

    @Test func somethingElseUnderOurNameIsNeverOverwritten() {
        let links = FakeLinks()
        links.writable = ["/Users/me/.local/bin"]
        links.entries["/Users/me/.local/bin/pxs"] = .other
        links.entries["/Users/me/.local/bin/proxy-switch"] = .link(to: "/usr/local/lib/other-tool")
        let result = installer(links, path: "/Users/me/.local/bin").install()
        #expect(result.linked.isEmpty)
        #expect(result.taken == ["/Users/me/.local/bin/pxs", "/Users/me/.local/bin/proxy-switch"])
        #expect(links.created.isEmpty)
        #expect(links.entries["/Users/me/.local/bin/pxs"] == .other)
    }

    @Test func aNameTakenBetweenPlanAndCreateIsLeftAlone() {
        let links = FakeLinks()
        links.writable = ["/Users/me/.local/bin"]
        links.takenAtCreation = ["/Users/me/.local/bin/pxs"]
        let result = installer(links, path: "/Users/me/.local/bin").install()
        #expect(result.linked == ["/Users/me/.local/bin/proxy-switch"])
        #expect(result.taken == ["/Users/me/.local/bin/pxs"])
    }

    // Another app may bundle its own pxs; only this app's bundle ID makes a link ours.
    @Test func anotherAppsBundledPxsIsNeitherKeptNorRemoved() {
        let links = FakeLinks()
        links.writable = ["/Users/me/.local/bin"]
        links.entries["/Users/me/.local/bin/pxs"] = .link(to: "/Applications/Other Tool.app/Contents/MacOS/pxs")
        links.bundleIDs["/Applications/Other Tool.app"] = "com.example.othertool"
        links.entries["/usr/local/bin/proxy-switch"] = .link(to: "/Applications/Unreadable.app/Contents/MacOS/pxs")
        let sut = installer(links, path: "/Users/me/.local/bin")
        #expect(sut.install().taken == ["/Users/me/.local/bin/pxs"])
        // Only the link this install made goes.
        #expect(sut.uninstall() == ["/Users/me/.local/bin/proxy-switch"])
        #expect(links.entries["/Users/me/.local/bin/pxs"] == .link(to: "/Applications/Other Tool.app/Contents/MacOS/pxs"))
        #expect(links.entries["/usr/local/bin/proxy-switch"] != nil)
    }

    @Test func ourLinksAreKeptOnInstallAndAloneRemovedOnUninstall() {
        let links = FakeLinks()
        links.writable = ["/Users/me/.local/bin"]
        links.entries["/Users/me/.local/bin/pxs"] = .link(to: "/Users/me/Downloads/Proxy Switch.app/Contents/MacOS/pxs")
        links.bundleIDs["/Users/me/Downloads/Proxy Switch.app"] = ControlConstants.appBundleID
        links.entries["/opt/homebrew/bin/proxy-switch"] = .link(to: "/opt/homebrew/Cellar/other/bin/proxy-switch")
        let sut = installer(links, path: "/Users/me/.local/bin")
        let result = sut.install()
        #expect(result.linked == ["/Users/me/.local/bin/pxs", "/Users/me/.local/bin/proxy-switch"])
        #expect(links.created == ["/Users/me/.local/bin/proxy-switch"])
        #expect(sut.installedFolder() == "/Users/me/.local/bin")
        #expect(sut.uninstall() == ["/Users/me/.local/bin/pxs", "/Users/me/.local/bin/proxy-switch"])
        #expect(links.entries["/opt/homebrew/bin/proxy-switch"] != nil)
        #expect(sut.installedFolder() == nil)
    }
}

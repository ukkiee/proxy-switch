import Foundation
@testable import ProxySwitchApplication
import ProxySwitchCore
import Testing

/// Stands in for the login shell and for osascript. The password prompt's
/// effect on the folder is `onPrompt`, given the script's argv.
final class FakeShellAndPrompt: CommandRunner, @unchecked Sendable {
    private let lock = NSLock()
    var login: Result<CommandOutput, CommandFailure>
    /// What osascript prints: "ok", or "error<TAB>number<TAB>message".
    var promptAnswer = "ok"
    var onPrompt: (([String]) -> Void)?
    private(set) var calls: [(executable: String, arguments: [String])] = []

    init(loginPATH: String = "/usr/bin:/bin") {
        login = .success(CommandOutput(exitCode: 0, stdout: LoginShellPATHReader.marker + "\n" + loginPATH + "\n"))
    }

    var shellCalls: [[String]] { lock.withLock { calls.filter { $0.executable != PasswordLinkRunner.osascript }.map(\.arguments) } }
    var promptCalls: [[String]] { lock.withLock { calls.filter { $0.executable == PasswordLinkRunner.osascript }.map(\.arguments) } }

    /// The script's argv: what follows the "-e" lines.
    static func argv(_ arguments: [String]) -> [String] {
        var index = 0
        while index + 1 < arguments.count, arguments[index] == "-e" { index += 2 }
        return Array(arguments[index...])
    }

    func run(_ executable: String, _ arguments: [String], deadline: Duration) async throws(CommandFailure) -> CommandOutput {
        let (login, answer, effect) = lock.withLock {
            calls.append((executable, arguments))
            return (self.login, promptAnswer, onPrompt)
        }
        guard executable == PasswordLinkRunner.osascript else { return try login.get() }
        effect?(Self.argv(arguments))
        return CommandOutput(exitCode: 0, stdout: answer + "\n")
    }
}

@Suite struct CLIInstallTests {
    let home = "/Users/me"
    let target = "/Applications/Proxy Switch.app/Contents/MacOS/pxs"
    /// What launchd hands an app opened from Finder, the Dock or a login item.
    static let launchdPATH = "/usr/bin:/bin:/usr/sbin:/sbin"

    func installer(_ links: FakeLinks, path: String, commands: FakeShellAndPrompt = FakeShellAndPrompt(), target: String? = nil) -> CLIInstaller {
        CLIInstaller(home: home, path: path, target: target ?? self.target, bundleBin: "/Applications/Proxy Switch.app/Contents/Resources/bin",
                     files: links, loginShell: LoginShellPATHReader(commands: commands, userShell: "/bin/zsh", files: links),
                     passwordLinks: PasswordLinkRunner(commands: commands))
    }

    /// The prompt as osascript would run it: makes each missing link, deletes each given link.
    func performing(_ links: FakeLinks) -> ([String]) -> Void {
        { argv in
            if argv.count >= 3, argv[2] == CLIInstaller.passwordFolder {
                for link in argv.dropFirst(3) where links.entry(at: link) == .absent { links.set(link, .link(to: argv[1])) }
            } else {
                for link in argv.dropFirst() { if case .link = links.entry(at: link) { links.set(link, nil) } }
            }
        }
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

    @Test func withNoFolderTheShellLineIsQuoted() async {
        let links = FakeLinks()
        let plan = installer(links, path: "/usr/bin:/bin").plan()
        #expect(plan == .noFolder(shellLine: "export PATH=\"/Applications/Proxy Switch.app/Contents/Resources/bin:$PATH\""))
        let odd = CLIInstaller(home: home, path: "", target: target, bundleBin: "/tmp/a\"b$c", files: links,
                               loginShell: LoginShellPATHReader(commands: FakeShellAndPrompt(), userShell: nil, files: links),
                               passwordLinks: PasswordLinkRunner(commands: FakeShellAndPrompt()))
        #expect(odd.shellLine == "export PATH=\"/tmp/a\\\"b\\$c:$PATH\"")
        #expect(await installer(links, path: "/usr/bin").install(passwordPrompt: "").shellLine != nil)
        #expect(links.created.isEmpty)
    }

    @Test func somethingElseUnderOurNameIsNeverOverwritten() async {
        let links = FakeLinks()
        links.writable = ["/Users/me/.local/bin"]
        links.entries["/Users/me/.local/bin/pxs"] = .other
        links.entries["/Users/me/.local/bin/proxy-switch"] = .link(to: "/usr/local/lib/other-tool")
        let result = await installer(links, path: "/Users/me/.local/bin").install(passwordPrompt: "")
        #expect(result.linked.isEmpty)
        #expect(result.taken == ["/Users/me/.local/bin/pxs", "/Users/me/.local/bin/proxy-switch"])
        #expect(links.created.isEmpty)
        #expect(links.entries["/Users/me/.local/bin/pxs"] == .other)
    }

    @Test func aNameTakenBetweenPlanAndCreateIsLeftAlone() async {
        let links = FakeLinks()
        links.writable = ["/Users/me/.local/bin"]
        links.takenAtCreation = ["/Users/me/.local/bin/pxs"]
        let result = await installer(links, path: "/Users/me/.local/bin").install(passwordPrompt: "")
        #expect(result.linked == ["/Users/me/.local/bin/proxy-switch"])
        #expect(result.taken == ["/Users/me/.local/bin/pxs"])
    }

    // Another app may bundle its own pxs; only this app's bundle ID makes a link ours.
    @Test func anotherAppsBundledPxsIsNeitherKeptNorRemoved() async {
        let links = FakeLinks()
        links.writable = ["/Users/me/.local/bin"]
        links.entries["/Users/me/.local/bin/pxs"] = .link(to: "/Applications/Other Tool.app/Contents/MacOS/pxs")
        links.bundleIDs["/Applications/Other Tool.app"] = "com.example.othertool"
        links.entries["/usr/local/bin/proxy-switch"] = .link(to: "/Applications/Unreadable.app/Contents/MacOS/pxs")
        let commands = FakeShellAndPrompt()
        let sut = installer(links, path: "/Users/me/.local/bin", commands: commands)
        #expect(await sut.install(passwordPrompt: "").taken == ["/Users/me/.local/bin/pxs"])
        // Only the link this install made goes.
        #expect(await sut.uninstall(passwordPrompt: "").removed == ["/Users/me/.local/bin/proxy-switch"])
        #expect(links.entries["/Users/me/.local/bin/pxs"] == .link(to: "/Applications/Other Tool.app/Contents/MacOS/pxs"))
        #expect(links.entries["/usr/local/bin/proxy-switch"] != nil)
        // Not ours, so never handed to the password prompt either.
        #expect(commands.promptCalls.isEmpty)
    }

    @Test func ourLinksAreKeptOnInstallAndAloneRemovedOnUninstall() async {
        let links = FakeLinks()
        links.writable = ["/Users/me/.local/bin"]
        links.entries["/Users/me/.local/bin/pxs"] = .link(to: "/Users/me/Downloads/Proxy Switch.app/Contents/MacOS/pxs")
        links.bundleIDs["/Users/me/Downloads/Proxy Switch.app"] = ControlConstants.appBundleID
        links.entries["/opt/homebrew/bin/proxy-switch"] = .link(to: "/opt/homebrew/Cellar/other/bin/proxy-switch")
        let sut = installer(links, path: "/Users/me/.local/bin")
        let result = await sut.install(passwordPrompt: "")
        #expect(result.linked == ["/Users/me/.local/bin/pxs", "/Users/me/.local/bin/proxy-switch"])
        #expect(links.created == ["/Users/me/.local/bin/proxy-switch"])
        #expect(sut.installedFolder() == "/Users/me/.local/bin")
        #expect(await sut.uninstall(passwordPrompt: "").removed == ["/Users/me/.local/bin/pxs", "/Users/me/.local/bin/proxy-switch"])
        #expect(links.entries["/opt/homebrew/bin/proxy-switch"] != nil)
        #expect(sut.installedFolder() == nil)
    }

    // MARK: Where PATH comes from

    @Test func anAppOpenedFromFinderFindsTheFolderOnTheLoginShellsPATH() async {
        let links = FakeLinks()
        links.writable = ["/Users/me/.local/bin"]
        let commands = FakeShellAndPrompt(loginPATH: "/Users/me/.local/bin:/usr/local/bin:/usr/bin:/bin")
        let sut = installer(links, path: Self.launchdPATH, commands: commands)
        #expect(sut.plan() == .noFolder(shellLine: sut.shellLine))
        let result = await sut.install(passwordPrompt: "")
        #expect(result == CLIInstallResult(folder: "/Users/me/.local/bin", linked: ["/Users/me/.local/bin/pxs", "/Users/me/.local/bin/proxy-switch"],
                                           taken: [], failures: [], shellLine: nil, password: .notAsked))
        #expect(commands.shellCalls == [["-l", "-i", "-c", LoginShellPATHReader.command]])
        #expect(commands.promptCalls.isEmpty)
    }

    @Test func aWritableFolderOnTheAppsOwnPATHDoesNotRunTheLoginShell() async {
        let links = FakeLinks()
        links.writable = ["/Users/me/.local/bin"]
        let commands = FakeShellAndPrompt(loginPATH: "/opt/homebrew/bin")
        let sut = installer(links, path: "/Users/me/.local/bin:" + Self.launchdPATH, commands: commands)
        #expect(await sut.currentPlan() == sut.plan())
        _ = await sut.install(passwordPrompt: "")
        #expect(commands.shellCalls.isEmpty)
    }

    @Test func aLoginShellThatCannotRunGivesWayToZsh() async {
        let links = FakeLinks()
        let commands = FakeShellAndPrompt()
        _ = await LoginShellPATHReader(commands: commands, userShell: "/usr/local/bin/missing-shell", files: links).read()
        links.executables = ["/opt/homebrew/bin/fish"]
        _ = await LoginShellPATHReader(commands: commands, userShell: "/opt/homebrew/bin/fish", files: links).read()
        #expect(commands.calls.map(\.executable) == [LoginShellPATHReader.fallbackShell, "/opt/homebrew/bin/fish"])
    }

    @Test(arguments: [
        Result<CommandOutput, CommandFailure>.failure(.timedOut(executable: "/bin/zsh", arguments: [], deadline: .seconds(5))),
        .failure(.launchFailed("no such file")),
        .success(CommandOutput(exitCode: 1, stdout: "")),
        .success(CommandOutput(exitCode: 0, stdout: "only noise\n/Users/me/.local/bin\n")),
    ])
    func anUnreadableLoginShellFallsBackToEtcPaths(login: Result<CommandOutput, CommandFailure>) async {
        let links = FakeLinks()
        links.writable = ["/opt/homebrew/bin", "/Users/me/.local/bin"]
        let commands = FakeShellAndPrompt()
        commands.login = login
        let sut = installer(links, path: Self.launchdPATH, commands: commands)
        if case .read = await LoginShellPATHReader(commands: commands, userShell: nil, files: links).read() {
            Issue.record("expected unreadable")
        }
        // Nothing listed: still the shell line, never a password.
        #expect(await sut.currentPlan() == .noFolder(shellLine: sut.shellLine))
        links.texts["/etc/paths"] = "/usr/local/bin\n/usr/bin\n\n"
        #expect(await sut.currentPlan()
            == .installWithPassword(folder: "/usr/local/bin", create: ["/usr/local/bin/pxs", "/usr/local/bin/proxy-switch"], alreadyOurs: [], taken: []))
        links.texts["/etc/paths.d/50-homebrew"] = " /opt/homebrew/bin \n"
        #expect(await sut.currentPlan()
            == .install(folder: "/opt/homebrew/bin", create: ["/opt/homebrew/bin/pxs", "/opt/homebrew/bin/proxy-switch"], alreadyOurs: [], taken: []))
    }

    @Test func theLineAfterTheMarkerIsThePATHWhateverCameBefore() async {
        let links = FakeLinks()
        let commands = FakeShellAndPrompt()
        commands.login = .success(CommandOutput(exitCode: 0, stdout: "Last login\n\u{1B}]7;file://\u{07}" + LoginShellPATHReader.marker + "\n/a:/b\n"))
        #expect(await LoginShellPATHReader(commands: commands, userShell: nil, files: links).read() == .read("/a:/b"))
    }

    // MARK: The password folder

    @Test func withNoWritableFolderUsrLocalBinOnPATHIsMadeWithThePassword() async {
        let links = FakeLinks()
        let commands = FakeShellAndPrompt(loginPATH: "/Users/me/.local/bin:/usr/local/bin:/usr/bin")
        commands.onPrompt = performing(links)
        let sut = installer(links, path: Self.launchdPATH, commands: commands)
        #expect(await sut.currentPlan()
            == .installWithPassword(folder: "/usr/local/bin", create: ["/usr/local/bin/pxs", "/usr/local/bin/proxy-switch"], alreadyOurs: [], taken: []))
        let result = await sut.install(passwordPrompt: "Allow?")
        #expect(result == CLIInstallResult(folder: "/usr/local/bin", linked: ["/usr/local/bin/pxs", "/usr/local/bin/proxy-switch"],
                                           taken: [], failures: [], shellLine: nil, password: .asked))
        #expect(commands.promptCalls.map(FakeShellAndPrompt.argv) == [["Allow?", target, "/usr/local/bin", "/usr/local/bin/pxs", "/usr/local/bin/proxy-switch"]])
        #expect(sut.installedFolder() == "/usr/local/bin")
    }

    @Test func withNothingToCreateThePasswordIsNotAsked() async {
        let links = FakeLinks()
        links.entries["/usr/local/bin/pxs"] = .link(to: target)
        links.entries["/usr/local/bin/proxy-switch"] = .other
        let commands = FakeShellAndPrompt(loginPATH: "/usr/local/bin")
        let result = await installer(links, path: Self.launchdPATH, commands: commands).install(passwordPrompt: "")
        #expect(result == CLIInstallResult(folder: "/usr/local/bin", linked: ["/usr/local/bin/pxs"], taken: ["/usr/local/bin/proxy-switch"],
                                           failures: [], shellLine: nil, password: .notAsked))
        #expect(commands.promptCalls.isEmpty)
    }

    @Test func pathsReachThePromptAsArgumentsUntouched() async {
        let links = FakeLinks()
        let odd = "/Users/me/Apps/It's \"odd\" $HOME \\ here.app/Contents/MacOS/pxs"
        let prompt = "Say \"yes\" & it's $5 \\ ok"
        let commands = FakeShellAndPrompt(loginPATH: "/usr/local/bin")
        _ = await installer(links, path: Self.launchdPATH, commands: commands, target: odd).install(passwordPrompt: prompt)
        let arguments = commands.promptCalls.first ?? []
        #expect(FakeShellAndPrompt.argv(arguments) == [prompt, odd, "/usr/local/bin", "/usr/local/bin/pxs", "/usr/local/bin/proxy-switch"])
        // The script text stays the same whatever the paths hold.
        let script = Array(arguments.prefix(arguments.count - 5))
        #expect(!script.contains { $0.contains("odd") || $0.contains("Say") })
    }

    @Test func aClosedPromptIsACancelThatChangesNothing() async {
        let links = FakeLinks()
        let commands = FakeShellAndPrompt(loginPATH: "/usr/local/bin")
        commands.promptAnswer = "error\t-128\tUser canceled."
        let result = await installer(links, path: Self.launchdPATH, commands: commands).install(passwordPrompt: "")
        #expect(result == CLIInstallResult(folder: "/usr/local/bin", linked: [], taken: [], failures: [], shellLine: nil, password: .canceled))
        #expect(links.entries.isEmpty)
    }

    @Test func anyOtherPromptErrorIsAFailure() async {
        let links = FakeLinks()
        let commands = FakeShellAndPrompt(loginPATH: "/usr/local/bin")
        commands.promptAnswer = "error\t-60005\tThe administrator user name or password was incorrect."
        let result = await installer(links, path: Self.launchdPATH, commands: commands).install(passwordPrompt: "")
        #expect(result.password == .asked)
        #expect(result.linked.isEmpty)
        #expect(result.failures == ["/usr/local/bin/pxs", "/usr/local/bin/proxy-switch"].map {
            $0 + ": The administrator user name or password was incorrect. (-60005)"
        })
        #expect(PasswordLinkRunner.outcome(CommandOutput(exitCode: 1, stdout: "", stderr: "syntax error\n")) == .failed("syntax error"))
        #expect(PasswordLinkRunner.outcome(CommandOutput(exitCode: 0, stdout: "something else\n")) == .failed("something else"))
    }

    @Test func theFolderAfterThePromptDecidesEachName() async {
        let links = FakeLinks()
        let commands = FakeShellAndPrompt(loginPATH: "/usr/local/bin")
        // Says ok, yet made only pxs; another program took proxy-switch meanwhile.
        commands.onPrompt = { argv in
            links.set("/usr/local/bin/pxs", .link(to: argv[1]))
            links.set("/usr/local/bin/proxy-switch", .other)
        }
        var result = await installer(links, path: Self.launchdPATH, commands: commands).install(passwordPrompt: "")
        #expect(result.linked == ["/usr/local/bin/pxs"])
        #expect(result.taken == ["/usr/local/bin/proxy-switch"])
        #expect(result.failures.isEmpty)
        // Says ok, made nothing.
        links.set("/usr/local/bin/pxs", nil)
        links.set("/usr/local/bin/proxy-switch", nil)
        commands.onPrompt = nil
        result = await installer(links, path: Self.launchdPATH, commands: commands).install(passwordPrompt: "")
        #expect(result.linked.isEmpty)
        #expect(result.failures.count == 2)
    }

    @Test func ourLinksInAFolderWeCannotWriteGoInOnePrompt() async {
        let links = FakeLinks()
        links.writable = ["/Users/me/.local/bin"]
        links.entries["/Users/me/.local/bin/pxs"] = .link(to: target)
        links.entries["/usr/local/bin/pxs"] = .link(to: target)
        links.entries["/usr/local/bin/proxy-switch"] = .link(to: target)
        links.entries["/opt/homebrew/bin/pxs"] = .link(to: "/opt/homebrew/Cellar/other/bin/pxs")
        let commands = FakeShellAndPrompt()
        commands.promptAnswer = "error\t-128\tUser canceled."
        let sut = installer(links, path: Self.launchdPATH, commands: commands)
        let canceled = await sut.uninstall(passwordPrompt: "Remove?")
        #expect(canceled == CLIUninstallResult(removed: ["/Users/me/.local/bin/pxs"], failures: [], password: .canceled))
        #expect(links.entries["/usr/local/bin/pxs"] == .link(to: target))
        #expect(commands.promptCalls.map(FakeShellAndPrompt.argv) == [["Remove?", "/usr/local/bin/pxs", "/usr/local/bin/proxy-switch"]])

        commands.promptAnswer = "ok"
        commands.onPrompt = performing(links)
        let removed = await sut.uninstall(passwordPrompt: "Remove?")
        #expect(removed == CLIUninstallResult(removed: ["/usr/local/bin/pxs", "/usr/local/bin/proxy-switch"], failures: [], password: .asked))
        #expect(links.entries["/opt/homebrew/bin/pxs"] != nil)
        #expect(sut.installedFolder() == nil)
    }
}

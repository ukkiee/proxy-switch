import Darwin
import Foundation
import Testing
import ProxySwitchAdapters
@testable import ProxySwitchApplication

/// The login shell read and the password script on real processes. The
/// script runs without "with administrator privileges", so no prompt shows;
/// what it checks is the quoting and the answer format the prompted run shares.
@Suite(.spawnsProcesses) struct CLIInstallProcessTests {
    func executable(_ folder: String, _ name: String, _ body: String) -> String {
        let path = folder + "/" + name
        FileManager.default.createFile(atPath: path, contents: Data(("#!/bin/sh\n" + body).utf8), attributes: [.posixPermissions: 0o755])
        return path
    }

    @Test func theLoginShellsPATHIsReadPastItsNoise() async {
        let folder = shortTemporaryFolder()
        // Refuses anything but the login, interactive form, then runs the command with its own PATH.
        let shell = executable(folder, "shell", """
            [ "$1 $2 $3" = "-l -i -c" ] || exit 9
            echo "Last login: Thu Dec 17 on ttys001"
            printf 'banner without a newline '
            PATH='/fake one/bin:/fake/two'
            export PATH
            exec /bin/sh -c "$4"
            """)
        let links = FakeLinks()
        links.executables = [shell]
        let read = await LoginShellPATHReader(commands: ProcessCommandRunner(), userShell: shell, files: links).read()
        #expect(read == .read("/fake one/bin:/fake/two"))
    }

    @Test func aLoginShellPastTheDeadlineIsUnreadable() async {
        let folder = shortTemporaryFolder()
        let shell = executable(folder, "slow-shell", "exec /bin/sleep 30\n")
        let links = FakeLinks()
        links.executables = [shell]
        let started = ContinuousClock.now
        let read = await LoginShellPATHReader(commands: ProcessCommandRunner(), userShell: shell, files: links, deadline: .milliseconds(300)).read()
        #expect(read == .unreadable(.timedOut))
        #expect(ContinuousClock.now - started < .seconds(10))
    }

    @Test func theScriptQuotesOddPathsAndNeverReplaces() async throws {
        let base = shortTemporaryFolder()
        let runner = PasswordLinkRunner(commands: ProcessCommandRunner(), deadline: .seconds(30), asAdministrator: false)
        let folder = base + "/it's \"a\" $HOME \\ bin"
        let target = base + "/target 'q' $(touch nope) \\ `x`"
        let links = [folder + "/pxs", folder + "/proxy-switch"]

        #expect(await runner.create(links, in: folder, to: target, prompt: "unused") == .done)
        for link in links {
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link) == target)
        }
        #expect(!FileManager.default.fileExists(atPath: base + "/nope"))

        // A name that exists stays as it is.
        try FileManager.default.removeItem(atPath: links[1])
        FileManager.default.createFile(atPath: links[1], contents: Data("mine".utf8))
        #expect(await runner.create(links, in: folder, to: base + "/elsewhere", prompt: "unused") == .done)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: links[0]) == target)
        #expect(FileManager.default.contents(atPath: links[1]) == Data("mine".utf8))

        // Removal takes only a symbolic link.
        #expect(await runner.remove(links, prompt: "unused") == .done)
        var info = stat()
        #expect(lstat(links[0], &info) != 0 && errno == ENOENT)
        #expect(FileManager.default.contents(atPath: links[1]) == Data("mine".utf8))
    }

    @Test func aFailingCommandComesBackAsAFailureWithItsNumber() async {
        let base = shortTemporaryFolder()
        FileManager.default.createFile(atPath: base + "/file", contents: Data())
        let runner = PasswordLinkRunner(commands: ProcessCommandRunner(), deadline: .seconds(30), asAdministrator: false)
        // mkdir -p under a regular file fails, so the shell exits 1.
        let run = await runner.create([base + "/file/sub/pxs"], in: base + "/file/sub", to: "/x", prompt: "unused")
        guard case .failed(let reason) = run else {
            Issue.record("expected a failure, got \(run)")
            return
        }
        #expect(reason.hasSuffix("(1)"))
    }
}

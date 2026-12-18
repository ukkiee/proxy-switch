import Foundation

/// The PATH a login shell sets up, or why it could not be read.
public enum LoginShellPATH: Equatable, Sendable {
    case read(String)
    case unreadable(LoginShellPATHFailure)
}

public enum LoginShellPATHFailure: Equatable, Sendable {
    case launchFailed(String)
    case timedOut
    case exited(Int32)
    /// No marker line, or nothing after it.
    case noMarker
}

/// Reads the PATH the person's terminal would have, by running their login
/// shell as a login, interactive shell (so ~/.zprofile, ~/.zshrc and
/// path_helper all run) with standard input on /dev/null.
public struct LoginShellPATHReader: Sendable {
    public static let deadline = Duration.seconds(5)
    /// Used when the user database names no shell, or one that cannot run.
    public static let fallbackShell = "/bin/zsh"
    /// Startup files may print before the command runs; the PATH is the line
    /// right after this one.
    static let marker = "proxy-switch-login-path-7f3a"
    static let command = "echo \(marker); /usr/bin/printenv PATH"

    let commands: any CommandRunner
    let userShell: String?
    let files: any LinkFileSystem
    let deadline: Duration

    /// `userShell` is the user database's login shell (pw_shell).
    public init(commands: any CommandRunner, userShell: String?, files: any LinkFileSystem, deadline: Duration = Self.deadline) {
        self.commands = commands
        self.userShell = userShell
        self.files = files
        self.deadline = deadline
    }

    var shell: String {
        if let userShell, !userShell.isEmpty, files.isExecutableFile(userShell) { return userShell }
        return Self.fallbackShell
    }

    public func read() async -> LoginShellPATH {
        let output: CommandOutput
        do {
            output = try await commands.run(shell, ["-l", "-i", "-c", Self.command], deadline: deadline)
        } catch {
            switch error {
            case .launchFailed(let detail): return .unreadable(.launchFailed(detail))
            case .timedOut: return .unreadable(.timedOut)
            }
        }
        guard output.exitCode == 0 else { return .unreadable(.exited(output.exitCode)) }
        let lines = output.stdout.split(separator: "\n", omittingEmptySubsequences: false)
        // hasSuffix: a startup file may leave text on the line without ending it.
        guard let index = lines.firstIndex(where: { $0.hasSuffix(Self.marker) }), index + 1 < lines.count else {
            return .unreadable(.noMarker)
        }
        var path = String(lines[index + 1])
        if path.hasSuffix("\r") { path.removeLast() }
        return .read(path)
    }
}

/// The folders path_helper adds to every login shell's PATH: /etc/paths, then
/// each file in /etc/paths.d in name order, one folder a line. path_helper
/// adds them whether or not they exist.
enum SystemPathList {
    static let file = "/etc/paths"
    static let folder = "/etc/paths.d"

    static func folders(_ files: any LinkFileSystem) -> [String] {
        let texts = [files.text(ofFile: file)] + files.fileNames(inFolder: folder).map { files.text(ofFile: folder + "/" + $0) }
        return texts.compactMap { $0 }.flatMap { text in
            text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
    }
}

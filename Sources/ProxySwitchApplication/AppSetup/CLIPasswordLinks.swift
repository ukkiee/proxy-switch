import Foundation

/// How a password-prompted change ended.
public enum PasswordRun: Equatable, Sendable {
    /// The commands ran and exited 0.
    case done
    /// The person closed the prompt (AppleScript error -128); nothing ran.
    case canceled
    case failed(String)

    static let notRemoved = "not removed"

    /// For a name the folder shows unchanged afterwards.
    var reason: String {
        switch self {
        case .done: "unchanged after the commands ran"
        case .canceled: "canceled"
        case .failed(let reason): reason
        }
    }
}

/// Makes and removes links in a folder this user cannot write, through the
/// system password prompt: osascript's `do shell script ... with administrator
/// privileges`. Paths reach the script as its arguments and are quoted there
/// with `quoted form of`, never pasted into the script's text. Nothing is
/// overwritten: a name that exists is skipped, and only a symbolic link is
/// removed.
public struct PasswordLinkRunner: Sendable {
    public static let osascript = "/usr/bin/osascript"
    /// Long enough to read the prompt and type a password.
    public static let deadline = Duration.seconds(300)
    static let canceledNumber = -128

    let commands: any CommandRunner
    let deadline: Duration
    /// Always true outside tests, which run the same script without the prompt.
    let asAdministrator: Bool

    public init(commands: any CommandRunner) {
        self.init(commands: commands, deadline: Self.deadline, asAdministrator: true)
    }

    init(commands: any CommandRunner, deadline: Duration, asAdministrator: Bool) {
        self.commands = commands
        self.deadline = deadline
        self.asAdministrator = asAdministrator
    }

    /// Makes `folder` when missing, then each link to `target`.
    public func create(_ links: [String], in folder: String, to target: String, prompt: String) async -> PasswordRun {
        await run(Self.createScript, arguments: [prompt, target, folder] + links)
    }

    public func remove(_ links: [String], prompt: String) async -> PasswordRun {
        await run(Self.removeScript, arguments: [prompt] + links)
    }

    /// argv: prompt, target, folder, links. The shell runs only mkdir -p and
    /// ln -s; `[` is a shell builtin.
    static let createScript = [
        "set targetPath to item 2 of argv",
        "set folderPath to item 3 of argv",
        "set command to \"/bin/mkdir -p \" & quoted form of folderPath & \" || exit 1; s=0\"",
        "repeat with i from 4 to count of argv",
        "set linkPath to quoted form of (item i of argv)",
        "set command to command & \"; [ -e \" & linkPath & \" ] || [ -L \" & linkPath & \" ] || /bin/ln -s \" & quoted form of targetPath & \" \" & linkPath & \" || s=1\"",
        "end repeat",
    ]

    /// argv: prompt, links. Each goes only if it is still a symbolic link.
    static let removeScript = [
        "set command to \"s=0\"",
        "repeat with i from 2 to count of argv",
        "set linkPath to quoted form of (item i of argv)",
        "set command to command & \"; if [ -L \" & linkPath & \" ]; then /bin/rm \" & linkPath & \" || s=1; fi\"",
        "end repeat",
    ]

    /// The run handler around a script's lines. The answer comes back on
    /// stdout as "ok" or "error<TAB>number<TAB>message", so a cancel is told by
    /// its number rather than by osascript's wording.
    func arguments(_ body: [String], _ argv: [String]) -> [String] {
        let privileges = asAdministrator ? " with administrator privileges with prompt (item 1 of argv)" : ""
        let lines = ["on run argv"] + body + [
            "set command to command & \"; exit $s\"",
            "try",
            "do shell script command" + privileges,
            "on error errorText number errorNumber",
            "return \"error\" & tab & errorNumber & tab & errorText",
            "end try",
            "return \"ok\"",
            "end run",
        ]
        return lines.flatMap { ["-e", $0] } + argv
    }

    private func run(_ body: [String], arguments argv: [String]) async -> PasswordRun {
        do {
            return Self.outcome(try await commands.run(Self.osascript, arguments(body, argv), deadline: deadline))
        } catch {
            switch error {
            case .launchFailed(let detail): return .failed(detail)
            case .timedOut: return .failed("no answer within \(deadline)")
            }
        }
    }

    static func outcome(_ output: CommandOutput) -> PasswordRun {
        guard output.exitCode == 0 else {
            let detail = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failed(detail.isEmpty ? "osascript exited \(output.exitCode)" : detail)
        }
        let answer = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if answer == "ok" { return .done }
        let parts = answer.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 2, parts[0] == "error", let number = Int(parts[1]) else { return .failed(answer) }
        if number == canceledNumber { return .canceled }
        let message = parts.count > 2 ? String(parts[2]) : ""
        return .failed(message.isEmpty ? "error \(number)" : "\(message) (\(number))")
    }
}
